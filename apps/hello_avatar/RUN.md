# hello_avatar — run commands

Transport 0 (LiveKit) · smallest possible Flutter app · web + iOS.

Needs the mint proxy running first, with your avatar's `gen-...` id in its
`ALLOWED_AVATAR_IDS`. Full steps (catalog lookup, proxy, app) are in
[README.md](README.md#running).

## Mint proxy

```powershell
cd apps\mint_proxy_examples\node
copy .env.example .env    # set SK_KEY=sk_test_... and ALLOWED_AVATAR_IDS=gen-...
npm install
node server.js
```

## Frontend

```powershell
cd apps\hello_avatar
```

**Web:**
```powershell
flutter run -d chrome --web-port 5177 --dart-define=AVATAR_ID=gen-... --dart-define=IDLE_URL=https://...
```

**iOS** (from Mac):
```bash
flutter run -d <iphone> --dart-define=AVATAR_ID=gen-...
```
