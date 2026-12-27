// The host side of the player's `?embed=partner` protocol (v1), independent
// of how messages travel. A Swift port of the Flutter toolkit's
// packages/twai_avatar_sdk_player_view/lib/src/partner_host.dart; the
// protocol itself is avatar-player src/partner/protocol.ts.
//
// UI-free on purpose (Foundation only): TwaiPlayerViewController wires it to
// a WKWebView, and the unit tests wire it to an array.

import Foundation

@MainActor
public final class TwaiPartnerHost {
    /// The live 2wai avatar player in partner mode. Every app that uses this
    /// host renders the same player, so a player release reaches all of them
    /// with no app rebuild.
    public nonisolated static let defaultPlayerURL = URL(string: "https://player.2wai.ai/?embed=partner")!

    /// Sends one protocol message to the player.
    public typealias Send = @MainActor ([String: Any]) -> Void

    private let send: Send
    private var mint: TwaiPlayerMintHandler
    private var onEvent: ((TwaiPlayerEvent) -> Void)?

    private var look: TwaiPartnerLook?
    private var session: TwaiPlayerSession?
    private var autostart = false
    private var theme: TwaiPlayerTheme?
    private var card: TwaiCard?
    private var sentCard: String?
    private var tools: [TwaiHostTool]?
    private var sentTools: String?

    /// Whether the player has loaded and said READY.
    public private(set) var playerReady = false

    /// What the loaded player can do (`card`, `theme`, `prompt`, `tools`,
    /// `chipInset`); empty until it loads, and for an older player.
    public private(set) var capabilities: Set<String> = []

    public init(send: @escaping Send, mint: @escaping TwaiPlayerMintHandler, onEvent: ((TwaiPlayerEvent) -> Void)? = nil) {
        self.send = send
        self.mint = mint
        self.onEvent = onEvent
    }

    public func setCallbacks(mint: @escaping TwaiPlayerMintHandler, onEvent: ((TwaiPlayerEvent) -> Void)?) {
        self.mint = mint
        self.onEvent = onEvent
    }

    /// Set or change what the player shows. A new session key (or a new
    /// avatar) is handed over as a new session; the same key with a new
    /// context only updates the context, keeping the room.
    public func configure(
        look: TwaiPartnerLook,
        session: TwaiPlayerSession,
        autostart: Bool,
        theme: TwaiPlayerTheme? = nil,
        card: TwaiCard? = nil,
        tools: [TwaiHostTool]? = nil
    ) {
        let prev = self.session
        let prevLook = self.look
        let prevTheme = self.theme
        self.look = look
        self.session = session
        self.autostart = autostart
        self.theme = theme
        self.card = card
        self.tools = tools
        guard playerReady else { return }
        if let prev, let prevLook, prev.sessionKey == session.sessionKey, prevLook.id == look.id {
            if prev.opener != session.opener {
                // The same key and avatar again is a refresh for the player:
                // it keeps the room and takes the new context and opener.
                // Without it, a shopper who switches products before starting
                // hears the opener for the first product while the context
                // describes another.
                sendAvatar()
            } else if prev.context != session.context {
                send(["type": "TWAI_CONTEXT", "v": 1, "context": session.context ?? NSNull()])
            }
            // A new theme in the same room, e.g. the app hid its top bar for
            // the keyboard. Only a player with cap chipInset takes TWAI_THEME.
            if prevTheme != theme && capabilities.contains("chipInset") {
                send(["type": "TWAI_THEME", "v": 1, "theme": (theme ?? TwaiPlayerTheme()).toJSON()])
            }
        } else {
            sendAvatar()
        }
        syncCard()
        syncTools()
    }

    /// Forget the loaded player: the page is gone (closed, or about to be
    /// loaded again). `playerReady` turns false and `capabilities` empty, so
    /// `sendText` and `prompt` return false until a player says READY again.
    /// What the app configured (avatar, session, card, tools) is kept: the
    /// next READY gets all of it.
    public func reset() {
        playerReady = false
        capabilities = []
        sentCard = nil
        sentTools = nil
    }

