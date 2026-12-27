# TwaiAvatarKit — iOS native SDK (v0.1)

Native Swift SDK for the 2wai Avatar Toolkit. Two ways in: **`TwaiPlayerKit`**, the hosted 2wai player in a WKWebView (recommended, below), and the LiveKit-native Transport 0 stack (`TwaiCore` + `TwaiLiveKit` + `TwaiPlayer`). Mint-proxy pattern, SwiftUI-first. Ships as a Swift Package.

**Status: v0.1 shipped and device-verified** on physical iPhone (greeting plays, audio plays, Q&A loop works, idle video works). Open in Xcode, build + run `Samples/HelloAvatar/` against a running mint proxy.

v0.1 scope: `TwaiCore` + `TwaiLiveKit` + `TwaiPlayer` + one sample. Mic + full catalog hydrate wiring deferred to v0.2.

## Install

Add to your `Package.swift`:

```swift
dependencies: [
    // While the SDK lives inside 2wai-toolkit:
    .package(url: "https://github.com/2waiorg/2wai-toolkit-public", branch: "main"),
    // Or a tagged release once we cut one.
]
```

Then depend on the product you need:

```swift
.target(name: "YourApp", dependencies: [
    .product(name: "TwaiPlayer", package: "2wai-toolkit"),
])
```

> **Note.** The sibling SPM package lives at `ios-native/Package.swift` inside `2wai-toolkit`. SPM supports consuming a nested package via `path:` or sibling checkout; the plan is to extract this to a sibling repo (`2waiorg/twai-ios-sdk`) once the shape is iPhone-verified.

Requires: **iOS 15+**, **Swift 5.9+**, Xcode 15+.

## TwaiPlayerKit — the hosted player (recommended)

`TwaiPlayerKit` puts the live 2wai player (`https://player.2wai.ai/?embed=partner`) in a `WKWebView` and speaks its partner protocol v1 for you. It is the Swift twin of the Flutter toolkit's `TwaiPlayerView` ([`packages/twai_avatar_sdk_player_view`](../packages/twai_avatar_sdk_player_view/)): every app renders the same player, so a player release reaches all of them with no app rebuild. Your app only mints the room, on your server, with your Developer API key. It has no LiveKit dependency.

> **Unbuilt.** Written on Windows with no Swift toolchain, so this has never been compiled or run. It needs a Mac build (`xcodebuild test` on an iOS simulator for `TwaiPlayerKitTests`) and a device check before anyone relies on it. The WebView settings, channel shim and navigation and microphone rules are copied from two Swift hosts that do ship (the MMM App Clip and the 2wai iOS app); the protocol state machine is a line-by-line port of the Dart `partner_host.dart`.

```swift
.product(name: "TwaiPlayerKit", package: "2wai-toolkit")
```

```swift
import SwiftUI
import TwaiPlayerKit

struct ShopScreen: View {
    @StateObject private var player = TwaiPlayerController()
    let product: Product

    var body: some View {
        TwaiPlayerView(
            look: TwaiPartnerLook(id: "gen-...", name: "Vi", idleUrl: "https://.../idle.mp4"),
            session: TwaiPlayerSession(sessionKey: deviceId, context: product.facts, opener: "Introduce \(product.name)."),
            mint: {
                // POST to YOUR server, which calls POST /v1/sessions with your sk_.
                let r = try await myServer.mintTwaiRoom()
                return TwaiPlayerMint(livekitUrl: r.livekitUrl, token: r.participantToken, room: r.roomName)
                // Refuse with a status the player can explain:
                // throw TwaiMintRefused(status: 429, message: "busy", retryAfterS: 30)
            },
            onEvent: { event in
                switch event {
                case .toolCall(let call) where call.name == "host_add_to_cart":
                    cart.add(sku: call.string("sku"), qty: call.integer("qty") ?? 1)
                case .cardAction(let cardId, _):
                    cart.add(sku: cardId, qty: 1)
                case .error(let reason, let ref, _):
                    print("player refused \(ref ?? "?"): \(reason)")
                default:
                    break
                }
            },
            theme: TwaiPlayerTheme(accent: "#d4af37"),
            card: TwaiCard(id: product.sku, title: product.name, price: product.price,
                           action: TwaiCardAction(id: "add", label: "Add to cart")),
            tools: [TwaiHostTool(name: "host_add_to_cart", description: "Add the product to the cart.", parameters: [
                .string("sku", enumValues: catalog.skus),
                .integer("qty", minimum: 1, maximum: 5),
            ])],
            controller: player
        )
        .ignoresSafeArea()
    }
}
```

