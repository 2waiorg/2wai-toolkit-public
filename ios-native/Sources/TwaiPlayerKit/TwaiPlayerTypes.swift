// Public types for TwaiPlayerView / TwaiPlayerViewController.
//
// A Swift port of the Flutter toolkit's
// packages/twai_avatar_sdk_player_view/lib/src/types.dart. Field names,
// limits and JSON shapes are the player's partner protocol v1
// (avatar-player src/partner/protocol.ts + docs/partner-protocol.md).
//
// Pure Foundation: no UIKit, no WebKit, so it builds and tests on macOS.

import Foundation

/// The avatar to show, as the Developer API describes it
/// (`GET /v1/avatars/{owner}/{name}`: `avatar_id`, `display_name`,
/// `idle_url`, `poster_url`).
public struct TwaiPartnerLook: Equatable, Sendable {
    /// The `avatar_id` your server mints with (`gen-...` or `avt_...`).
    public var id: String
    public var name: String
    /// https idle loop shown before and between replies.
    public var idleUrl: String
    public var posterUrl: String?

    public init(id: String, name: String, idleUrl: String, posterUrl: String? = nil) {
        self.id = id
        self.name = name
        self.idleUrl = idleUrl
        self.posterUrl = posterUrl
    }

    func toJSON() -> [String: Any] {
        var m: [String: Any] = ["id": id, "name": name, "idleUrl": idleUrl]
        if let posterUrl { m["posterUrl"] = posterUrl }
        return m
    }
}

/// One conversation. A new `sessionKey` is a new room: the player tears down
/// and asks for a fresh mint, so your server can derive a fresh brain user id
/// from it (one per device, per product, per demo run is the pattern).
/// Changing only `context` keeps the room.
public struct TwaiPlayerSession: Equatable, Sendable {
    public var sessionKey: String
    /// Hidden context sent with every turn as `avatar_state_block` (for a
    /// shopping host: the product on screen and its approved facts). At most
    /// 3,600 characters (player v137; 3,000 before); the player cuts the rest
    /// and reports `context_truncated`.
    public var context: String?
    /// Hidden first turn, sent once per `sessionKey` so the avatar speaks
    /// first. Never shown in the transcript. At most 500 characters.
    public var opener: String?

    public init(sessionKey: String, context: String? = nil, opener: String? = nil) {
        self.sessionKey = sessionKey
        self.context = context
        self.opener = opener
    }
}

/// The primary button on a `TwaiCard`, e.g. Add to cart.
public struct TwaiCardAction: Equatable, Sendable {
    /// Echoed back in `.cardAction`. Letters, digits, `_` and `-` (at most 40).
    public var id: String
    /// At most 24 characters.
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// An item the player shows on its card, over the stage: a product for a
/// shopping host, or anything with a title and one action. Display strings
/// only: format money and words in the app; the player renders them as text.
/// Longer strings are cut to the player's limits before sending.
public struct TwaiCard: Equatable, Sendable {
    /// Echoed back in `.cardAction`; the same id keeps the card open across
    /// an update (e.g. a new action label).
    public var id: String
    public var title: String
    /// A small label above the title, e.g. "Item E-319761".
    public var eyebrow: String?
    /// e.g. "$74.99", and the struck-through `compareAt` e.g. "$149.98".
    public var price: String?
    public var compareAt: String?
    /// A short line beside the price on the open card, e.g. "3 × $24.99".
    public var note: String?
    /// https only.
    public var imageUrl: String?
    /// Up to 5 lines on the open card.
    public var details: [String]
    /// Fine print at the bottom of the open card.
    public var fine: String?
    public var action: TwaiCardAction?

    public init(
        id: String,
        title: String,
        eyebrow: String? = nil,
        price: String? = nil,
        compareAt: String? = nil,
        note: String? = nil,
        imageUrl: String? = nil,
        details: [String] = [],
        fine: String? = nil,
        action: TwaiCardAction? = nil
    ) {
        self.id = id
        self.title = title
        self.eyebrow = eyebrow
        self.price = price
        self.compareAt = compareAt
        self.note = note
        self.imageUrl = imageUrl
        self.details = details
        self.fine = fine
        self.action = action
    }

