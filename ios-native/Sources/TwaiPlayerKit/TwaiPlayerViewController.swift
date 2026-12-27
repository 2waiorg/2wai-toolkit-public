// The live 2wai avatar player in a WKWebView (UIKit), hosting the player's
// `?embed=partner` protocol through TwaiPartnerHost.
//
// The page talks to the app through a script channel named `TwaiHost` (the
// player looks for `window.TwaiHost.postMessage(string)`), and the app
// answers by calling `window.__twaiPartnerDeliver(json)`. Only this app can
// put `TwaiHost` into the page, so no web page can pose as the host.
// Navigation is pinned to the player's origin, so the microphone grant only
// ever reaches the player. Media may play without a tap (the host tells the
// player so with `autostart`), which is what lets the avatar greet first.
//
// WebView settings, the channel shim and the retain-cycle handling are the
// ones the MMM App Clip (twai_home_shopping HomeShoppingClip/PlayerHost.swift)
// and the 2wai iOS app (2wai-ios TwoWai/Talk/PlayerHost.swift) ship.
//
// App setup: NSMicrophoneUsageDescription in Info.plist (Call mode), and
// iOS 15 or later (WKUIDelegate media-capture permission).

#if canImport(UIKit) && canImport(WebKit)
import UIKit
import WebKit

/// Lets the app act on the player, e.g. send what its own speech-to-text
/// heard. Pass one to `TwaiPlayerView(controller:)` or set
/// `TwaiPlayerViewController.controller`.
@MainActor
public final class TwaiPlayerController: ObservableObject {
    weak var attached: TwaiPlayerViewController?

    public init() {}

    /// Sends `text` as the visitor's turn. False until the player is ready.
    @discardableResult
    public func sendText(_ text: String) -> Bool { attached?.host.sendText(text) ?? false }

    /// A hidden host turn (`TWAI_PROMPT`): the avatar answers it and the text
    /// never shows as the visitor's words, e.g. "introduce the product the
    /// shopper just switched to". False when the player can't take it (not
    /// ready, no `prompt` capability, empty text).
    @discardableResult
    public func prompt(_ text: String) -> Bool { attached?.host.prompt(text) ?? false }

    /// Whether the player has loaded and taken its avatar. False again after
    /// `close()`, until `reload()` brings a player back.
    public var isReady: Bool { attached?.host.playerReady ?? false }

    /// What the loaded player can do. Empty until it loads, and for a player
    /// older than these features.
    public var capabilities: Set<String> { attached?.host.capabilities ?? [] }

    /// Whether the loaded player shows the card. Keep your own product UI
    /// while this is false.
    public var supportsCard: Bool { capabilities.contains("card") }

    /// Restart any paused video in the player (WebKit pauses it when
    /// something takes focus and does not always resume it).
    public func resumeMedia() { attached?.resumeMedia() }

    /// Leave the room: the page goes, and its LiveKit session with it.
    /// Afterwards `isReady` is false and `sendText` / `prompt` return false.
    ///
    /// Ending the session on your server does NOT stop the player: the page
    /// keeps rendering a room that no longer exists. Call this alongside your
    /// own teardown so the host and the player agree.
    public func close() { attached?.close() }

    /// Load the player again, e.g. after `close()`. It says READY and gets
    /// the avatar, card and tools again; a new `sessionKey` makes it a new
    /// conversation. In SwiftUI you can instead give `TwaiPlayerView` a new
    /// `.id(...)`, which builds a fresh player.
    ///
    /// Reusing the `sessionKey` picks that conversation up where it left off:
    /// the player is ready and takes turns, but does **not** greet again, even
    /// though the opener is resent. Give it a new `sessionKey` to start over
    /// and hear the opener (verified on device 2026-12-26).
    public func reload() { attached?.reload() }
}

@MainActor
public final class TwaiPlayerViewController: UIViewController {
    /// The WebView the player runs in. Don't navigate it yourself.
    public let webView: WKWebView

    /// The protocol state machine. Prefer `update(...)` and the controller.
    public let host: TwaiPartnerHost

    /// Optional handle for sending the visitor's words from the app.
    public var controller: TwaiPlayerController? {
        didSet {
            if oldValue !== controller { oldValue?.attached = nil }
            controller?.attached = self
        }
    }

    private let playerURL: URL
    private let playerOrigin: String
    private let autostart: Bool
    private let coordinator: Coordinator
    /// Set by `close()`: messages are dropped and a dead page is not
    /// reloaded until `reload()`.
    private var closed = false

