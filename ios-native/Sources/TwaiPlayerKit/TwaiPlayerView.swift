// SwiftUI face of TwaiPlayerViewController: the Swift twin of the Flutter
// toolkit's TwaiPlayerView (packages/twai_avatar_sdk_player_view).

#if canImport(UIKit) && canImport(WebKit) && canImport(SwiftUI)
import SwiftUI

/// The live 2wai avatar player, hosted inside a SwiftUI app.
///
/// Every app gets the same player (`https://player.2wai.ai/?embed=partner`),
/// so its updates reach all of them at once.
///
/// `mint` is called whenever the player needs a LiveKit room (first connect,
/// reconnect, resume after a quiet timeout). Mint on YOUR server with your
/// Developer API key, never in the app. A new `session.sessionKey` starts a
/// new room; a new `session.context` alone keeps it.
///
/// ```swift
/// TwaiPlayerView(
///     look: TwaiPartnerLook(id: "gen-...", name: "Vi", idleUrl: "https://.../idle.mp4"),
///     session: TwaiPlayerSession(sessionKey: deviceId, context: productFacts),
///     mint: { try await myServer.mintTwaiRoom() },
///     onEvent: { event in if case .toolCall(let call) = event { cart.handle(call) } }
/// )
/// .ignoresSafeArea()
/// ```
///
/// Ending the session on your server does not stop the player. Call
/// `controller.close()` as well. To open it again, call
/// `controller.reload()`, or give the view a new `.id(...)` so SwiftUI builds
/// a fresh player.
public struct TwaiPlayerView: UIViewControllerRepresentable {
    public let look: TwaiPartnerLook
    public let session: TwaiPlayerSession
    public let mint: TwaiPlayerMintHandler
    public let onEvent: ((TwaiPlayerEvent) -> Void)?
    /// Read once; give the view a new `.id(...)` to load a different player.
    public let playerURL: URL
    /// Read once. Whether audio may start without a tap inside the player.
    public let autostart: Bool
    /// Your colours inside the player, and how much of its top your own bar
    /// covers.
    public let theme: TwaiPlayerTheme?
    /// The item on the player's card, or nil for none. Give it a new value
    /// (e.g. a new action label after Add to cart) to update it in place; the
    /// press arrives as `.cardAction` through `onEvent`.
    public let card: TwaiCard?
    /// Actions the avatar can take in your app (player cap `tools`).
    public let tools: [TwaiHostTool]?
    /// Optional handle for sending the visitor's words from the app.
    public let controller: TwaiPlayerController?

    public init(
        look: TwaiPartnerLook,
        session: TwaiPlayerSession,
        mint: @escaping TwaiPlayerMintHandler,
        onEvent: ((TwaiPlayerEvent) -> Void)? = nil,
        playerURL: URL = TwaiPartnerHost.defaultPlayerURL,
        autostart: Bool = true,
        theme: TwaiPlayerTheme? = nil,
        card: TwaiCard? = nil,
        tools: [TwaiHostTool]? = nil,
        controller: TwaiPlayerController? = nil
    ) {
        self.look = look
        self.session = session
        self.mint = mint
        self.onEvent = onEvent
        self.playerURL = playerURL
        self.autostart = autostart
        self.theme = theme
        self.card = card
        self.tools = tools
        self.controller = controller
    }

    public func makeUIViewController(context: Context) -> TwaiPlayerViewController {
        TwaiPlayerViewController(
            look: look, session: session, mint: mint, onEvent: onEvent,
            playerURL: playerURL, autostart: autostart,
            theme: theme, card: card, tools: tools, controller: controller)
    }

    public func updateUIViewController(_ vc: TwaiPlayerViewController, context: Context) {
        if vc.controller !== controller { vc.controller = controller }
        vc.update(look: look, session: session, mint: mint, onEvent: onEvent, theme: theme, card: card, tools: tools)
    }

    public static func dismantleUIViewController(_ vc: TwaiPlayerViewController, coordinator: Void) {
        vc.controller = nil
        vc.close()
    }
}
#endif
