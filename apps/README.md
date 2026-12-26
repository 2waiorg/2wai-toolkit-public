# apps/

Reference applications on top of the 2wai Avatar Toolkit — all Flutter, all Transport 0 (LiveKit).

## Start here

1. **The hosted player** (recommended): `TwaiPlayerView` in [`../packages/twai_avatar_sdk_player_view`](../packages/twai_avatar_sdk_player_view/) for Flutter, `<twai-player>` in [`../packages/twai_web_component_t0`](../packages/twai_web_component_t0/) for web pages. The same player 2wai.ai runs, so every player release reaches your app with no SDK update. Each package README has a minimal example.
2. **[`hello_avatar/`](hello_avatar/)**: the smallest app that draws the Transport 0 video in your own widget tree.
3. **[`mint_proxy_examples/`](mint_proxy_examples/)**: the server piece both of the above need. It holds your `sk_` and mints each room.

> **Superseded: the `/speak` apps.** [`twai_api_starter/`](twai_api_starter/), [`avatar_only_flutter/`](avatar_only_flutter/) and the `/speak` button in [`twai_api_demo/`](twai_api_demo/) send replies with `POST /v1/sessions/:sid/speak`. The gateway answers `409 not_available_on_livekit` on every LiveKit session, so they no longer work end to end. They are kept for reference only; each README starts with a banner pointing at the replacement.

## Principle: T0 only

Every sample in this folder uses **Transport 0 (LiveKit)**. The older MSE-over-WebSocket and HTTP POST + WebSocket paths are retired on the production gateway. The [`avatar_player_lab/`](avatar_player_lab/) diagnostic still exercises the pre-T0 shapes side by side for debugging; new consumer code targets T0 directly.

## Samples

| App | Platform | What it is | Status |
|---|---|---|---|
| [`hello_avatar/`](hello_avatar/) | Flutter · Web + iOS + Android + desktop | Smallest working avatar app. Server-owned brain. | Current |
| [`mint_proxy_examples/`](mint_proxy_examples/) | Node / Python / CF Worker | Server-side mint-proxy templates every T0 integrator needs. | Current |
| [`embed/`](embed/) | Web | Showcase for the `<twai-avatar>` / `<twai-chat>` Custom Elements. | Current |
| [`avatar_player_lab/`](avatar_player_lab/) | Flutter · all platforms | Diagnostic lab. Runs several adapters side by side for pipeline debugging. | Diagnostic |
| [`twai_api_demo/`](twai_api_demo/) | Flutter · Web + native | Zero-SDK harness for the raw `/v1/*` wire. Hand-rolled REST + LiveKit. Its `/speak` button is dead on LiveKit. | Teaching artifact |
| [`twai_api_starter/`](twai_api_starter/) | Flutter · Web + iOS + Android + desktop | Echo-mode starter built on `/speak` (409 on LiveKit). | *Superseded* |
| [`avatar_only_flutter/`](avatar_only_flutter/) | Flutter · Web (primary) | Bring-your-own-brain via `/speak` (409 on LiveKit). | *Superseded* |

## See also

- [`../ios-native/`](../ios-native/) — Swift SDK: `TwaiPlayerKit` (the hosted player, the Swift twin of `TwaiPlayerView`) with its [`Samples/HelloPlayer`](../ios-native/Samples/HelloPlayer/) app, and the LiveKit-native `TwaiLiveKitView` with the `HelloAvatar` sample.
- [`../samples/`](../samples/) — web sample track (vanilla JS / React / Next.js), pairs with [`twai-web-sdk`](https://github.com/2waiorg/twai-web-sdk).
- [`../docs/`](../docs/) — toolkit-orientation docs.
- [https://developers.2wai.ai/](https://developers.2wai.ai/) — the dev-docs site.

Some older READMEs and code comments mention apps (`enlighten`, `jesus`, `mmm_demo`, `admin`) that are 2wai-internal and not in this repository.
