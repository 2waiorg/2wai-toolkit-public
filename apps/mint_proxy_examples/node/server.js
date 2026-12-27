// twai-api mint proxy — Node 18+ / Express.
//
// Fronts https://api.2wai.ai with a browser-safe facade the 2wai SDKs and
// the hosted player can point at. The sk_ stays on this server, and the
// proxy — not the browser — decides what gets minted.
//
// ─── WHAT THE BROWSER MAY SEND ────────────────────────────────────────
//
// POST /v1/sessions   JSON body, every field optional:
//   avatar_id    one of ALLOWED_AVATAR_IDS (omitted → the first entry)
//   session_key  an opaque, random per-visitor string (e.g. a UUID kept in
//                localStorage). Hashed with USER_ID_SALT into the brain's
//                user id, so the same key keeps the same conversation memory.
//   sessionKey   the same, camelCase (what the hosted player's docs and the
//                Flutter TwaiPlayerSession call it). Same check, same hash.
//   user_id      accepted as a legacy alias for session_key (the Dart SDK
//                sends it). Hashed the same way; never forwarded raw.
// Everything else (transport, mode, verbatim, voice_id, ...) is ignored.
// The proxy builds the upstream body itself:
//   { avatar_id, mode: 'video', transport: 'livekit', user_id?, verbatim? }
//
// DELETE /v1/sessions/:sid            → forwarded (ends the room)
// GET    /v1/avatars/:owner/:name     → forwarded to the gateway catalog
// POST   /brain, /brain/stream        → see BRAIN_MODE below
//
// /v1/sessions/:sid/speak and /interrupt are gone: the gateway answers
// 409 not_available_on_livekit for them, and every session is LiveKit.
//
// ─── CONFIG (all read from .env or shell env) ─────────────────────────
//
// SK_KEY             = sk_test_... or sk_live_...     (required)
// ALLOWED_AVATAR_IDS = avt_...,gen-...                (required; comma list)
// USER_ID_SALT       = <long random string>           (recommended; unset →
//                      no user_id is sent and every room starts with no memory)
// ALLOW_VERBATIM     = true | false                   (default false)
// MINT_RATE_LIMIT    = 10                             (mints per IP per window)
// MINT_RATE_WINDOW_S = 60                             (window, seconds)
// TRUST_PROXY        = false | true | <hops>          (Express 'trust proxy';
//                      set when behind a load balancer so the per-IP limit
//                      sees the real client IP)
// ALLOWED_AVATAR_HANDLES = owner/name,...             (optional; limits the
//                      catalog route; unset → any handle the sk_ can see)
// UPSTREAM           = https://api.2wai.ai            (default)
// ALLOWED_ORIGIN     = https://myapp.com              (default *; do NOT ship *)
// PORT               = 8787                           (default)
//
// ─── BRAIN CONFIG — pick ONE of three brain sources ───────────────────
//
// BRAIN_MODE       = none | direct | gateway       (default: none)
//
//   none     — No /brain route (410). Your app owns the LLM (BYO brain).
//   direct   — /brain and /brain/stream forward to 2wai's hosted brain at
//              https://prod.brain.2wai.ai with your partner X-API-Key.
//              Requires BRAIN_API_KEY=brn_live_... (or brn_test_...) from
//              the 2wai Avatar Studio (/developers/brain-keys).
//              Optional: BRAIN_BASE_URL, BRAIN_AVATAR.
//              The avatar's LLM is chosen by 2wai per avatar; the brain
//              ignores any model/provider a caller sends, so this proxy
//              sends none.
//   gateway  — Metered brain route on twai-api. NOT YET SHIPPED; returns 501.
//
// ─── RUN ──────────────────────────────────────────────────────────────
//   cp .env.example .env         # then edit SK_KEY + ALLOWED_AVATAR_IDS
//   npm install
//   node server.js
//
// Then point your SDK at http://localhost:8787.

require('dotenv').config({ override: false });

const crypto = require('node:crypto');
const express = require('express');

function fatal(msg) {
  console.error('FATAL: ' + msg);
  process.exit(1);
}

function csv(v) {
  return (v ?? '').split(',').map((s) => s.trim()).filter(Boolean);
}

// ─── Required: SK_KEY ─────────────────────────────────────────────────
const SK = (process.env.SK_KEY ?? '').trim();
if (!SK || SK === 'sk_test_REPLACE_ME') {
  fatal(
    'SK_KEY is missing or unset.\n' +
      'Copy .env.example → .env and fill in your sk_test_... key, ' +
      'or export SK_KEY in the shell before running node server.js.',
  );
}

