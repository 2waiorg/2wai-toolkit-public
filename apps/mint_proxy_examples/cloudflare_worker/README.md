# Cloudflare Worker mint proxy

Zero-infra, edge-deployed. Read [../README.md](../README.md) first. It
covers what the browser may send and the security checklist.

## Deploy

```
npm install -g wrangler
wrangler login
# edit wrangler.toml: ALLOWED_AVATAR_IDS (required), ALLOWED_ORIGIN
wrangler secret put SK_KEY         # paste sk_test_... at the prompt
wrangler secret put USER_ID_SALT   # a long random string
wrangler deploy
```

Wrangler prints a URL like `https://twai-mint-proxy.<you>.workers.dev`.
Point the SDK at it:

```dart
final rest = TwaiApiRestClient(
  baseUrl: Uri.parse('https://twai-mint-proxy.your.workers.dev'),
  credentials: const AnonymousCredentials(),
);
```

## Env

| Name | Kind | Default |
| ---- | ---- | ------- |
| `SK_KEY` | secret | (required) |
| `USER_ID_SALT` | secret | unset, which means no `user_id` is sent |
| `ALLOWED_AVATAR_IDS` | var | (required) comma list. Other avatar ids get 403; an omitted `avatar_id` uses the first one |
| `ALLOW_VERBATIM` | var | `"false"` |
| `MINT_RATE_LIMIT` / `MINT_RATE_WINDOW_S` | var | `10` / `60` |
| `ALLOWED_AVATAR_HANDLES` | var | unset (catalog route serves any handle the `sk_` can see) |
| `UPSTREAM` | var | `https://api.2wai.ai` |
| `ALLOWED_ORIGIN` | var | `*` (tighten in prod) |
| `MINT_LIMITER` | ratelimit binding | optional; see below |

## Rate limiting

Without a binding, the Worker keeps an in-memory per-IP counter
(`cf-connecting-ip`). Cloudflare runs many isolates, so that is only a
soft limit. For a real limit, uncomment the `[[ratelimits]]` block in
`wrangler.toml`. When `MINT_LIMITER` is bound, the Worker uses it instead.

## The auth hook

`authorizeRequest(request, env)` in `worker.js` runs before every mint and
lets everyone through. Replace it with your own login check (cookie, JWT,
Cloudflare Access) and return `{ ok: true, userKey: <your user id> }`.

## Configure per environment

```toml
[env.production.vars]
ALLOWED_ORIGIN = "https://myapp.com"
ALLOWED_AVATAR_IDS = "gen-..."
```

Then run `wrangler deploy --env production`.

## Custom domain

To point the SDK at `https://myapp.com/twai` instead of the workers.dev
subdomain, add a route in the Cloudflare dashboard: Workers & Pages →
your worker → Triggers → Add Custom Domain → `myapp.com/twai/*`.