    /// Send the visitor's words as their own turn, exactly as if typed in
    /// the player (`TWAI_SEND`). For apps that do their own speech-to-text.
    /// Returns false while the player is not ready or the text is empty.
    @discardableResult
    public func sendText(_ text: String) -> Bool {
        let t = TwaiText.trimmed(text)
        guard playerReady, !t.isEmpty else { return false }
        send(["type": "TWAI_SEND", "v": 1, "text": TwaiText.prefixUTF16(t, 1000)])
        return true
    }

    /// A hidden host turn (`TWAI_PROMPT`, player cap `prompt`), capped at 500
    /// characters like the opener. An older player would refuse the message,
    /// so it is only sent when the cap is advertised.
    @discardableResult
    public func prompt(_ text: String) -> Bool {
        let t = TwaiText.trimmed(text)
        guard playerReady, capabilities.contains("prompt"), !t.isEmpty else { return false }
        send(["type": "TWAI_PROMPT", "v": 1, "text": TwaiText.prefixUTF16(t, 500)])
        return true
    }

    /// Feed every message from the player here: the JSON string the native
    /// channel delivers, or an already-decoded dictionary. Anything
    /// unrecognised is ignored. Returns once a mint request is answered.
    public func onPlayerMessage(_ raw: Any?) async {
        guard let msg = Self.decode(raw), let type = msg["type"] as? String else { return }
        switch type {
        case "TWAI_PARTNER_READY":
            let caps = (msg["caps"] as? [Any]) ?? []
            capabilities = Set(caps.compactMap { ($0 as? String).flatMap { $0.utf16.count <= 32 ? $0 : nil } })
            playerReady = true
            onEvent?(.loaded(capabilities: capabilities))
            sendAvatar()
            // A (re)loaded player starts with no card or tools: always resend.
            syncCard(force: true)
            syncTools(force: true)
        case "TWAI_ERROR":
            guard let reason = msg["reason"] as? String, !reason.isEmpty, reason.utf16.count <= 40 else { return }
            let ref = (msg["ref"] as? String).flatMap { $0.utf16.count <= 40 ? $0 : nil }
            let detail = (msg["detail"] as? String).map { TwaiText.prefixUTF16($0, 200) }
            onEvent?(.error(reason: reason, ref: ref, detail: detail))
        case "TWAI_ACTION":
            guard let cardId = msg["cardId"] as? String, let actionId = msg["actionId"] as? String,
                  !cardId.isEmpty, cardId.utf16.count <= 80, !actionId.isEmpty, actionId.utf16.count <= 40 else { return }
            onEvent?(.cardAction(cardId: cardId, actionId: actionId))
        case "TWAI_TOOL_CALL":
            // Only a tool this app declared gets through.
            guard let name = msg["name"] as? String, tools?.contains(where: { $0.name == name }) == true else { return }
            var args: [String: TwaiToolArg] = [:]
            for (k, v) in (msg["args"] as? [String: Any]) ?? [:] {
                if let s = v as? String {
                    args[k] = .string(s)
                } else if let i = Self.integer(v) {
                    args[k] = .integer(i)
                }
            }
            onEvent?(.toolCall(TwaiToolCall(name: name, args: args)))
        case "TWAI_MINT_REQUEST":
            guard let requestId = msg["requestId"] as? String, !requestId.isEmpty, requestId.utf16.count <= 100 else { return }
            await answerMint(requestId)
        case "TWAI_ROOM_READY":
            onEvent?(.roomReady(room: (msg["room"] as? String) ?? ""))
        case "TWAI_TURN_DONE":
            onEvent?(.turnDone)
        case "TWAI_ENDED":
            onEvent?(.sessionEnded(cause: (msg["cause"] as? String) ?? "ended"))
        default:
            return
        }
    }

