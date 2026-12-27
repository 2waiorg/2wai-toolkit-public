"""twai-api mint proxy — Python 3.11+ / FastAPI.

Fronts https://api.2wai.ai with a browser-safe facade the 2wai SDKs and the
hosted player can point at. The sk_ stays on this server, and the proxy —
not the browser — decides what gets minted.

What the browser may send to POST /v1/sessions (JSON, every field optional):
    avatar_id    one of ALLOWED_AVATAR_IDS (omitted -> the first entry)
    session_key  opaque random per-visitor string; hashed with USER_ID_SALT
                 into the brain user id (same key -> same memory)
    sessionKey   the same, camelCase (the hosted player's name for it)
    user_id      legacy alias for session_key; hashed, never forwarded raw
Everything else is ignored. The upstream body is built here:
    {avatar_id, mode: "video", transport: "livekit", user_id?, verbatim?}

Other routes: DELETE /v1/sessions/{sid}, GET /v1/avatars/{owner}/{name}
(both forwarded with the sk_), GET /healthz. /speak and /interrupt are gone
(the gateway answers 409 not_available_on_livekit for them).

Env:
    SK_KEY                 sk_test_... or sk_live_... (required)
    ALLOWED_AVATAR_IDS     avt_...,gen-... (required; comma list)
    USER_ID_SALT           long random string (recommended; unset -> no user_id)
    ALLOW_VERBATIM         true | false (default false)
    MINT_RATE_LIMIT        mints per IP per window (default 10)
    MINT_RATE_WINDOW_S     window seconds (default 60)
    ALLOWED_AVATAR_HANDLES owner/name,... (optional; limits the catalog route)
    UPSTREAM               default https://api.2wai.ai
    ALLOWED_ORIGIN         https://myapp.com (default * — do NOT ship *)

Run:
    pip install -r requirements.txt
    SK_KEY=sk_test_... ALLOWED_AVATAR_IDS=avt_... uvicorn server:app --port 8787
Behind a load balancer, run uvicorn with --proxy-headers --forwarded-allow-ips
so the per-IP limit sees the real client IP.
"""
from __future__ import annotations

import hashlib
import os
import re
import sys
import time
from typing import Any

import httpx
from fastapi import FastAPI, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse


def _csv(v: str | None) -> list[str]:
    return [s.strip() for s in (v or "").split(",") if s.strip()]


SK = (os.environ.get("SK_KEY") or "").strip()
if not SK or SK == "sk_test_REPLACE_ME":
    print("FATAL: SK_KEY env var is required", file=sys.stderr)
    sys.exit(1)

ALLOWED_AVATAR_IDS = _csv(os.environ.get("ALLOWED_AVATAR_IDS"))
if not ALLOWED_AVATAR_IDS:
    print(
        "FATAL: ALLOWED_AVATAR_IDS is empty. Set it to the comma-separated "
        "avatar ids this proxy may mint.",
        file=sys.stderr,
    )
    sys.exit(1)
ALLOWED_AVATAR_HANDLES = _csv(os.environ.get("ALLOWED_AVATAR_HANDLES"))

USER_ID_SALT = os.environ.get("USER_ID_SALT", "")
ALLOW_VERBATIM = os.environ.get("ALLOW_VERBATIM", "false").lower() == "true"
MINT_RATE_LIMIT = int(os.environ.get("MINT_RATE_LIMIT", "10"))
MINT_RATE_WINDOW_S = float(os.environ.get("MINT_RATE_WINDOW_S", "60"))

UPSTREAM = os.environ.get("UPSTREAM", "https://api.2wai.ai").rstrip("/")
ALLOWED_ORIGIN = os.environ.get("ALLOWED_ORIGIN", "*")

if not USER_ID_SALT:
    print("[mint-proxy] USER_ID_SALT unset: no user_id is sent; rooms start with no memory.",
          file=sys.stderr)

SESSION_KEY_RE = re.compile(r"^[A-Za-z0-9:._-]{1,200}$")
SESSION_ID_RE = re.compile(r"^ses_[A-Za-z0-9]{6,64}$")
HANDLE_PART_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")

app = FastAPI(title="twai-api mint proxy", version="0.2.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=[ALLOWED_ORIGIN] if ALLOWED_ORIGIN != "*" else ["*"],
    allow_methods=["GET", "POST", "DELETE", "OPTIONS"],
    allow_headers=["Content-Type", "X-Requested-With"],
    expose_headers=[
        "x-request-id",
        "x-twai-concurrent-sessions",
        "x-twai-max-concurrent-sessions",
        "retry-after",
    ],
)

_client = httpx.AsyncClient(timeout=30.0)

_EXPOSED = (
    "x-request-id",
    "x-twai-concurrent-sessions",
    "x-twai-max-concurrent-sessions",
    "retry-after",
)


def refuse(status: int, code: str, message: str, headers: dict[str, str] | None = None) -> JSONResponse:
    """Errors in the gateway's {error:{type,code,message}} shape."""
    return JSONResponse(
        {"error": {"type": "proxy", "code": code, "message": message}},
        status_code=status,
        headers=headers,
    )


def derive_user_id(key: str | None) -> str | None:
    """A stable `anon-<uuid>` from the salt + an opaque key (the gateway only
    accepts a UUID or anon-<uuid>). Same algorithm as the node proxy."""
    if not USER_ID_SALT or not key:
        return None
    h = hashlib.sha256(f"{USER_ID_SALT}:{key}".encode()).hexdigest()
    variant = format((int(h[16], 16) & 0x3) | 0x8, "x")
    return f"anon-{h[0:8]}-{h[8:12]}-4{h[13:16]}-{variant}{h[17:20]}-{h[20:32]}"