- A new `sessionKey` (or a new look) is a new room and conversation; a new `context` alone keeps the room; a new `opener` on the same room refreshes it.
- `card`, `tools` and `theme` are sent only to a player that advertises the capability on `TWAI_PARTNER_READY`, and are resent after every READY (a reloaded player starts empty).
- `.toolCall` only fires for a tool you declared; its `args` hold strings and integers only.
- `player.sendText(_:)` sends your own speech-to-text as the visitor's turn; `player.prompt(_:)` is a hidden host turn (cap `prompt`).
- UIKit: `TwaiPlayerViewController(look:session:mint:onEvent:...)`, then `update(...)` when anything changes. `close()` leaves the room and `reload()` loads the player again.
- **Ending the session on your server does not stop the player; call `player.close()` too.** After `close()`, `isReady` is false and `sendText` / `prompt` return false. To open it again, call `player.reload()` (the player says READY and gets the avatar, card and tools again), or give `TwaiPlayerView` a new `.id(...)`. A `reload()` that reuses the `sessionKey` resumes that conversation — ready and taking turns, but no greeting; pass a new `sessionKey` to start over and hear the opener.
- `TwaiPartnerHost` is the UI-free protocol state machine, if you need to drive the player through some other transport.
- App setup: `NSMicrophoneUsageDescription` in Info.plist (Call mode). Navigation is pinned to the player's origin and the microphone is granted to that origin only.

> **Renamed.** The LiveKit-native SwiftUI view in the `TwaiPlayer` product was `TwaiPlayerView`; it is now `TwaiLiveKitView`, so the name `TwaiPlayerView` matches the Flutter toolkit's hosted player. There is no deprecated alias: a `TwaiPlayer.TwaiPlayerView` typealias would make `TwaiPlayerView` ambiguous in any file that imports both products.

## Quickstart (Flow 1 — mint and play, LiveKit-native)

```swift
import SwiftUI
import TwaiCore
import TwaiLiveKit
import TwaiPlayer

struct AvatarScreen: View {
    @State private var handle: TwaiPlayerHandle?

    private let api = TwaiAPIClient(
        credentials: .mintProxy(url: URL(string: "https://my-app.com/mint-proxy/v1/sessions")!)
    )

    var body: some View {
        TwaiLiveKitView(mint: mint)
            .onReady { handle = $0 }
            .task {
                try? await handle?.send("Hi — tell me what you can do.")
            }
    }

    private func mint() async -> TwaiMintResult {
        do {
            let session = try await api.createSession(.init(
                avatarId: "avt_...",
                voiceId: "vc_...",
                mode: .video
            ))
            return .enabled(url: session.livekitUrl, token: session.participantToken, room: session.roomName)
        } catch {
            return .unavailable(message: "\(error)", cause: error)
        }
    }
}
```

Point `mint-proxy` at a running mint proxy. The toolkit ships a Node reference at [`apps/mint_proxy_examples/node/`](../apps/mint_proxy_examples/node/) — bring up with your `sk_` and point `MINT_PROXY_URL` at it.

Full working sample: [`Samples/HelloAvatar/`](Samples/HelloAvatar/).

## Package layout

