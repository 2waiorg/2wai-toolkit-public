# Mint-proxy reference implementations

Three small reference servers that let a browser-side app (the hosted
player, `<twai-player>`, `TwaiPlayerView`, or the SDKs) get a 2wai
LiveKit room without shipping the `sk_` key. Each one:

1. Reads `SK_KEY` from its own environment (a secret manager / dotenv).
2. **Builds the mint body itself.** The browser can pick an avatar from
   your allowlist and send an opaque session key; the server decides
   everything else.
3. Forwards to `https://api.2wai.ai` with an `Authorization: Bearer sk_...`
   header the browser never sees.
4. Limits mints per client IP and serves CORS headers for the origin you
   allow.

## Routes

| Route | What the proxy does |
| ----- | ------------------- |
| `POST /v1/sessions` | Checks the rate limit, the avatar allowlist and your auth hook, then sends `{avatar_id, mode: "video", transport: "livekit", user_id?, verbatim?}` upstream |
| `DELETE /v1/sessions/{sid}` | Forwards (ends the room) |
| `GET /v1/avatars/{owner}/{name}` | Forwards to the gateway catalog under the `sk_` |
| `GET /healthz` | Liveness |
| `POST /brain`, `/brain/stream` | node only, see [node/README.md](node/README.md) |

`/v1/sessions/{sid}/speak` and `/interrupt` are gone. Every session is
LiveKit now, and the gateway answers `409 not_available_on_livekit` for
both. Talk to the avatar over the LiveKit room instead, with chat, or with
`lk.say` in a verbatim room.

## What the browser may send to `POST /v1/sessions`

All fields are optional:

| Field | Meaning |
| ----- | ------- |
| `avatar_id` | Must be in `ALLOWED_AVATAR_IDS` (otherwise `403 avatar_not_allowed`). If you leave it out, the first entry is used, so a `<twai-player mint-url>` POST with no body works. |
| `session_key` | An opaque, random per-visitor string, such as a UUID kept in localStorage. It is hashed with `USER_ID_SALT` into `user_id = anon-<uuid>`, which keys the brain's memory. The same key keeps the same conversation. |
| `sessionKey` | The same as `session_key`, camelCase (the hosted player's and `TwaiPlayerSession`'s name for it). Same check, same hash. When both are sent, `session_key` wins. |
| `user_id` | A legacy alias for `session_key` (the Dart SDK sends it). It is hashed the same way and **never forwarded raw**. |

Any other field (`transport`, `mode`, `verbatim`, `voice_id`, ...) is
dropped. All three proxies derive the same `user_id` from the same salt
and key.

## Env (all three)

| Var | Required | Default | Notes |
| --- | -------- | ------- | ----- |
| `SK_KEY` | yes | — | `sk_test_...` / `sk_live_...` |
| `ALLOWED_AVATAR_IDS` | yes | — | Comma list of avatar ids this proxy may mint: the catalog's `avatar_id`, `gen-...` for a developer-portal key |
| `USER_ID_SALT` | recommended | unset | Unset means no `user_id` is sent, so every room starts with no memory |
| `ALLOW_VERBATIM` | no | `false` | Server-side only. Only works for avatars 2wai has enabled for verbatim on your tenant, and a verbatim room can't run Call mode |
| `MINT_RATE_LIMIT` / `MINT_RATE_WINDOW_S` | no | `10` / `60` | Mints per client IP per window, in memory |
| `ALLOWED_AVATAR_HANDLES` | no | unset | Comma list of `owner/name` that limits the catalog route |
| `UPSTREAM` | no | `https://api.2wai.ai` | |
| `ALLOWED_ORIGIN` | no | `*` | Set it to your real origin before shipping |

Errors the proxy produces itself use the gateway's envelope:
`{"error":{"type":"proxy","code":"...","message":"..."}}`. Gateway
errors pass through unchanged as `{error:{type,code,message,request_id}}`.

## Which one to pick

| Runtime | Best for |
| ------- | -------- |
| **node/** | Node 18+ and Express. Plugs into an existing web app, and has the `/brain` routes |
| **python/** | Python 3.11+ and FastAPI. Matches most 2wai backends |
| **cloudflare_worker/** | Edge deploy with zero infra |

## Before customer traffic

These are starting points. Each one has a clearly marked **auth hook**
(`authorizeRequest` / `authorize_request`) that lets everyone through
today. Before you ship:

- **Check your user's login in the auth hook** and return your stable user
  id as `userKey` / `user_key`. That id (not anything the browser sent) is
  then hashed into the brain `user_id`, so memory follows the signed-in
  user. Without it, a `session_key` is only as private as it is random.
  Anyone who knows another visitor's key gets that visitor's conversation.
- **Lock `ALLOWED_ORIGIN`** to your app's origin. A wildcard plus an
  `sk_`-backed proxy is a cross-origin session-mint vending machine.
- **Use a shared rate limiter** when you run more than one process. The
  in-memory one is per process (per isolate on Cloudflare; bind
  `MINT_LIMITER` there). Behind a load balancer, make sure the limiter sees
  the real client IP (node: `TRUST_PROXY`; python: uvicorn
  `--proxy-headers`).
- **Session ownership.** `DELETE /v1/sessions/{sid}` trusts the caller to
  end only its own rooms. With auth in place, record which user minted
  which `session_id` and check it.
- Keep `ALLOW_VERBATIM=false` unless 2wai has enabled verbatim for your
  avatar and tenant.