class _RateLimiter:
    """Per-IP sliding window, in memory (per process). Use a shared store
    (Redis, your platform's limiter) when you run more than one worker."""

    def __init__(self, limit: int, window_s: float) -> None:
        self.limit, self.window_s = limit, window_s
        self.hits: dict[str, list[float]] = {}

    def allow(self, key: str) -> bool:
        now = time.monotonic()
        hits = [t for t in self.hits.get(key, []) if now - t < self.window_s]
        if len(hits) >= self.limit:
            self.hits[key] = hits
            return False
        hits.append(now)
        self.hits[key] = hits
        if len(self.hits) > 10000:
            self.hits.clear()
        return True


_mint_limiter = _RateLimiter(MINT_RATE_LIMIT, MINT_RATE_WINDOW_S)


# ═══ AUTH HOOK — EDIT THIS ══════════════════════════════════════════
#
# Called before every mint. This reference lets anyone through. In
# production, check YOUR user's login here and refuse anyone who isn't
# signed in:
#
#     user = await verify_my_session(request.cookies.get("session"))
#     if not user:
#         return {"ok": False, "status": 401, "code": "login_required",
#                 "message": "Sign in first."}
#     return {"ok": True, "user_key": user.id}
#
# `user_key` is YOUR stable id for the user. When you return one, it (not
# anything the browser sent) is hashed into the brain user id.
async def authorize_request(request: Request) -> dict[str, Any]:
    return {"ok": True, "user_key": None}
# ════════════════════════════════════════════════════════════════════


# The browser's brain key, first one present wins: snake_case, the hosted
# player's camelCase, then the legacy user_id.
_BRAIN_KEY_FIELDS = ("session_key", "sessionKey", "user_id")


def _brain_key(auth: dict[str, Any], body: dict[str, Any]) -> str | None:
    if auth.get("user_key"):
        return str(auth["user_key"])
    k = next((body[f] for f in _BRAIN_KEY_FIELDS if body.get(f) is not None), None)
    return k if isinstance(k, str) and SESSION_KEY_RE.match(k) else None


async def _proxy(method: str, path: str, body: Any | None = None) -> Response:
    """Every forwarded call routes through here — we add the sk_ server-side."""
    try:
        r = await _client.request(
            method,
            UPSTREAM + path,
            headers={"Authorization": f"Bearer {SK}"},
            json=body,
        )
    except httpx.HTTPError as e:
        return refuse(502, "upstream_failed", f"upstream fetch failed: {e}")
    headers = {h: r.headers[h] for h in _EXPOSED if h in r.headers}
    if r.status_code in (204, 205, 304):
        return Response(status_code=r.status_code, headers=headers)
    return Response(
        content=r.content,
        status_code=r.status_code,
        media_type=r.headers.get("content-type", "application/json"),
        headers=headers,
    )


@app.post("/v1/sessions")
async def create_session(request: Request) -> Response:
    ip = request.client.host if request.client else "unknown"
    if not _mint_limiter.allow(ip):
        return refuse(429, "rate_limited", "Too many sessions; try again shortly.",
                      {"retry-after": str(int(MINT_RATE_WINDOW_S))})
    raw = await request.body()
    try:
        body = (await request.json()) if raw.strip() else {}
    except ValueError:
        return refuse(400, "bad_request", "Body is not valid JSON.")
    if not isinstance(body, dict):
        body = {}
    avatar_id = body.get("avatar_id", ALLOWED_AVATAR_IDS[0])
    if not isinstance(avatar_id, str) or avatar_id not in ALLOWED_AVATAR_IDS:
        return refuse(403, "avatar_not_allowed", "This proxy does not mint that avatar.")
    auth = await authorize_request(request)
    if not auth.get("ok"):
        return refuse(auth.get("status", 401), auth.get("code", "unauthorized"),
                      auth.get("message", "Not allowed."))

    # Built here, never copied from the browser.
    upstream_body: dict[str, Any] = {"avatar_id": avatar_id, "mode": "video", "transport": "livekit"}
    user_id = derive_user_id(_brain_key(auth, body))
    if user_id:
        upstream_body["user_id"] = user_id
    if ALLOW_VERBATIM:
        upstream_body["verbatim"] = True
    return await _proxy("POST", "/v1/sessions", upstream_body)


# Trusts the caller to end only their own sessions. With user auth, remember
# which user minted which session_id and check here.
@app.delete("/v1/sessions/{sid}")
async def delete_session(sid: str) -> Response:
    if not SESSION_ID_RE.match(sid):
        return refuse(400, "bad_session_id", "Not a session id.")
    return await _proxy("DELETE", f"/v1/sessions/{sid}")


@app.get("/v1/avatars/{owner}/{name}")
async def get_avatar(owner: str, name: str) -> Response:
    if not HANDLE_PART_RE.match(owner) or not HANDLE_PART_RE.match(name):
        return refuse(400, "bad_handle", "Not an avatar handle.")
    if ALLOWED_AVATAR_HANDLES and f"{owner}/{name}" not in ALLOWED_AVATAR_HANDLES:
        return refuse(403, "avatar_not_allowed", "This proxy does not serve that avatar.")
    return await _proxy("GET", f"/v1/avatars/{owner}/{name}")


@app.get("/healthz")
async def healthz() -> dict[str, str]:
    return {"status": "ok"}
