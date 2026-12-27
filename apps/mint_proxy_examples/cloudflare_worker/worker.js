// twai-api mint proxy — Cloudflare Worker.
//
// Fronts https://api.2wai.ai with a browser-safe facade the 2wai SDKs and
// the hosted player can point at. The sk_ is a Worker secret, and the
// Worker — not the browser — decides what gets minted.
//
// What the browser may send to POST /v1/sessions (JSON, every field optional):
//   avatar_id    one of ALLOWED_AVATAR_IDS (omitted → the first entry)
//   session_key  opaque random per-visitor string; hashed with USER_ID_SALT
//                into the brain user id (same key → same memory)
//   sessionKey   the same, camelCase (the hosted player's name for it)
//   user_id      legacy alias for session_key; hashed, never forwarded raw
// Everything else is ignored. The upstream body is built here:
//   { avatar_id, mode: 'video', transport: 'livekit', user_id?, verbatim? }
//
// Other routes: DELETE /v1/sessions/{sid}, GET /v1/avatars/{owner}/{name}
// (both forwarded with the sk_), GET /healthz. /speak and /interrupt are
// gone (the gateway answers 409 not_available_on_livekit for them).
//
// Deploy:
//   wrangler secret put SK_KEY
//   wrangler secret put USER_ID_SALT
//   wrangler deploy
//
// Env / secrets:
//   SK_KEY                 sk_test_... or sk_live_... (required secret)
//   USER_ID_SALT           long random string (secret; unset → no user_id)
//   ALLOWED_AVATAR_IDS     avt_...,gen-... (required var; comma list)
//   ALLOW_VERBATIM         "true" | "false" (var; default false)
//   MINT_RATE_LIMIT        mints per IP per window (var; default 10)
//   MINT_RATE_WINDOW_S     window seconds (var; default 60)
//   ALLOWED_AVATAR_HANDLES owner/name,... (var; optional catalog limit)
//   UPSTREAM               https://api.2wai.ai (var; default)
//   ALLOWED_ORIGIN         https://myapp.com (var; default * — tighten in prod)
//   MINT_LIMITER           optional Workers Rate Limiting binding; when bound
//                          it replaces the in-memory (per-isolate) limiter.

const DEFAULT_UPSTREAM = 'https://api.2wai.ai';

const EXPOSED_HEADERS = [
  'x-request-id',
  'x-twai-concurrent-sessions',
  'x-twai-max-concurrent-sessions',
  'retry-after',
];

const SESSION_KEY_RE = /^[A-Za-z0-9:._-]{1,200}$/;
const SESSION_DELETE_RE = /^\/v1\/sessions\/(ses_[A-Za-z0-9]{6,64})$/;
const AVATAR_RE = /^\/v1\/avatars\/([A-Za-z0-9][A-Za-z0-9_-]{0,63})\/([A-Za-z0-9][A-Za-z0-9_-]{0,63})$/;

function csv(v) {
  return (v ?? '').split(',').map((s) => s.trim()).filter(Boolean);
}

function corsHeaders(origin) {
  return {
    'Access-Control-Allow-Origin': origin,
    'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, X-Requested-With',
    'Access-Control-Expose-Headers': EXPOSED_HEADERS.join(', '),
    'Access-Control-Max-Age': '3600',
  };
}

/** Errors in the gateway's {error:{type,code,message}} shape. */
function refuse(cors, status, code, message, extra = {}) {
  return new Response(JSON.stringify({ error: { type: 'proxy', code, message } }), {
    status,
    headers: { 'Content-Type': 'application/json', ...cors, ...extra },
  });
}

/** A stable `anon-<uuid>` from the salt + an opaque key. Same algorithm as
 *  the node and python proxies. */
async function deriveUserId(salt, key) {
  if (!salt || !key) return null;
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`${salt}:${key}`));
  const h = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
  const variant = ((parseInt(h[16], 16) & 0x3) | 0x8).toString(16);
  return `anon-${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-${variant}${h.slice(17, 20)}-${h.slice(20, 32)}`;
}

// In-memory per-isolate limiter. Cloudflare runs many isolates, so this is
// a soft limit; bind MINT_LIMITER (Workers Rate Limiting) for a real one.
const hits = new Map();
function memoryLimit(key, limit, windowMs, now = Date.now()) {
  const list = (hits.get(key) ?? []).filter((t) => now - t < windowMs);
  if (list.length >= limit) {
    hits.set(key, list);
    return false;
  }
  list.push(now);
  hits.set(key, list);
  if (hits.size > 10000) hits.clear();
  return true;
}

// ═══ AUTH HOOK — EDIT THIS ══════════════════════════════════════════
//
// Called before every mint. This reference lets anyone through. In
// production, check YOUR user's login here (cookie, JWT, Cloudflare
// Access header, ...) and refuse anyone who isn't signed in:
//
//   const user = await verifyMySession(request.headers.get('cookie'), env);
//   if (!user) return { ok: false, status: 401, code: 'login_required',
//                       message: 'Sign in first.' };
//   return { ok: true, userKey: user.id };
//
// `userKey` is YOUR stable id for the user. When you return one, it (not
// anything the browser sent) is hashed into the brain user id.
async function authorizeRequest(_request, _env) {
  return { ok: true, userKey: null };
}
// ════════════════════════════════════════════════════════════════════