// ─── Required: ALLOWED_AVATAR_IDS ─────────────────────────────────────
// Without an allowlist, anyone who finds this proxy can mint any avatar
// your sk_ can reach, on your bill.
const ALLOWED_AVATAR_IDS = csv(process.env.ALLOWED_AVATAR_IDS);
if (ALLOWED_AVATAR_IDS.length === 0) {
  fatal(
    'ALLOWED_AVATAR_IDS is empty.\n' +
      'Set it to the comma-separated avatar ids this proxy may mint ' +
      '(e.g. ALLOWED_AVATAR_IDS=gen-xyz). Take the avatar_id from the catalog: ' +
      'GET https://api.2wai.ai/v1/avatars/{owner}/{name}.',
  );
}
if (ALLOWED_AVATAR_IDS.some((id) => id.endsWith('REPLACE_ME'))) {
  fatal(
    'ALLOWED_AVATAR_IDS still holds the .env.example placeholder.\n' +
      'Replace it with the avatar_id (gen-...) from GET https://api.2wai.ai/v1/avatars/{owner}/{name}.',
  );
}
const ALLOWED_AVATAR_HANDLES = csv(process.env.ALLOWED_AVATAR_HANDLES);

const USER_ID_SALT = process.env.USER_ID_SALT ?? '';
const ALLOW_VERBATIM = (process.env.ALLOW_VERBATIM ?? 'false').toLowerCase() === 'true';
const MINT_RATE_LIMIT = Number(process.env.MINT_RATE_LIMIT ?? 10);
const MINT_RATE_WINDOW_S = Number(process.env.MINT_RATE_WINDOW_S ?? 60);
const TRUST_PROXY = (() => {
  const v = (process.env.TRUST_PROXY ?? 'false').toLowerCase();
  if (v === 'true') return true;
  if (v === 'false') return false;
  return /^\d+$/.test(v) ? Number(v) : v;
})();

const UPSTREAM = (process.env.UPSTREAM ?? 'https://api.2wai.ai').replace(/\/$/, '');
const ALLOWED_ORIGIN = process.env.ALLOWED_ORIGIN ?? '*';
const PORT = Number(process.env.PORT ?? 8787);

// ─── Brain config ──────────────────────────────────────────────────────
const BRAIN_MODES = new Set(['none', 'direct', 'gateway']);
const BRAIN_MODE = (process.env.BRAIN_MODE ?? 'none').toLowerCase();
if (!BRAIN_MODES.has(BRAIN_MODE)) {
  fatal(
    `BRAIN_MODE=${JSON.stringify(process.env.BRAIN_MODE)} is not recognised.\n` +
      "Set BRAIN_MODE to 'none' (BYO), 'direct' (2wai brain with partner X-API-Key), " +
      "or 'gateway' (metered brain route on twai-api, future).",
  );
}
const BRAIN_API_KEY = (process.env.BRAIN_API_KEY ?? '').trim();
const BRAIN_BASE_URL = (process.env.BRAIN_BASE_URL ?? 'https://prod.brain.2wai.ai').replace(/\/$/, '');
const BRAIN_AVATAR = process.env.BRAIN_AVATAR ?? 'brian-alman';

if (BRAIN_MODE === 'direct' && !BRAIN_API_KEY) {
  fatal(
    'BRAIN_MODE=direct but BRAIN_API_KEY is unset.\n' +
      'Get a brain caller key (brn_live_... / brn_test_...) from the 2wai Avatar Studio ' +
      '(https://2wai.ai/developers/brain-keys) and put it in your .env.\n' +
      'Or set BRAIN_MODE=none if your app owns its own brain.',
  );
}
if (BRAIN_MODE === 'direct' && BRAIN_BASE_URL.startsWith('http://')) {
  fatal(
    `BRAIN_MODE=direct requires HTTPS; BRAIN_BASE_URL=${BRAIN_BASE_URL} is plain HTTP.\n` +
      'The 2wai brain enforces TLS at prod.brain.2wai.ai. Leave BRAIN_BASE_URL at its default.',
  );
}

// ─── Helpers ─────────────────────────────────────────────────────────

/** Errors in the gateway's shape, so clients parse one envelope. */
function refuse(res, status, code, message, extraHeaders = {}) {
  res.set(extraHeaders);
  return res.status(status).json({ error: { type: 'proxy', code, message } });
}

const SESSION_KEY_RE = /^[A-Za-z0-9:._-]{1,200}$/;
const SESSION_ID_RE = /^ses_[A-Za-z0-9]{6,64}$/;
const HANDLE_PART_RE = /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/;

