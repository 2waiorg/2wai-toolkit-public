# Python / FastAPI mint proxy

Requires Python 3.11+. Read [../README.md](../README.md) first. It covers
what the browser may send and the security checklist.

## Run

```
pip install -r requirements.txt
SK_KEY=sk_test_... ALLOWED_AVATAR_IDS=avt_... USER_ID_SALT=<random> \
  uvicorn server:app --host 0.0.0.0 --port 8787
```

Behind a load balancer, add `--proxy-headers --forwarded-allow-ips=<lb ip>`
so the per-IP mint limit sees the real client IP.

Then point the SDK at `http://localhost:8787`:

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
| `ALLOWED_AVATAR_IDS` | (required) comma list. Other avatar ids get 403; an omitted `avatar_id` uses the first one |
| `USER_ID_SALT` | unset, which means no `user_id` is sent. Set a long random string |
| `ALLOW_VERBATIM` | `false` |
| `MINT_RATE_LIMIT` / `MINT_RATE_WINDOW_S` | `10` / `60` (per client IP, per process) |
| `ALLOWED_AVATAR_HANDLES` | unset (catalog route serves any handle the `sk_` can see) |
| `UPSTREAM` | `https://api.2wai.ai` |
| `ALLOWED_ORIGIN` | `*` (tighten in prod) |

This proxy has no `/brain` routes. Use the node proxy for those, or call
your own LLM.

## The auth hook

`authorize_request(request)` in `server.py` runs before every mint and lets
everyone through. Replace it with your own login check, and return
`{"ok": True, "user_key": <your user id>}` so the brain memory is keyed to
the signed-in user.

## Mount into an existing FastAPI app

The routes in `server.py` are standard FastAPI decorators. Copy them into
your existing router with a prefix:

```python
from fastapi import APIRouter
router = APIRouter(prefix="/twai")
# paste the @app.post / @app.delete / @app.get handlers here, s/@app./@router./g
app.include_router(router)
```

Then the SDK points at `https://yourapp.com/twai`.
