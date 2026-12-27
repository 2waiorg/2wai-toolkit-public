# mint_proxy_examples — run commands

Server-side reference implementations of the customer mint proxy. Pick one
language; all three listen on `http://localhost:8787` by default. See
[README.md](README.md) for what each route accepts.

## Node (recommended for local dev)

```powershell
# One-time
cd apps\mint_proxy_examples\node
npm install
copy .env.example .env   # set SK_KEY, ALLOWED_AVATAR_IDS, USER_ID_SALT

# Run
node server.js
# → [mint-proxy] listening on http://localhost:8787
```

This serves `POST /v1/sessions`, `DELETE /v1/sessions/{sid}`,
`GET /v1/avatars/{owner}/{name}`, and `/brain` plus `/brain/stream` (per
`BRAIN_MODE`).

## Python (FastAPI + uvicorn)

```powershell
# One-time
cd apps\mint_proxy_examples\python
pip install -r requirements.txt

# Run
$env:SK_KEY = "sk_test_..."
$env:ALLOWED_AVATAR_IDS = "gen-..."
$env:USER_ID_SALT = "<long random string>"
uvicorn server:app --port 8787
```

## Cloudflare Worker

```powershell
cd apps\mint_proxy_examples\cloudflare_worker
# set ALLOWED_AVATAR_IDS in wrangler.toml, then:
wrangler secret put SK_KEY
wrangler secret put USER_ID_SALT
wrangler dev      # local (reads secrets from a .dev.vars file, not `secret put`)
wrangler deploy   # deploy
```
