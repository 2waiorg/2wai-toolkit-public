# Node / Express mint proxy

Requires Node 18+ (for native `fetch`). Read [../README.md](../README.md)
first. It covers what the browser may send and the security checklist.

## Run

The proxy refuses to start without `SK_KEY` and `ALLOWED_AVATAR_IDS`.

1. Get the `avatar_id` of the avatar you want from the catalog. With a
   developer-portal key it is a `gen-...` id:

   ```
   curl https://api.2wai.ai/v1/avatars/2wai/cleopatra -H "Authorization: Bearer sk_..."
   ```

2. Configure and start the proxy:

   ```
   cp .env.example .env     # set SK_KEY=sk_test_..., ALLOWED_AVATAR_IDS=gen-..., USER_ID_SALT
   npm install
   node server.js           # listening on http://localhost:8787
   ```

   Or without a `.env`:

   ```
   SK_KEY=sk_test_... ALLOWED_AVATAR_IDS=gen-... node server.js
   ```

3. Point the client at `http://localhost:8787`. It mints with
   `POST /v1/sessions` (`{"avatar_id": "gen-..."}`, or no body for the first
   allowed id) and ends with `DELETE /v1/sessions/{session_id}`:

   - `<twai-player mint-url="http://localhost:8787/v1/sessions" end-url="http://localhost:8787/v1/sessions">`
   - [`apps/hello_avatar`](../../hello_avatar/): `flutter run -d chrome --dart-define=AVATAR_ID=gen-...`
   - Your own Dart code:

   ```dart
   final rest = TwaiApiRestClient(
     baseUrl: Uri.parse('http://localhost:8787'),
     credentials: const AnonymousCredentials(),
   );
   ```

## Env

| Var | Default |
| --- | ------- |
| `SK_KEY` | (required) |
| `ALLOWED_AVATAR_IDS` | (required) comma list of `gen-...` ids (or `avt_...` on a hand-provisioned tenant). Other avatar ids get 403; an omitted `avatar_id` uses the first one |
| `USER_ID_SALT` | unset, which means no `user_id` is sent. Set a long random string |
| `ALLOW_VERBATIM` | `false` |
| `MINT_RATE_LIMIT` / `MINT_RATE_WINDOW_S` | `10` / `60` (per client IP) |
| `TRUST_PROXY` | `false`. This is Express `trust proxy` (`true` or a hop count) for running behind a load balancer |
| `ALLOWED_AVATAR_HANDLES` | unset (catalog route serves any handle the `sk_` can see) |
| `UPSTREAM` | `https://api.2wai.ai` |
| `ALLOWED_ORIGIN` | `*` (tighten in prod) |
| `PORT` | `8787` |
| `BRAIN_MODE` | `none` (BYO), `direct` (partner key) or `gateway` (metered, future) |
| `BRAIN_API_KEY` | Required when `BRAIN_MODE=direct`. A `brn_live_...` key from Avatar Studio |
| `BRAIN_BASE_URL` | `https://prod.brain.2wai.ai` (HTTPS enforced) |
| `BRAIN_AVATAR` | `brian-alman` (brain-side avatar slug) |

## The auth hook

`authorizeRequest(req)` in `server.js` runs before every mint and every
`/brain` call. It lets everyone through. Replace it with your own login
check, and return `{ ok: true, userKey: <your user id> }` so the brain
memory is keyed to the signed-in user rather than to whatever the browser
sent.

## Brain source: pick one of three modes

Your client's brain wiring is the same in all three. You only change
this server's env.

The brain chooses **each avatar's model on 2wai's side**. The brain
ignores any model or provider a caller sends, so this proxy has no
model setting. The `/brain` routes send `{message, user_id, avatar}`,
and `user_id` is derived the same way as the mint's.

### Option 1: BYO brain (`BRAIN_MODE=none`, default)

Your app owns the LLM entirely. `/brain` and `/brain/stream` answer
`410 brain_not_configured`.

### Option 2: 2wai brain direct (`BRAIN_MODE=direct`)

> **Paused since 2026-12-26.** The 2wai brain refuses Studio-issued brain keys (`401`) until per-key scoping ships, so `BRAIN_MODE=direct` with a Studio key won't work for now. Pilot partners with a key 2wai configured for them are unaffected. See [Pick your brain source](https://developers.2wai.ai/guides/brain-sources/).

This proxy forwards `POST /brain` and `POST /brain/stream` to
`https://prod.brain.2wai.ai/chat/stream` with your partner `X-API-Key`.
Get a brain caller key (`brn_live_...` or `brn_test_...`) from the 2wai
Avatar Studio under `/developers/brain-keys`. HTTPS is enforced, so a
plain-HTTP `BRAIN_BASE_URL` refuses to boot.

### Option 3: 2wai brain via gateway (`BRAIN_MODE=gateway`)

This mode is not yet shipped on the gateway. It returns 501 until
twai-api exposes `/v1/brain/chat`.

Full comparison and decision tree:
<https://developers.2wai.ai/guides/brain-sources/>

## Catalog (`GET /v1/avatars/{owner}/{name}`)

This route is forwarded to the gateway with the `sk_`, the same way as the
session routes. The gateway does the gen-2wai lookup and the response
shaping. Set `ALLOWED_AVATAR_HANDLES` if your `sk_` can see private
avatars you don't want served to the public.

## Deploy

Any Node host works. For customer apps already running Express, mount the
routes from `server.js` onto your existing app under a prefix like
`/twai`. The SDK's `TwaiApiRestClient` supports prefixed base URLs via
`baseUrl: Uri.parse('https://yourapp.com/twai')`. The rate limiter is in
memory and per process, so use a shared one if you run several.