    // MARK: - Private

    private func sendAvatar() {
        guard let look, let session else { return }
        var m: [String: Any] = [
            "type": "TWAI_PARTNER_AVATAR",
            "v": 1,
            "avatar": look.toJSON(),
            "sessionKey": session.sessionKey,
            "context": session.context ?? NSNull(),
            "opener": session.opener ?? NSNull(),
            "autostart": autostart,
        ]
        if let theme, !theme.isEmpty { m["theme"] = theme.toJSON() }
        send(m)
    }

    /// Sends the card when it changed, and only to a player that can show
    /// one (an older player would refuse the message).
    private func syncCard(force: Bool = false) {
        guard playerReady, capabilities.contains("card") else { return }
        let json: Any = card?.toJSON() ?? NSNull()
        let key = Self.jsonKey(json)
        if !force && key == sentCard { return }
        sentCard = key
        send(["type": "TWAI_CARD", "v": 1, "card": json])
    }

    /// Sends the tools when they changed, and only to a player with cap
    /// `tools` (an older player would refuse the message).
    private func syncTools(force: Bool = false) {
        guard playerReady, capabilities.contains("tools") else { return }
        let json: Any = (tools?.isEmpty ?? true) ? NSNull() : tools!.map { $0.toJSON() }
        let key = Self.jsonKey(json)
        if !force && key == sentTools { return }
        sentTools = key
        send(["type": "TWAI_TOOLS", "v": 1, "tools": json])
    }

    private func answerMint(_ requestId: String) async {
        do {
            let m = try await mint()
            send([
                "type": "TWAI_MINT_RESULT", "v": 1, "requestId": requestId,
                "livekitUrl": m.livekitUrl, "token": m.token, "room": m.room,
            ])
        } catch let e as TwaiMintRefused {
            onEvent?(.mintFailed(status: e.status, error: e))
            var out: [String: Any] = [
                "type": "TWAI_MINT_RESULT", "v": 1, "requestId": requestId,
                "status": e.status, "error": e.message,
            ]
            if let r = e.retryAfterS, r > 0, r <= 3600 { out["retryAfterS"] = r }
            send(out)
        } catch {
            onEvent?(.mintFailed(status: 502, error: error))
            send(["type": "TWAI_MINT_RESULT", "v": 1, "requestId": requestId, "status": 502, "error": "mint failed"])
        }
    }

    /// A JSON string, or an already-decoded dictionary. Strings over 64 KiB
    /// (UTF-16 units, as the player counts) are dropped.
    static func decode(_ raw: Any?) -> [String: Any]? {
        if let s = raw as? String {
            guard s.utf16.count <= 64 * 1024, let data = s.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        return raw as? [String: Any]
    }

    /// A JSON integer. JSONSerialization hands numbers back as NSNumber, and
    /// a Swift `as? Int` would also accept `true` and `false`; Dart's `is int`
    /// does not, so neither does this.
    static func integer(_ v: Any) -> Int? {
        guard let n = v as? NSNumber else { return nil }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, abs(d) <= 9_007_199_254_740_991 else { return nil }
        return n.intValue
    }

    /// A stable string for change detection (sorted keys).
    private static func jsonKey(_ value: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: ["k": value], options: [.sortedKeys]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// The JavaScript that delivers `message` to the player: the JSON wrapped
    /// as a JSON string literal inside the call, so nothing in the message is
    /// ever evaluated as code.
    public nonisolated static func deliveryScript(for message: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let literalData = try? JSONSerialization.data(withJSONObject: [String(decoding: data, as: UTF8.self)]),
              let wrapped = String(data: literalData, encoding: .utf8) else { return nil }
        let literal = String(wrapped.dropFirst().dropLast()) // ["..."] -> "..."
        return "window.__twaiPartnerDeliver && window.__twaiPartnerDeliver(\(literal))"
    }
}
