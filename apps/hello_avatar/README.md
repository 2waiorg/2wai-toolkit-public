# hello_avatar

The **smallest possible 2wai Avatar app** on Transport 0 (LiveKit). One screen, one widget, one send button, one mic button. Reference implementation of the minimum-viable T0 embed.

If you're new to the toolkit, read this app's `lib/main.dart` (~150 LOC) top-to-bottom before touching any of the fuller samples.

## What it uses

- **[`TwaiTransport0Player`](../../packages/twai_avatar_sdk_livekit/lib/src/transport0/twai_transport0_player.dart)** — the drop-in T0 widget. Consumer provides a mint closure + an idle-video URL + a handful of callbacks.
- **[`TwaiMicButton`](../../packages/twai_avatar_sdk/lib/src/twai_mic_button.dart)** — push-to-talk / tap-to-toggle mic button. Zero-config default via `DefaultTranscriber()` (browser `SpeechRecognition` on web, `speech_to_text` on native).
- **[`TwaiApiRestClient`](../../packages/twai_avatar_sdk_core/lib/src/adapters/twai_api/twai_api_client.dart)** — REST client for `POST /v1/sessions` against a customer's mint proxy.
- **[`NetworkVideoIdle`](../../packages/twai_avatar_sdk/lib/src/avatar_idle_source.dart)** — looping idle video source.

What's NOT here: reconnect discipline, chat log, status badge, styled UI, error surfacing. If you want those without writing them, use the hosted player instead: `TwaiPlayerView` in [`packages/twai_avatar_sdk_player_view`](../../packages/twai_avatar_sdk_player_view/) handles reconnects, captions and errors inside the player.

## Running

You need an `sk_test_...` key from the developer portal and the `gen-...` id of
an avatar it can mint. Three steps, in this order.

**1. Look up the avatar** in the catalog (here `2wai/cleopatra`). Note its
`avatar_id` (`gen-` plus 26 letters and digits) and `idle_url`:

```bash
curl https://api.2wai.ai/v1/avatars/2wai/cleopatra \
  -H "Authorization: Bearer sk_..."
```

**2. Start the mint proxy** (leave it running). It refuses to start without
`SK_KEY` and `ALLOWED_AVATAR_IDS`, and it only mints the ids in that list:

```bash
cd apps/mint_proxy_examples/node
cp .env.example .env    # set SK_KEY=sk_test_... and ALLOWED_AVATAR_IDS=gen-...
npm install
node server.js          # http://localhost:8787
```

**3. Run the app** with the same id. `AVATAR_ID` is required: without it the
app shows how to set it and mints nothing.

```bash
cd apps/hello_avatar
flutter run -d chrome --dart-define=AVATAR_ID=gen-... --dart-define=IDLE_URL=https://...
flutter run -d <device-id> --dart-define=AVATAR_ID=gen-...      # iOS
```

The app ends its session (`DELETE /v1/sessions/{id}` through the proxy) when
it is closed, and ends the old one when a reconnect mints a new room.

## Config (dart-define)

| Name | Required | Default | |
|---|---|---|---|
| `AVATAR_ID` | yes | none | The catalog's `avatar_id` (`gen-...`). Must be in the proxy's `ALLOWED_AVATAR_IDS` |
| `IDLE_URL` | no | none (black until live) | The looping idle video, e.g. the catalog's `idle_url` |
| `MINT_PROXY_URL` | no | `http://localhost:8787` | Your mint proxy |
| `STT_URL` | no | none | Switches the mic to `HttpSttTranscriber` |

## Read next

- [`TwaiPlayerView`](../../packages/twai_avatar_sdk_player_view/README.md) — the hosted player, the recommended path when you don't need the raw stream.
- [Mint proxy examples](../mint_proxy_examples/) — the server piece (Node / Python / Cloudflare Worker).
- [Toolkit architecture](../../docs/architecture.md).
- [iOS mic + LiveKit coexistence](../../docs/mic_lifecycle_ios_livekit.md) — why the workspace pins `speech_to_text` to a patched copy.
