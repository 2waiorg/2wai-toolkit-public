# twai_api_demo

> **Superseded (2026-12).** This app sends replies with `POST /v1/sessions/:sid/speak`. The gateway answers `409 not_available_on_livekit` on LiveKit sessions, which is every session since 2026-11-20, so the BYO-brain `/speak` button no longer works. Kept for reference only.
>
> Use instead:
> - **Server-owned brain:** [`hello_avatar/`](../hello_avatar/) sends turns on the room chat topic with `TwaiTransport0Player.send()`.
> - **Hosted player:** `TwaiPlayerView` (`packages/twai_avatar_sdk_player_view`) or `<twai-player>`. See the [toolkit README](../../README.md).
> - **Exact text from your own brain:** the mint takes `verbatim: true` and speaks on `lk.say`. The SDK doesn't support it yet (alignment plan Phase 2.4). It needs the avatar enabled on the 2wai side. See developers.2wai.ai *Bring your own brain*.

**Raw-wire teaching artifact.** Direct exercise of the twai-api gateway on Transport 0 (LiveKit) with **zero** `twai_avatar_sdk_*` deps — uses `livekit_client` directly.

Use to prove the gateway + T0 wire behavior before adopting the higher-level SDK.

## What this app is (and isn't)

This is not the app you build with. This is the app you read to understand what the SDK abstracts.

- **Is:** direct `POST /v1/sessions` → mint LiveKit token → `Room.connect(url, token)` → data-topic subscription → `send()` an `lk.chat` envelope → decode `2wai.reply` frames by hand.
- **Isn't:** ergonomic. There is no `TwaiTransport0Player` widget wrapping the lifecycle, no reconnect discipline, no idle-video crossfade, no mic button. Every wire concern is visible in the source.

If you want a real integration, use [`../twai_api_starter`](../twai_api_starter) (SDK + mint-proxy pattern) or [`../enlighten`](../enlighten) (full customer shape).

## Deliberately not using the SDK

The pubspec declares zero `twai_avatar_sdk_*` dependencies. That's the point — if the wire changes in a way this app doesn't tolerate, the SDK abstraction has failed; if this app works and the SDK-based apps don't, the SDK has a bug the wire doesn't share.

For the same reason, this app deliberately **does not** wire the `TwaiMicButton` — mic is an SDK feature, so its absence keeps the "zero SDK deps" invariant clean.

## Run

See [`RUN.md`](RUN.md) for platform-specific commands. Two-shell setup: mint proxy in one, `flutter run` in the other.

## Related

- Wire spec: [wiki.2wai.ai/avatar-toolkit/protocol/livekit/](https://wiki.2wai.ai/avatar-toolkit/protocol/livekit/)
- SDK-based version of this app: [`../twai_api_starter`](../twai_api_starter)
- Full customer-shape reference: [`../enlighten`](../enlighten)
- Toolkit architecture: [`../../docs/architecture.md`](../../docs/architecture.md)