    func toJSON() -> [String: Any] {
        func cut(_ s: String, _ max: Int) -> String {
            let t = TwaiText.trimmed(s)
            if t.utf16.count <= max { return t }
            return TwaiText.trimmedRight(TwaiText.prefixUTF16(t, max - 1)) + "…"
        }
        func opt(_ s: String?, _ max: Int) -> String? {
            guard let s, !TwaiText.trimmed(s).isEmpty else { return nil }
            return cut(s, max)
        }
        // An id is echoed back, so it is cut plainly, never with an ellipsis.
        var m: [String: Any] = ["id": TwaiText.prefixUTF16(id, 80), "title": cut(title, 120)]
        if let v = opt(eyebrow, 24) { m["eyebrow"] = v }
        if let v = opt(price, 24) { m["price"] = v }
        if let v = opt(compareAt, 24) { m["compareAt"] = v }
        if let v = opt(note, 32) { m["note"] = v }
        if let imageUrl, imageUrl.hasPrefix("https://") { m["imageUrl"] = imageUrl }
        if !details.isEmpty {
            m["details"] = details.filter { !TwaiText.trimmed($0).isEmpty }.prefix(5).map { cut($0, 140) }
        }
        if let v = opt(fine, 120) { m["fine"] = v }
        if let action { m["action"] = ["id": action.id, "label": cut(action.label, 24)] }
        return m
    }
}

/// The app's colours and layout, applied inside the player. `accent`
/// (`#rrggbb`) paints the card's action button; the player picks dark or
/// light text for it. `topInset` is how many points at the top of the player
/// the app's own bar covers, status bar included (player cap `chipInset`;
/// at most 240); the player keeps its AI-host chip below it. A changed theme
/// reaches a capable player in the same room.
public struct TwaiPlayerTheme: Equatable, Sendable {
    public var accent: String?
    public var topInset: Double

    public init(accent: String? = nil, topInset: Double = 0) {
        self.accent = accent
        self.topInset = topInset
    }

    public var isEmpty: Bool { accent == nil && topInset <= 0 }

    func toJSON() -> [String: Any] {
        var m: [String: Any] = [:]
        if let accent { m["accent"] = accent }
        if topInset > 0 { m["topInset"] = Int(topInset.rounded()) }
        return m
    }

    public static func == (a: TwaiPlayerTheme, b: TwaiPlayerTheme) -> Bool {
        a.accent == b.accent && a.topInset.rounded() == b.topInset.rounded()
    }
}

/// One parameter of a `TwaiHostTool`: a string (optionally one of
/// `enumValues`, e.g. your SKUs, so the avatar cannot invent one) or an
/// integer.
public struct TwaiToolParam: Equatable, Sendable {
    public enum Kind: String, Sendable { case string, integer }

    public let name: String
    public let type: Kind
    public let description: String?
    public let required: Bool
    public let enumValues: [String]?
    public let minimum: Int?
    public let maximum: Int?

    public static func string(_ name: String, description: String? = nil, required: Bool = true, enumValues: [String]? = nil) -> TwaiToolParam {
        TwaiToolParam(name: name, type: .string, description: description, required: required, enumValues: enumValues, minimum: nil, maximum: nil)
    }

    public static func integer(_ name: String, description: String? = nil, required: Bool = true, minimum: Int? = nil, maximum: Int? = nil) -> TwaiToolParam {
        TwaiToolParam(name: name, type: .integer, description: description, required: required, enumValues: nil, minimum: minimum, maximum: maximum)
    }

    func toJSON() -> [String: Any] {
        var m: [String: Any] = ["name": name, "type": type.rawValue, "required": required]
        if let description { m["description"] = description }
        if let enumValues { m["enum"] = enumValues }
        if let minimum { m["minimum"] = minimum }
        if let maximum { m["maximum"] = maximum }
        return m
    }
}

/// An action your app offers the avatar (player cap `tools`), e.g. add to
/// cart. `name` is `host_` + snake case. Up to 8 tools, 4 parameters each.
/// When she takes one you get `.toolCall` through `onEvent`.
public struct TwaiHostTool: Equatable, Sendable {
    public var name: String
    public var description: String
    public var parameters: [TwaiToolParam]