/** A stable `anon-<uuid>` from the salt + an opaque key. The gateway only
 *  accepts a UUID or `anon-<uuid>`; the same key keeps the same brain
 *  memory, a new key starts fresh. Returns null when there is no salt or
 *  no key (the gateway then makes a per-room anon id). */
function deriveUserId(key) {
  if (!USER_ID_SALT || !key) return null;
  const h = crypto.createHash('sha256').update(`${USER_ID_SALT}:${key}`).digest('hex');
  const variant = ((parseInt(h[16], 16) & 0x3) | 0x8).toString(16);
  return `anon-${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-${variant}${h.slice(17, 20)}-${h.slice(20, 32)}`;
}

/** Per-IP sliding-window limiter, in memory (per process). Use a shared
 *  store (Redis, your platform's limiter) when you run more than one. */
function rateLimiter(limit, windowMs) {
  const hits = new Map();
  return (key, now = Date.now()) => {
    const list = (hits.get(key) ?? []).filter((t) => now - t < windowMs);
    if (list.length >= limit) {
      hits.set(key, list);
      return false;
    }
    list.push(now);
    hits.set(key, list);
    if (hits.size > 10000) hits.clear();
    return true;
  };
}
const mintAllowed = rateLimiter(MINT_RATE_LIMIT, MINT_RATE_WINDOW_S * 1000);

// ═══ AUTH HOOK — EDIT THIS ══════════════════════════════════════════
//
// Called before every mint and every brain call. This reference lets
// anyone through. In production, check YOUR user's login here (session
// cookie, JWT, ...) and refuse anyone who isn't signed in:
//
//   const user = await verifyMySession(req.headers.cookie);
//   if (!user) return { ok: false, status: 401, code: 'login_required',
//                       message: 'Sign in first.' };
//   return { ok: true, userKey: user.id };
//
// `userKey` is YOUR stable id for the user. When you return one, it (not
// anything the browser sent) is hashed into the brain user id, so memory
// follows the signed-in user and nobody can claim someone else's.
async function authorizeRequest(_req) {
  return { ok: true, userKey: null };
}
// ════════════════════════════════════════════════════════════════════

/** The opaque key behind the brain user id: the auth hook's userKey when
 *  set, else the browser's session_key / sessionKey (or legacy user_id). */
function brainKey(auth, body) {
  if (auth.userKey) return String(auth.userKey);
  const k = body?.session_key ?? body?.sessionKey ?? body?.user_id;
  return typeof k === 'string' && SESSION_KEY_RE.test(k) ? k : null;
}

const app = express();
app.set('trust proxy', TRUST_PROXY);
app.use(express.json({ limit: '32kb' }));

// ─── CORS ────────────────────────────────────────────────────────────
app.use((req, res, next) => {
  res.setHeader('Access-Control-Allow-Origin', ALLOWED_ORIGIN);
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, DELETE, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, X-Requested-With');
  res.setHeader(
    'Access-Control-Expose-Headers',
    'x-request-id, x-twai-concurrent-sessions, x-twai-max-concurrent-sessions, retry-after',
  );
  if (req.method === 'OPTIONS') return res.sendStatus(204);
  next();
});