```
ios-native/
├── Package.swift                     SPM manifest, 4 library products
├── Sources/
│   ├── TwaiCore/                     Pure Swift — types, REST, credentials, errors
│   │   ├── TwaiAPI.swift             TwaiAPI.Avatar / AvatarResult / GreetingPayload / SessionRequest / SessionResponse
│   │   ├── TwaiAPIClient.swift       actor TwaiAPIClient — createSession + getAvatar
│   │   ├── TwaiCredentials.swift     enum — .mintProxy(url:) + ._rawSecretKey
│   │   └── TwaiError.swift           typed error ladder (missingKey, invalidKey, noSuchAvatar, rateLimited, ...)
│   ├── TwaiLiveKit/                  Transport 0 — port of Dart engine.dart
│   │   ├── TwaiEngine.swift          @MainActor class — owns Room, mint flow, event stream
│   │   ├── TwaiMint.swift            TwaiMintResult + TwaiMintClosure typealias
│   │   ├── TwaiEnvelope.swift        TwaiChatEnvelope + TwaiReplyFrame (byte-parallel to Dart)
│   │   └── TwaiEngineEvent.swift     TwaiEngineEvent + TwaiEngineState
│   ├── TwaiPlayer/                   SwiftUI — LiveKit-native view
│   │   ├── TwaiLiveKitView.swift     SwiftUI View — ZStack of agent VideoView + overlays
│   │   └── TwaiPlayerHandle.swift    Imperative control surface (send, disconnect, state)
│   └── TwaiPlayerKit/                The hosted player (WKWebView + partner protocol)
│       ├── TwaiPartnerHost.swift     Protocol state machine (Foundation only)
│       ├── TwaiPlayerTypes.swift     Look, session, card, theme, tools, mint, events
│       ├── TwaiPlayerNavigation.swift  Navigation pinned to the player's origin
│       ├── TwaiPlayerViewController.swift  UIKit host + TwaiPlayerController
│       └── TwaiPlayerView.swift      SwiftUI wrapper
├── Tests/
│   ├── TwaiCoreTests/
│   │   └── TwaiAPITests.swift        Codable round-trips + error ladder + credentials shape
│   └── TwaiPlayerKitTests/
│       └── TwaiPartnerHostTests.swift  Decode, READY resend, mint answer/refusal, tool filtering
└── Samples/
    └── HelloAvatar/                  Minimum-possible SwiftUI sample (~70 LOC)
        ├── Package.swift
        └── HelloAvatar/HelloAvatarApp.swift
```

## v0.1 scope

In:
- `TwaiCore`: REST client (`createSession`, `getAvatar`), typed errors, mint-proxy credentials.
- `TwaiLiveKit`: Transport 0 engine with mint-closure pattern, LiveKit room lifecycle, chat envelope encode/decode, speaking + reply events.
- `TwaiPlayer`: `TwaiLiveKitView` SwiftUI widget + `TwaiPlayerHandle` imperative API.
- One sample app proving mint-and-play.

Deferred to v0.2:
- `TwaiMic` + `TwaiTranscriber` — mic lifecycle gets its own iPhone-verified pass (see memory `reference_qai_mic_pattern` + `project_jesus_ios_outstanding_issues` for the iOS mic gotchas).
- UIKit `UIViewRepresentable` wrapper (SwiftUI only in v0.1).
- `TwaiProtocol` conformance against `2waiorg/twai-protocol` golden vectors — needs Swift codegen added to that repo first (currently Dart + TS only).
- Full catalog-hydrate UI wiring (greeting playback, intro-vs-return consumption).
- XCFramework distribution (SPM only in v0.1).
- Call mode (deferred until Mason's web SDK PR #4 lands + the Dart port stabilizes).

## Known caveats

- **Mint-proxy GET route for catalog hydrate is a convention.** `TwaiAPIClient.getAvatar` derives the hydrate URL by stripping `/v1/sessions` from the mint-proxy URL and appending `/v1/avatars/{owner}/{name}`. If your mint proxy's path layout differs, override the gateway base URL or extend the client to accept a per-route URL template.
- **Catalog hydrate returns a gen RID that today's mint path doesn't accept.** Use the per-tenant `avt_...` from your account for `createSession` and treat `getAvatar()` output as metadata only. See [the dev docs tenancy explainer](https://developers.2wai.ai/concepts/#avatar-ids-are-per-tenant).

## Related

- [Flutter SDK](../packages/) — the sibling implementation. Transport 0 engine source: [`packages/twai_avatar_sdk_livekit/lib/src/transport0/`](../packages/twai_avatar_sdk_livekit/lib/src/transport0/).
- [TypeScript SDK](https://github.com/2waiorg/twai-web-sdk) — the web sibling.
- [Dev docs](https://developers.2wai.ai/sdks/ios-native/) — iOS native SDK page with the public quickstart.