    public init(name: String, description: String, parameters: [TwaiToolParam] = []) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    func toJSON() -> [String: Any] {
        ["name": name, "description": description, "parameters": parameters.map { $0.toJSON() }]
    }
}

/// What your mint closure returns: the Developer API's `POST /v1/sessions`
/// answer (`livekit_url`, `participant_token`, `room_name`), fetched by YOUR
/// server with your `sk_`. Never mint in the app.
public struct TwaiPlayerMint: Equatable, Sendable {
    public var livekitUrl: String
    public var token: String
    public var room: String

    public init(livekitUrl: String, token: String, room: String) {
        self.livekitUrl = livekitUrl
        self.token = token
        self.room = room
    }
}

/// Throw from your mint closure to refuse with a status the player can
/// explain (401, 403, 404, 429 get a sentence; 503 a wait). `retryAfterS`
/// (1...3600) rides along as the protocol's `retryAfterS`, e.g. from a 429's
/// `Retry-After` header.
public struct TwaiMintRefused: Error, Equatable, Sendable {
    public var status: Int
    public var message: String
    public var retryAfterS: Int?

    public init(status: Int, message: String = "", retryAfterS: Int? = nil) {
        self.status = status
        self.message = message
        self.retryAfterS = retryAfterS
    }
}

/// Called whenever the player needs a LiveKit room (first connect,
/// reconnect, resume after a quiet timeout).
public typealias TwaiPlayerMintHandler = () async throws -> TwaiPlayerMint

/// A value the avatar passed to one of your tools: only declared parameters,
/// as a string or an integer.
public enum TwaiToolArg: Equatable, Sendable {
    case string(String)
    case integer(Int)
}

/// The avatar took one of your `TwaiHostTool`s (player cap `tools`). Do the
/// work it names (add to cart, show a product, open the cart). She confirms
/// it in the same reply, so act on it.
public struct TwaiToolCall: Equatable, Sendable {
    public let name: String
    public let args: [String: TwaiToolArg]

    public init(name: String, args: [String: TwaiToolArg]) {
        self.name = name
        self.args = args
    }

    public func string(_ key: String) -> String? {
        if case .string(let s)? = args[key] { return s }
        return nil
    }

    public func integer(_ key: String) -> Int? {
        if case .integer(let i)? = args[key] { return i }
        return nil
    }
}

/// What the player reports back.
public enum TwaiPlayerEvent {
    /// The player loaded and asked for its avatar. `capabilities` is what
    /// this player can do beyond the base protocol (`card`, `theme`,
    /// `prompt`, `tools`, `chipInset`); an older player reports none, so an
    /// app can keep its own UI as a fallback.
    case loaded(capabilities: Set<String>)
    /// The player refused or could not act on something (`TWAI_ERROR`).
    /// `ref` names the message it refused, e.g. `TWAI_CARD`: keep your own
    /// product UI up when you see that.
    case error(reason: String, ref: String?, detail: String?)
    /// The visitor pressed the card's action. Do the work, then confirm by
    /// giving the card a new action label.
    case cardAction(cardId: String, actionId: String)
    /// The avatar took one of your tools.
    case toolCall(TwaiToolCall)
    /// A room is live and warm (a session started).
    case roomReady(room: String)
    /// The avatar finished a reply.
    case turnDone
    /// The room ended (idle timeout, network loss). The next message or tap
    /// in the player starts a new one through your mint closure.
    case sessionEnded(cause: String)
    /// Your mint closure threw. A `TwaiMintRefused` keeps its status; any
    /// other error is reported to the player as 502.
    case mintFailed(status: Int, error: Error)
}

// MARK: - Text helpers (UTF-16 lengths, as the player's JS counts them)

enum TwaiText {
    static func trimmed(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func trimmedRight(_ s: String) -> String {
        var t = Substring(s)
        while let last = t.last, last.isWhitespace { t = t.dropLast() }
        return String(t)
    }

    /// At most `max` UTF-16 units, never splitting a character.
    static func prefixUTF16(_ s: String, _ max: Int) -> String {
        if s.utf16.count <= max { return s }
        var out = ""
        var n = 0
        for ch in s {
            let w = ch.utf16.count
            if n + w > max { break }
            out.append(ch)
            n += w
        }
        return out
    }
}