// ─── Gateway passthrough helper ──────────────────────────────────────
async function proxy(res, method, path, body) {
  try {
    const upstreamResp = await fetch(UPSTREAM + path, {
      method,
      headers: {
        Authorization: `Bearer ${SK}`,
        ...(body ? { 'Content-Type': 'application/json' } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    for (const h of [
      'x-request-id',
      'x-twai-concurrent-sessions',
      'x-twai-max-concurrent-sessions',
      'retry-after',
    ]) {
      const v = upstreamResp.headers.get(h);
      if (v) res.setHeader(h, v);
    }
    const text = await upstreamResp.text();
    // 204/205/304 can't carry a body.
    if ([204, 205, 304].includes(upstreamResp.status)) return res.status(upstreamResp.status).end();
    res
      .status(upstreamResp.status)
      .set('Content-Type', upstreamResp.headers.get('content-type') ?? 'application/json')
      .send(text);
  } catch (err) {
    refuse(res, 502, 'upstream_failed', `upstream fetch failed: ${err.message}`);
  }
}

// ─── POST /v1/sessions — mint a LiveKit room ─────────────────────────
app.post('/v1/sessions', async (req, res) => {
  if (!mintAllowed(req.ip ?? 'unknown')) {
    return refuse(res, 429, 'rate_limited', 'Too many sessions; try again shortly.', {
      'retry-after': String(MINT_RATE_WINDOW_S),
    });
  }
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const avatarId = body.avatar_id ?? ALLOWED_AVATAR_IDS[0];
  if (typeof avatarId !== 'string' || !ALLOWED_AVATAR_IDS.includes(avatarId)) {
    return refuse(res, 403, 'avatar_not_allowed', 'This proxy does not mint that avatar.');
  }
  const auth = await authorizeRequest(req);
  if (!auth.ok) return refuse(res, auth.status ?? 401, auth.code ?? 'unauthorized', auth.message ?? 'Not allowed.');

  // Built here, never copied from the browser.
  const upstreamBody = { avatar_id: avatarId, mode: 'video', transport: 'livekit' };
  const userId = deriveUserId(brainKey(auth, body));
  if (userId) upstreamBody.user_id = userId;
  if (ALLOW_VERBATIM) upstreamBody.verbatim = true;
  return proxy(res, 'POST', '/v1/sessions', upstreamBody);
});

// ─── DELETE /v1/sessions/:sid — end the room ─────────────────────────
// Note: this trusts the caller to end only their own sessions. If you
// have user auth, remember which user minted which session_id and check.
app.delete('/v1/sessions/:sid', (req, res) => {
  if (!SESSION_ID_RE.test(req.params.sid)) {
    return refuse(res, 400, 'bad_session_id', 'Not a session id.');
  }
  return proxy(res, 'DELETE', `/v1/sessions/${req.params.sid}`, null);
});

// ─── GET /v1/avatars/{owner}/{name} — catalog hydrate ────────────────
// Forwarded to the gateway (twai-api #8) under the sk_, like the session
// routes. Gateway errors come back as {error:{type,code,message,request_id}}.
app.get('/v1/avatars/:owner/:name', (req, res) => {
  const { owner, name } = req.params;
  if (!HANDLE_PART_RE.test(owner) || !HANDLE_PART_RE.test(name)) {
    return refuse(res, 400, 'bad_handle', 'Not an avatar handle.');
  }
  if (ALLOWED_AVATAR_HANDLES.length && !ALLOWED_AVATAR_HANDLES.includes(`${owner}/${name}`)) {
    return refuse(res, 403, 'avatar_not_allowed', 'This proxy does not serve that avatar.');
  }
  return proxy(res, 'GET', `/v1/avatars/${encodeURIComponent(owner)}/${encodeURIComponent(name)}`, null);
});

// ─── Brain routes ────────────────────────────────────────────────────
//
// Dispatched by BRAIN_MODE:
//   none     → 410 Gone with a helpful message
//   direct   → forward to BRAIN_BASE_URL/chat/stream with X-API-Key
//   gateway  → 501 Not Implemented until twai-api ships /v1/brain/chat
//
// The brain picks each avatar's model on 2wai's side; nothing here
// chooses one. The brain user id is derived exactly like the mint's.

function brainModeNone(_req, res) {
  refuse(
    res,
    410,
    'brain_not_configured',
    'This mint proxy runs in BRAIN_MODE=none: your app owns the LLM (BYO brain). ' +
      'See https://developers.2wai.ai/guides/brain-sources/ for the three brain-source options.',
  );
}

/** Shared front half of both direct routes: auth + upstream fetch. */
async function brainUpstream(req, res) {
  const text = (req.body?.text ?? '').toString();
  if (!text.trim()) {
    refuse(res, 400, 'text_required', 'text is required');
    return null;
  }
  const auth = await authorizeRequest(req);
  if (!auth.ok) {
    refuse(res, auth.status ?? 401, auth.code ?? 'unauthorized', auth.message ?? 'Not allowed.');
    return null;
  }
  const user_id = deriveUserId(brainKey(auth, req.body)) ?? `anon-${crypto.randomUUID()}`;
  return fetch(`${BRAIN_BASE_URL}/chat/stream`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'text/event-stream',
      'X-API-Key': BRAIN_API_KEY,
    },
    body: JSON.stringify({ message: text, user_id, avatar: BRAIN_AVATAR }),
  });
}

async function brainModeDirectStream(req, res) {
  try {
    const upstream = await brainUpstream(req, res);
    if (!upstream) return;
    if (upstream.status === 401 || upstream.status === 403) {
      return refuse(
        res,
        502,
        'brain_rejected',
        'brain rejected the request (401/403). Your BRAIN_API_KEY may be revoked, ' +
          'malformed, or scoped to the wrong avatar. Rotate it in the Avatar Studio.',
      );
    }
    if (!upstream.ok) {
      const body = await upstream.text();
      console.error('[brain-stream] upstream', upstream.status, body.slice(0, 200));
      return refuse(res, 502, 'brain_upstream', `brain upstream ${upstream.status}`);
    }
    res.status(200).set({
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-cache',
      Connection: 'keep-alive',
      'X-Accel-Buffering': 'no',
    });
    if (typeof res.flushHeaders === 'function') res.flushHeaders();
    const reader = upstream.body.getReader();
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        res.write(Buffer.from(value));
      }
    } finally {
      reader.releaseLock();
      res.end();
    }
  } catch (err) {
    console.error('[brain-stream] fetch failed', err);
    if (!res.headersSent) refuse(res, 502, 'brain_failed', `brain fetch failed: ${err.message}`);
    else res.end();
  }
}