async function forward(env, method, path, body) {
  const upstream = (env.UPSTREAM || DEFAULT_UPSTREAM).replace(/\/$/, '');
  const upstreamResp = await fetch(upstream + path, {
    method,
    headers: {
      Authorization: `Bearer ${env.SK_KEY}`,
      ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const headers = new Headers();
  const ct = upstreamResp.headers.get('content-type');
  if (ct) headers.set('Content-Type', ct);
  for (const h of EXPOSED_HEADERS) {
    const v = upstreamResp.headers.get(h);
    if (v) headers.set(h, v);
  }
  // 204/205/304 can't carry a body, not even an empty string.
  const bodyless = [204, 205, 304].includes(upstreamResp.status);
  return { status: upstreamResp.status, headers, body: bodyless ? null : await upstreamResp.text() };
}

async function mint(request, env, cors) {
  const allowed = csv(env.ALLOWED_AVATAR_IDS);
  if (allowed.length === 0) {
    return refuse(cors, 500, 'not_configured', 'ALLOWED_AVATAR_IDS is not set on the Worker');
  }
  const ip = request.headers.get('cf-connecting-ip') ?? 'unknown';
  const windowS = Number(env.MINT_RATE_WINDOW_S ?? 60);
  const ok = env.MINT_LIMITER
    ? (await env.MINT_LIMITER.limit({ key: ip })).success
    : memoryLimit(ip, Number(env.MINT_RATE_LIMIT ?? 10), windowS * 1000);
  if (!ok) {
    return refuse(cors, 429, 'rate_limited', 'Too many sessions; try again shortly.', {
      'retry-after': String(windowS),
    });
  }

  const raw = await request.text();
  let body = {};
  if (raw.trim()) {
    try {
      body = JSON.parse(raw);
    } catch {
      return refuse(cors, 400, 'bad_request', 'Body is not valid JSON.');
    }
  }
  if (!body || typeof body !== 'object') body = {};

  const avatarId = body.avatar_id ?? allowed[0];
  if (typeof avatarId !== 'string' || !allowed.includes(avatarId)) {
    return refuse(cors, 403, 'avatar_not_allowed', 'This proxy does not mint that avatar.');
  }
  const auth = await authorizeRequest(request, env);
  if (!auth.ok) {
    return refuse(cors, auth.status ?? 401, auth.code ?? 'unauthorized', auth.message ?? 'Not allowed.');
  }

  // Built here, never copied from the browser.
  const upstreamBody = { avatar_id: avatarId, mode: 'video', transport: 'livekit' };
  let key = auth.userKey ? String(auth.userKey) : (body.session_key ?? body.sessionKey ?? body.user_id);
  if (typeof key !== 'string' || !SESSION_KEY_RE.test(key)) key = null;
  const userId = await deriveUserId(env.USER_ID_SALT, key);
  if (userId) upstreamBody.user_id = userId;
  if ((env.ALLOW_VERBATIM ?? 'false').toLowerCase() === 'true') upstreamBody.verbatim = true;
  return forward(env, 'POST', '/v1/sessions', upstreamBody);
}

export default {
  async fetch(request, env) {
    const cors = corsHeaders(env.ALLOWED_ORIGIN || '*');

    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: cors });
    }

    const url = new URL(request.url);
    const path = url.pathname;
    if (path === '/healthz') {
      return new Response('{"status":"ok"}', {
        headers: { 'Content-Type': 'application/json', ...cors },
      });
    }
    if (!env.SK_KEY) {
      return refuse(cors, 500, 'not_configured', 'SK_KEY secret not configured on Worker');
    }

    try {
      let r;
      if (request.method === 'POST' && path === '/v1/sessions') {
        r = await mint(request, env, cors);
        if (r instanceof Response) return r;
      } else if (request.method === 'DELETE' && SESSION_DELETE_RE.test(path)) {
        // Trusts the caller to end only their own sessions. With user auth,
        // remember which user minted which session_id and check here.
        r = await forward(env, 'DELETE', path, null);
      } else if (request.method === 'GET' && AVATAR_RE.test(path)) {
        const [, owner, name] = AVATAR_RE.exec(path);
        const handles = csv(env.ALLOWED_AVATAR_HANDLES);
        if (handles.length && !handles.includes(`${owner}/${name}`)) {
          return refuse(cors, 403, 'avatar_not_allowed', 'This proxy does not serve that avatar.');
        }
        r = await forward(env, 'GET', path, null);
      } else {
        // Includes the retired /speak and /interrupt.
        return refuse(cors, 404, 'not_found', 'No such route on this proxy.');
      }
      for (const [k, v] of Object.entries(cors)) r.headers.set(k, v);
      return new Response(r.body, { status: r.status, headers: r.headers });
    } catch (e) {
      return refuse(cors, 502, 'upstream_failed', `upstream fetch failed: ${e.message}`);
    }
  },
};
