# 2wai Avatar Toolkit

Developer kit for embedding talking, lip-synced AI avatars into your app. Flutter SDK + iOS native (Swift) SDK + mint-proxy references + wire-protocol docs + working samples. If you want an avatar on your screen that talks over LiveKit against 2wai's render pipeline, this repo is the on-ramp.

**Dev docs + quickstarts:** [https://developers.2wai.ai/](https://developers.2wai.ai/)
**Sign up for an sk_ key:** [https://2wai.ai/developers](https://2wai.ai/developers)

**Live-chat transport: Transport 0 (LiveKit) only.** The older MSE and POST/chat paths are retired on the production gateway.

---

## Start here

There are two working ways to put an avatar in your app. Both need a small server of yours (the **mint proxy**) that holds your `sk_` and mints each LiveKit room; the client never sees the key.

| | What | Where |
|---|---|---|
| **1. The hosted player (recommended)** | The same player 2wai.ai runs, embedded in partner mode (`https://player.2wai.ai/?embed=partner`). Captions, the product card, host tools and reconnects arrive with each player release, with no SDK update. | Flutter: `TwaiPlayerView` in [`packages/twai_avatar_sdk_player_view`](packages/twai_avatar_sdk_player_view/) (an iframe on web, the system WebView on iOS and Android). iOS (Swift): `TwaiPlayerView` (SwiftUI) / `TwaiPlayerViewController` (UIKit) in the `TwaiPlayerKit` product of [`ios-native/`](ios-native/#twaiplayerkit--the-hosted-player-recommended) (a WKWebView; device check app in [`ios-native/Samples/HelloPlayer/`](ios-native/Samples/HelloPlayer/)). Web pages: `<twai-player>` in [`packages/twai_web_component_t0`](packages/twai_web_component_t0/). |
| **2. `hello_avatar` (Transport 0 in your widget tree)** | The smallest app that draws the LiveKit video itself, with `TwaiTransport0Player`. Use it when you need raw control of the stream. | [`apps/hello_avatar/`](apps/hello_avatar/) |

On the web, the hosted player only loads on origins on the player's partner allow list; ask your 2wai contact to add yours. Native builds (iOS, Android) don't need it.

> **Superseded: the `/speak` apps.** `twai_api_starter`, `avatar_only_flutter` and the `/speak` button in `twai_api_demo` send replies with `POST /v1/sessions/:sid/speak`, which the gateway answers with `409 not_available_on_livekit` on every LiveKit session. They are kept for reference only. Each has a banner at the top of its README.

---

## 5 minutes to a talking avatar (`hello_avatar`)

```bash
# 1. Pull Dart deps (workspace-level: resolves every package and app)
flutter pub get

# 2. Start the Node mint proxy (holds your sk_, mints short-lived tokens for the client)
#    Add your sk_ to apps/mint_proxy_examples/node/.env — see that README.
cd apps/mint_proxy_examples/node && npm install && node server.js &

# 3. Run the smallest possible talking-avatar app in a browser
cd apps/hello_avatar && flutter run -d chrome
```

Need a key? Sign up at [2wai.ai/developers](https://2wai.ai/developers). The mint proxy exists so the `sk_` never reaches the client — enforced across every SDK, non-negotiable.

---

## Using `TwaiPlayerView` from your own app

The package isn't on pub.dev. Depend on it from this repo by git:

```yaml
dependencies:
  twai_avatar_sdk_player_view:
    git:
      url: https://github.com/2waiorg/2wai-toolkit-public
      ref: main
      path: packages/twai_avatar_sdk_player_view
```

It needs no `dependency_overrides`. The minimal example, the API and the platform setup (iOS mic usage string, Android permissions, the web allow list) are in [its README](packages/twai_avatar_sdk_player_view/README.md). Your server's mint route is the same as for `hello_avatar`: see [`apps/mint_proxy_examples/`](apps/mint_proxy_examples/).

The Transport 0 packages (`twai_avatar_sdk`, `_livekit` and friends) depend on each other with no source, so a plain git dependency on one of them fails to resolve. Until they get standalone pubspecs, list them as `any` and point every one at this repo under `dependency_overrides`, together with the pins from [Pinned iOS dependencies](#pinned-ios-dependencies-load-bearing):

```yaml
dependencies:
  twai_avatar_sdk: any
  twai_avatar_sdk_livekit: any

dependency_overrides:
  # Same url and ref for each; only `path` changes.
  twai_avatar_sdk:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk}
  twai_avatar_sdk_livekit:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk_livekit}
  twai_avatar_sdk_core:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk_core}
  twai_avatar_sdk_player:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk_player}
  twai_avatar_sdk_video_player:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk_video_player}
  twai_avatar_sdk_web_mse:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_avatar_sdk_web_mse}
  livekit_client: 2.8.1
  flutter_webrtc: 1.4.0
  speech_to_text:
    git: {url: https://github.com/2waiorg/2wai-toolkit-public, ref: main, path: packages/twai_speech_to_text_patched}
```

---

## What's in this repo

| Folder | What |
|---|---|
| [`packages/`](packages/) | The Flutter SDK — `twai_avatar_sdk_player_view` (`TwaiPlayerView`, the hosted player: recommended) and the Transport 0 packages (`twai_avatar_sdk`, `_core`, `_livekit`, `_speech_to_text_patched`), plus internal platform shims and a JS Custom Element package (`twai_web_component_t0`: `<twai-player>` and `<twai-avatar-t0>`). |
| [`ios-native/`](ios-native/) | Swift SDK (SwiftUI, SPM) — `TwaiPlayerKit` (the hosted player in a WKWebView: recommended) + the LiveKit-native `TwaiCore`, `TwaiLiveKit`, `TwaiPlayer` (`TwaiLiveKitView`) library products, with the `HelloPlayer` and `HelloAvatar` samples. iOS 15+. |
| [`apps/`](apps/) | Flutter reference samples (T0 only). See [`apps/README.md`](apps/README.md) for the map. |
| [`samples/`](samples/) | Web sample track (vanilla JS / React / Next.js) — pairs with the TypeScript SDK ([`twai-web-sdk`](https://github.com/2waiorg/twai-web-sdk)). |
| [`docs/`](docs/) | Toolkit-orientation docs — protocol, SDK overview, architecture, mint-proxy, integration gotchas. [`docs/README.md`](docs/README.md) is the map. |
| [`openapi/`](openapi/), [`postman/`](postman/) | API contract + Postman collection — hit the gateway from anything that speaks HTTP. |

---

## Pick a starting sample

| Sample | What it shows | Start here if you want to… |
|---|---|---|
| [`hello_avatar/`](apps/hello_avatar/) | Smallest working T0 avatar | See the minimum shape, then grow from there |
| [`mint_proxy_examples/`](apps/mint_proxy_examples/) | Node / Python / CF Worker mint-proxy templates | Build the server-side piece every integration needs |
| [`embed/`](apps/embed/) | `<twai-avatar>` / `<twai-chat>` Custom Elements | Drop an avatar into a plain HTML page, no framework |
| [`twai_api_demo/`](apps/twai_api_demo/) | Zero-SDK harness, hand-rolled REST + LiveKit in Dart (its `/speak` button is dead) | Understand the raw wire before adopting the SDK |
| [`avatar_player_lab/`](apps/avatar_player_lab/) | Diagnostic lab (also exercises pre-T0 code) | Dig into player internals or debug a pipeline issue |
| [`twai_api_starter/`](apps/twai_api_starter/) | *Superseded:* echo-mode starter built on `/speak` (409 on LiveKit) | Reference only; start from `hello_avatar/` |
| [`avatar_only_flutter/`](apps/avatar_only_flutter/) | *Superseded:* your own LLM via `/speak` (409 on LiveKit) | Reference only |

Full index: [`apps/README.md`](apps/README.md).

---

## Transport 0 code shape

```dart
import 'package:twai_avatar_sdk/twai_avatar_sdk.dart';
import 'package:twai_avatar_sdk_livekit/transport0.dart' as t0;

// 1. Point at your mint proxy. Your server holds the sk_;
//    the client only ever sees the short-lived JWT the proxy returns.
final rest = TwaiApiRestClient(
  baseUrl: Uri.parse('https://your-mint-proxy.example.com'),
  credentials: const AnonymousCredentials(),
);

// 2. Mint closure. Called by the player on connect + reconnect.
Future<t0.MintResult> mint() async {
  final r = await rest.createLiveKitSession(
    TwaiApiLiveKitSessionRequest(avatarId: 'avt_...'),
  );
  return t0.MintResultEnabled(
    url: r.livekitUrl.toString(),
    token: r.participantToken,
    room: r.roomName,
  );
}

// 3. Drop the player widget in.
t0.TwaiTransport0Player(
  mint: mint,
  idleBuilder: (ctx) =>
      NetworkVideoIdle(Uri.parse('https://.../idle.mp4')).build(ctx),
  onSpeaking: (e) => setState(() => _speaking = e.active),
  onReplyText: (e) => print('avatar: ${e.text}'),
);

// 4. Push-to-talk mic — opt-in, zero-config default.
TwaiMicButton(
  transcriber: DefaultTranscriber(),
  enabled: ready && !_speaking,
  onTranscript: (text) => _engine.send(text),
);
```

Full working reference: [`apps/hello_avatar/`](apps/hello_avatar/).

---

## Avatar ids are per-tenant

An `avatar_id` is scoped to your account — the sample `avt_...` in a snippet won't mint on YOUR `sk_`. Full explanation + the canonical 404 shapes: [https://developers.2wai.ai/concepts/#avatar-ids-are-per-tenant](https://developers.2wai.ai/concepts/#avatar-ids-are-per-tenant).

To resolve an avatar's metadata by human handle (display name, idle video, greeting), see the [catalog hydrate guide](https://developers.2wai.ai/guides/catalog-hydrate/).

---

## Pinned iOS dependencies (load-bearing)

Three pins carried as `dependency_overrides` in the root [`pubspec.yaml`](pubspec.yaml):

```yaml
dependency_overrides:
  livekit_client: 2.8.1                            # newer versions break iOS receive-only audio
  flutter_webrtc: 1.4.0                            # pins to WebRTC-SDK pod 144.7559.09
  speech_to_text:                                  # LiveKit iOS coexistence patch
    path: packages/twai_speech_to_text_patched
```

External consumers of the Transport 0 packages must mirror these in their own `pubspec.yaml` — otherwise the avatar goes silent after the first mic turn on iOS. See [`docs/mic_lifecycle_ios_livekit.md`](docs/mic_lifecycle_ios_livekit.md). `TwaiPlayerView` doesn't need them.

---

## Mic — three transcribers ship

| Transcriber | Where it runs | Backend |
|---|---|---|
| `DefaultTranscriber()` | All targets | Browser `SpeechRecognition` on web, platform STT on native. Zero-config. |
| `BrowserSpeechTranscriber` | Web | Chrome / Edge / Safari 14.5+. Free, zero-config. |
| `SpeechToTextTranscriber` | Native | Android `SpeechRecognizer`, iOS `SFSpeechRecognizer`. |
| `HttpSttTranscriber` | Web | POSTs recorded audio to a Whisper-shaped endpoint. For teams running their own STT server. |

With the hosted player, `TwaiPlayerMic` feeds one of these into `TwaiPlayerView` (see its README).

---

## Companion repos + SDKs in other languages

- **Web / TypeScript SDK:** [`2waiorg/twai-web-sdk`](https://github.com/2waiorg/twai-web-sdk) — `@twai/core`, `@twai/player`, `@twai/mic`, `@twai/react`, `@twai/web-component`.
- **iOS native SDK (Swift):** this repo under [`ios-native/`](ios-native/). SwiftUI, SPM, iOS 15+. `TwaiPlayerKit` hosts the hosted player (the Swift twin of the Flutter `TwaiPlayerView`); the LiveKit-native view is `TwaiLiveKitView` (formerly `TwaiPlayerView`). Device-verified on iPhone.
- **Android native SDK (Kotlin):** upon request — Flutter covers Android today from the same codebase as iOS/Web/desktop.
- **Wire protocol spec:** [`2waiorg/twai-protocol`](https://github.com/2waiorg/twai-protocol) — cross-SDK JSON Schemas + conformance vectors.

---

## Where to go next

- **Dev docs site:** [https://developers.2wai.ai/](https://developers.2wai.ai/) — authentication, quickstart, SDKs, guides, API reference, LLM prompts for Claude Code / Cursor.
- **Full code reference:** [`docs/README.md`](docs/README.md) — toolkit-orientation docs. Protocol, SDK overview, mint-proxy, integration gotchas.
- **Pick a sample:** [`apps/README.md`](apps/README.md) — pick one close to your use case and read its code end-to-end.

---

## Issues / feedback

GitHub issues on this repo reach the 2wai team. For enrollment / API-key / account questions, use the Developer Console at [2wai.ai/developers](https://2wai.ai/developers).

This repository is a published snapshot of 2wai's internal toolkit; internal apps, planning docs and ops material are left out, so some older docs mention apps that aren't here.