async function brainModeDirectSingle(req, res) {
  try {
    const upstream = await brainUpstream(req, res);
    if (!upstream) return;
    if (!upstream.ok) {
      const body = await upstream.text();
      console.error('[brain] upstream', upstream.status, body.slice(0, 200));
      return refuse(res, 502, 'brain_upstream', `brain upstream ${upstream.status}`);
    }
    const raw = await upstream.text();
    let finalText = '';
    let currentEvent = null;
    for (const line of raw.split(/\r?\n/)) {
      if (!line) { currentEvent = null; continue; }
      if (line.startsWith('event:')) { currentEvent = line.slice(6).trim(); continue; }
      if (line.startsWith('data:') && currentEvent === 'final') {
        try {
          const payload = JSON.parse(line.slice(5).trim());
          if (typeof payload.content === 'string') finalText = payload.content;
        } catch { /* ignore */ }
      }
    }
    if (!finalText) return refuse(res, 502, 'brain_no_final', 'brain returned no final event');
    res.json({ reply: finalText });
  } catch (err) {
    refuse(res, 502, 'brain_failed', `brain fetch failed: ${err.message}`);
  }
}

function brainModeGatewayNotImplemented(_req, res) {
  refuse(
    res,
    501,
    'brain_gateway_not_shipped',
    'BRAIN_MODE=gateway requires the twai-api /v1/brain/chat route, which is not deployed yet. ' +
      'Switch to BRAIN_MODE=direct with a partner X-API-Key from the Avatar Studio, or ' +
      'BRAIN_MODE=none for BYO brain. See https://developers.2wai.ai/guides/brain-sources/.',
  );
}

if (BRAIN_MODE === 'none') {
  app.post('/brain', brainModeNone);
  app.post('/brain/stream', brainModeNone);
} else if (BRAIN_MODE === 'direct') {
  app.post('/brain', brainModeDirectSingle);
  app.post('/brain/stream', brainModeDirectStream);
} else {
  app.post('/brain', brainModeGatewayNotImplemented);
  app.post('/brain/stream', brainModeGatewayNotImplemented);
}

// ─── Health ──────────────────────────────────────────────────────────
app.get('/healthz', (_req, res) => res.json({ status: 'ok', brain_mode: BRAIN_MODE }));

// Anything else (including the retired /speak and /interrupt) is a 404.
app.use((_req, res) => refuse(res, 404, 'not_found', 'No such route on this proxy.'));
// Malformed / oversized JSON bodies land here.
app.use((err, _req, res, _next) =>
  refuse(res, err.status ?? 400, 'bad_request', err.type === 'entity.too.large' ? 'Body too large.' : 'Body is not valid JSON.'),
);

app.listen(PORT, () => {
  console.log(
    `[mint-proxy] listening on http://localhost:${PORT}  ->  ${UPSTREAM}  (origin: ${ALLOWED_ORIGIN})`,
  );
  console.log(
    `[mint-proxy] avatars=${ALLOWED_AVATAR_IDS.join(',')}  verbatim=${ALLOW_VERBATIM}  ` +
      `mint limit=${MINT_RATE_LIMIT}/${MINT_RATE_WINDOW_S}s per IP`,
  );
  if (!USER_ID_SALT) {
    console.warn('[mint-proxy] USER_ID_SALT unset: no user_id is sent, so every room starts with no brain memory.');
  }
  if (ALLOWED_ORIGIN === '*') {
    console.warn('[mint-proxy] ALLOWED_ORIGIN=* — fine for local dev, set your real origin before shipping.');
  }
  console.log(
    `[mint-proxy] BRAIN_MODE=${BRAIN_MODE}` +
      (BRAIN_MODE === 'direct' ? `  (-> ${BRAIN_BASE_URL})` : '') +
      (BRAIN_MODE === 'direct' && BRAIN_API_KEY ? `  key=${BRAIN_API_KEY.slice(0, 11)}…` : ''),
  );
});