    /// - Parameters:
    ///   - mint: called whenever the player needs a LiveKit room. Mint on
    ///     YOUR server with your Developer API key, never in the app.
    ///   - playerURL: read once.
    ///   - autostart: whether audio may start without a tap inside the
    ///     player. True by default: this WebView allows gestureless playback.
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
        self.playerURL = playerURL
        self.playerOrigin = TwaiPlayerNavigation.origin(of: playerURL) ?? ""
        self.autostart = autostart

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // Media may play without a tap (the player is told so with
        // `autostart`), which is what lets the avatar speak first.
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(
            source: "window.TwaiHost = { postMessage: function (s) { window.webkit.messageHandlers.TwaiHost.postMessage(String(s)); } };",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: config)
        self.webView = webView
        self.host = TwaiPartnerHost(
            send: { [weak webView] message in
                guard let script = TwaiPartnerHost.deliveryScript(for: message) else { return }
                webView?.evaluateJavaScript(script)
            },
            mint: mint,
            onEvent: onEvent)
        self.coordinator = Coordinator()
        super.init(nibName: nil, bundle: nil)

        coordinator.owner = self
        // WKUserContentController holds its handlers strongly; the
        // coordinator only holds this controller weakly, so there is no cycle.
        config.userContentController.add(coordinator, name: "TwaiHost")
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = false
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif

        host.configure(look: look, session: session, autostart: autostart, theme: theme, card: card, tools: tools)
        self.controller = controller
        controller?.attached = self
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public override func loadView() {
        view = webView
    }

    /// Change what the player shows, or the callbacks. A new session key (or
    /// a new avatar) is a new room; the same key with a new context only
    /// updates the context, keeping the room.
    public func update(
        look: TwaiPartnerLook,
        session: TwaiPlayerSession,
        mint: @escaping TwaiPlayerMintHandler,
        onEvent: ((TwaiPlayerEvent) -> Void)?,
        theme: TwaiPlayerTheme? = nil,
        card: TwaiCard? = nil,
        tools: [TwaiHostTool]? = nil
    ) {
        host.setCallbacks(mint: mint, onEvent: onEvent)
        host.configure(look: look, session: session, autostart: autostart, theme: theme, card: card, tools: tools)
    }

    /// Restart any paused video in the player. WebKit pauses the page's video
    /// when something takes focus (e.g. a system overlay) and does not always
    /// resume it, which leaves the avatar black while the room is live.
    public func resumeMedia() {
        webView.evaluateJavaScript("document.querySelectorAll('video').forEach(function (v) { if (v.paused) { v.play().catch(function () {}); } });")
    }

    /// Leave the room: the page goes, and its LiveKit session with it. The
    /// host forgets the player, so `controller.isReady` is false and
    /// `sendText` / `prompt` return false. Ending the session on your server
    /// does not do this; call both.
    public func close() {
        closed = true
        host.reset()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// Load the player again (after `close()`, or to start over). It says
    /// READY and the host resends the avatar, card and tools.
    public func reload() {
        closed = false
        host.reset()
        webView.stopLoading()
        load()
    }

    fileprivate func load() {
        webView.load(URLRequest(url: playerURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30))
    }

    fileprivate func receive(_ raw: String) {
        // A message still in flight from the page close() unloaded.
        guard !closed else { return }
        Task { await host.onPlayerMessage(raw) }
    }

    /// The page's process died (memory pressure): the player is gone, so
    /// the host forgets it, and the page is loaded again unless the app
    /// closed it.
    fileprivate func contentProcessTerminated() {
        host.reset()
        if !closed { load() }
    }

    fileprivate func navigationAllowed(_ url: URL?) -> Bool {
        TwaiPlayerNavigation.allowed(url, playerOrigin: playerOrigin)
    }

    fileprivate func micAllowed(_ origin: WKSecurityOrigin) -> Bool {
        let port = origin.port == 0 ? "" : ":\(origin.port)"
        return "\(origin.protocol)://\(origin.host)\(port)".lowercased() == playerOrigin
    }
}

/// The WebView's delegates and script handler. Holds its controller weakly.
@MainActor
private final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    weak var owner: TwaiPlayerViewController?

    // MARK: The channel

    nonisolated func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let raw = message.body as? String, raw.utf16.count <= 64 * 1024 else { return }
        Task { @MainActor in self.owner?.receive(raw) }
    }

    // MARK: Navigation pinned to the player; microphone only, only for it

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if owner?.navigationAllowed(action.request.url) == true { decisionHandler(.allow); return }
        // A link the player shows (terms, a shop) opens outside the app's
        // player, never inside it.
        if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https" {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let fromPlayer = owner?.micAllowed(origin) == true
        decisionHandler(type == .microphone && fromPlayer ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page's process died (memory pressure). Reload: the player says
        // READY again and the host resends the avatar, card and tools.
        owner?.contentProcessTerminated()
    }
}
#endif
