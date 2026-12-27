import XCTest
@testable import TwaiPlayerKit

private struct Boom: Error {}

// Each test gets a fresh instance, so the recorders start empty. The
// host is main-actor isolated, so every test that drives it is too.
final class TwaiPartnerHostTests: XCTestCase {
    private var sent: [[String: Any]] = []
    private var events: [TwaiPlayerEvent] = []
    private var mintCalls = 0
    private var mintResult: () throws -> TwaiPlayerMint = {
        TwaiPlayerMint(livekitUrl: "wss://lk.example.com", token: "tok", room: "room-1")
    }

    private let look = TwaiPartnerLook(id: "gen-abc", name: "Vi", idleUrl: "https://cdn.example.com/idle.mp4")
    private let other = TwaiPartnerLook(id: "gen-xyz", name: "Bo", idleUrl: "https://cdn.example.com/bo.mp4")
    private let card = TwaiCard(id: "E-1", title: "Lock", price: "$74.99", action: TwaiCardAction(id: "add", label: "Add to cart"))
    private let tools = [
        TwaiHostTool(name: "host_add_to_cart", description: "Add the item to the cart.", parameters: [
            .string("sku", enumValues: ["E-1", "E-2"]),
            .integer("qty", minimum: 1, maximum: 5),
        ]),
    ]

    @MainActor private func makeHost() -> TwaiPartnerHost {
        TwaiPartnerHost(
            send: { [unowned self] in self.sent.append($0) },
            mint: { [unowned self] in
                self.mintCalls += 1
                return try self.mintResult()
            },
            onEvent: { [unowned self] in self.events.append($0) })
    }

    private var types: [String] { sent.compactMap { $0["type"] as? String } }

    @MainActor private func ready(_ host: TwaiPartnerHost, caps: [String] = ["card", "theme", "prompt", "tools", "chipInset"]) async {
        let json = try! JSONSerialization.data(withJSONObject: ["type": "TWAI_PARTNER_READY", "v": 1, "caps": caps])
        await host.onPlayerMessage(String(decoding: json, as: UTF8.self))
    }

    // MARK: - Decode

    @MainActor func testIgnoresJunk() async {
        let host = makeHost()
        await host.onPlayerMessage("not json")
        await host.onPlayerMessage("[1,2]")
        await host.onPlayerMessage(#"{"type":"SOMETHING_ELSE"}"#)
        await host.onPlayerMessage(42)
        await host.onPlayerMessage(nil)
        await host.onPlayerMessage(String(repeating: " ", count: 64 * 1024 + 1))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(host.playerReady)
    }

    @MainActor func testAcceptsStringAndDictionary() async {
        let host = makeHost()
        await host.onPlayerMessage(["type": "TWAI_TURN_DONE", "v": 1])
        await host.onPlayerMessage(#"{"type":"TWAI_ROOM_READY","v":1,"room":"r9"}"#)
        await host.onPlayerMessage(#"{"type":"TWAI_ENDED","v":1}"#)
        XCTAssertEqual(events.count, 3)
        guard case .turnDone = events[0] else { return XCTFail("\(events[0])") }
        guard case .roomReady(let room) = events[1] else { return XCTFail("\(events[1])") }
        XCTAssertEqual(room, "r9")
        guard case .sessionEnded(let cause) = events[2] else { return XCTFail("\(events[2])") }
        XCTAssertEqual(cause, "ended")
    }

    @MainActor func testErrorEvent() async {
        let host = makeHost()
        await host.onPlayerMessage(#"{"type":"TWAI_ERROR","v":1,"reason":"invalid_message","ref":"TWAI_CARD"}"#)
        await host.onPlayerMessage(#"{"type":"TWAI_ERROR","v":1,"reason":""}"#)
        XCTAssertEqual(events.count, 1)
        guard case .error(let reason, let ref, let detail) = events[0] else { return XCTFail() }
        XCTAssertEqual(reason, "invalid_message")
        XCTAssertEqual(ref, "TWAI_CARD")
        XCTAssertNil(detail)
    }

    @MainActor func testCardActionValidated() async {
        let host = makeHost()
        await host.onPlayerMessage(#"{"type":"TWAI_ACTION","v":1,"cardId":"E-1","actionId":"add"}"#)
        await host.onPlayerMessage(#"{"type":"TWAI_ACTION","v":1,"cardId":"","actionId":"add"}"#)
        await host.onPlayerMessage(#"{"type":"TWAI_ACTION","v":1,"cardId":"E-1"}"#)
        XCTAssertEqual(events.count, 1)
        guard case .cardAction(let c, let a) = events[0] else { return XCTFail() }
        XCTAssertEqual(c, "E-1")
        XCTAssertEqual(a, "add")
    }

    // MARK: - READY handshake

    @MainActor func testNothingSentBeforeReady() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, card: card, tools: tools)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertFalse(host.sendText("hi"))
        XCTAssertFalse(host.prompt("hi"))
    }

    @MainActor func testReadySendsAvatarCardAndTools() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "ctx"), autostart: true, card: card, tools: tools)
        await ready(host)

        XCTAssertTrue(host.playerReady)
        XCTAssertEqual(host.capabilities, ["card", "theme", "prompt", "tools", "chipInset"])
        guard case .loaded(let caps)? = events.first else { return XCTFail() }
        XCTAssertTrue(caps.contains("card"))

        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR", "TWAI_CARD", "TWAI_TOOLS"])
        let avatar = sent[0]
        XCTAssertEqual(avatar["v"] as? Int, 1)
        XCTAssertEqual(avatar["sessionKey"] as? String, "k1")
        XCTAssertEqual(avatar["context"] as? String, "ctx")
        XCTAssertTrue(avatar["opener"] is NSNull)
        XCTAssertEqual(avatar["autostart"] as? Bool, true)
        XCTAssertNil(avatar["theme"], "no theme is omitted, not sent empty")
        let a = avatar["avatar"] as? [String: Any]
        XCTAssertEqual(a?["id"] as? String, "gen-abc")
        XCTAssertEqual(a?["idleUrl"] as? String, "https://cdn.example.com/idle.mp4")
        XCTAssertNil(a?["posterUrl"])

        let c = sent[1]["card"] as? [String: Any]
        XCTAssertEqual(c?["id"] as? String, "E-1")
        XCTAssertEqual((c?["action"] as? [String: Any])?["label"] as? String, "Add to cart")

        let t = sent[2]["tools"] as? [[String: Any]]
        XCTAssertEqual(t?.first?["name"] as? String, "host_add_to_cart")
        let params = t?.first?["parameters"] as? [[String: Any]]
        XCTAssertEqual(params?.count, 2)
        XCTAssertEqual(params?[0]["enum"] as? [String], ["E-1", "E-2"])
        XCTAssertEqual(params?[0]["required"] as? Bool, true)
        XCTAssertEqual(params?[1]["type"] as? String, "integer")
        XCTAssertEqual(params?[1]["maximum"] as? Int, 5)
    }

    @MainActor func testOlderPlayerGetsNoCardOrTools() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: false, card: card, tools: tools)
        await ready(host, caps: [])
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR"])
        XCTAssertEqual(sent[0]["autostart"] as? Bool, false)
        XCTAssertFalse(host.prompt("introduce it"))
    }

    @MainActor func testReloadedPlayerGetsEverythingAgain() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, card: card, tools: tools)
        await ready(host)
        sent = []
        await ready(host)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR", "TWAI_CARD", "TWAI_TOOLS"])
    }

    // MARK: - Reset (close / reload)

    @MainActor func testResetForgetsThePlayer() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "a"), autostart: true, card: card, tools: tools)
        await ready(host)
        XCTAssertTrue(host.playerReady)
        host.reset()
        sent = []
        XCTAssertFalse(host.playerReady)
        XCTAssertTrue(host.capabilities.isEmpty)
        XCTAssertFalse(host.sendText("hello"))
        XCTAssertFalse(host.prompt("introduce it"))
        // Nothing reaches a closed page, even a new room or a new card.
        host.configure(look: other, session: TwaiPlayerSession(sessionKey: "k2", context: "b"), autostart: true, card: nil, tools: tools)
        XCTAssertTrue(sent.isEmpty)
    }

    @MainActor func testReadyAfterResetGetsTheLatestConfiguration() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, card: card, tools: tools)
        await ready(host)
        host.reset()
        host.configure(look: other, session: TwaiPlayerSession(sessionKey: "k2", context: "b"), autostart: true, card: card, tools: tools)
        sent = []
        await ready(host)
        XCTAssertTrue(host.playerReady)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR", "TWAI_CARD", "TWAI_TOOLS"])
        XCTAssertEqual(sent[0]["sessionKey"] as? String, "k2")
        XCTAssertEqual((sent[0]["avatar"] as? [String: Any])?["id"] as? String, other.id)
        XCTAssertTrue(host.sendText("hello"))
    }

    @MainActor func testOlderPlayerAfterResetHasNoCapabilities() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, card: card)
        await ready(host)
        host.reset()
        sent = []
        await ready(host, caps: [])
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR"])
        XCTAssertFalse(host.prompt("introduce it"))
    }

    @MainActor func testNoToolsIsNull() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, tools: [])
        await ready(host)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR", "TWAI_CARD", "TWAI_TOOLS"])
        XCTAssertTrue(sent[1]["card"] is NSNull)
        XCTAssertTrue(sent[2]["tools"] is NSNull)
    }

    // MARK: - configure after READY

    @MainActor func testSameRoomUpdates() async {
        let host = makeHost()
        let theme = TwaiPlayerTheme(accent: "#d4af37", topInset: 44)
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "a"), autostart: true, theme: theme, card: card, tools: tools)
        await ready(host)
        XCTAssertEqual((sent[0]["theme"] as? [String: Any])?["topInset"] as? Int, 44)
        sent = []

        // Identical configure: nothing to send.
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "a"), autostart: true, theme: theme, card: card, tools: tools)
        XCTAssertTrue(sent.isEmpty)

        // New context only: TWAI_CONTEXT, room kept.
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "b"), autostart: true, theme: theme, card: card, tools: tools)
        XCTAssertEqual(types, ["TWAI_CONTEXT"])
        XCTAssertEqual(sent[0]["context"] as? String, "b")
        sent = []

        // New opener on the same room: the avatar again (a refresh).
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "b", opener: "Hi"), autostart: true, theme: theme, card: card, tools: tools)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR"])
        sent = []

        // New theme: TWAI_THEME (cap chipInset).
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "b", opener: "Hi"), autostart: true, theme: TwaiPlayerTheme(accent: "#d4af37"), card: card, tools: tools)
        XCTAssertEqual(types, ["TWAI_THEME"])
        XCTAssertEqual((sent[0]["theme"] as? [String: Any])?["accent"] as? String, "#d4af37")
        XCTAssertNil((sent[0]["theme"] as? [String: Any])?["topInset"])
        sent = []

        // New card label: TWAI_CARD only.
        var added = card
        added.action = TwaiCardAction(id: "add", label: "Add another")
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "b", opener: "Hi"), autostart: true, theme: TwaiPlayerTheme(accent: "#d4af37"), card: added, tools: tools)
        XCTAssertEqual(types, ["TWAI_CARD"])
    }

    @MainActor func testNewSessionKeyOrLookIsNewRoom() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1", context: "a"), autostart: true)
        await ready(host)
        sent = []
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k2", context: "a"), autostart: true)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR"])
        XCTAssertEqual(sent[0]["sessionKey"] as? String, "k2")
        sent = []
        host.configure(look: other, session: TwaiPlayerSession(sessionKey: "k2", context: "a"), autostart: true)
        XCTAssertEqual(types, ["TWAI_PARTNER_AVATAR"])
    }

    @MainActor func testSendTextAndPrompt() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true)
        await ready(host)
        sent = []
        XCTAssertFalse(host.sendText("   "))
        XCTAssertTrue(host.sendText("  hello  "))
        XCTAssertTrue(host.prompt(String(repeating: "x", count: 600)))
        XCTAssertEqual(types, ["TWAI_SEND", "TWAI_PROMPT"])
        XCTAssertEqual(sent[0]["text"] as? String, "hello")
        XCTAssertEqual((sent[1]["text"] as? String)?.count, 500)
    }

    // MARK: - Mint

    @MainActor private func mintRequest(_ host: TwaiPartnerHost, id: String = "req-1") async {
        await host.onPlayerMessage(#"{"type":"TWAI_MINT_REQUEST","v":1,"requestId":"\#(id)"}"#)
    }

    @MainActor func testMintAnswered() async {
        let host = makeHost()
        await mintRequest(host)
        XCTAssertEqual(mintCalls, 1)
        XCTAssertEqual(types, ["TWAI_MINT_RESULT"])
        let m = sent[0]
        XCTAssertEqual(m["requestId"] as? String, "req-1")
        XCTAssertEqual(m["livekitUrl"] as? String, "wss://lk.example.com")
        XCTAssertEqual(m["token"] as? String, "tok")
        XCTAssertEqual(m["room"] as? String, "room-1")
        XCTAssertNil(m["status"])
    }

    @MainActor func testMintRequestNeedsRequestId() async {
        let host = makeHost()
        await host.onPlayerMessage(#"{"type":"TWAI_MINT_REQUEST","v":1}"#)
        await mintRequest(host, id: "")
        XCTAssertEqual(mintCalls, 0)
        XCTAssertTrue(sent.isEmpty)
    }

    @MainActor func testMintRefusedWithRetryAfter() async {
        mintResult = { throw TwaiMintRefused(status: 429, message: "slow down", retryAfterS: 30) }
        let host = makeHost()
        await mintRequest(host)
        let m = sent[0]
        XCTAssertEqual(m["type"] as? String, "TWAI_MINT_RESULT")
        XCTAssertEqual(m["status"] as? Int, 429)
        XCTAssertEqual(m["error"] as? String, "slow down")
        XCTAssertEqual(m["retryAfterS"] as? Int, 30)
        XCTAssertNil(m["token"])
        guard case .mintFailed(let status, let error)? = events.first else { return XCTFail() }
        XCTAssertEqual(status, 429)
        XCTAssertEqual(error as? TwaiMintRefused, TwaiMintRefused(status: 429, message: "slow down", retryAfterS: 30))
    }

    @MainActor func testMintRefusedRetryAfterOutOfRangeIsOmitted() async {
        mintResult = { throw TwaiMintRefused(status: 503, retryAfterS: 7200) }
        let host = makeHost()
        await mintRequest(host)
        XCTAssertEqual(sent[0]["status"] as? Int, 503)
        XCTAssertNil(sent[0]["retryAfterS"])
    }

    @MainActor func testMintThrowingAnythingElseIs502() async {
        mintResult = { throw Boom() }
        let host = makeHost()
        await mintRequest(host)
        XCTAssertEqual(sent[0]["status"] as? Int, 502)
        XCTAssertEqual(sent[0]["error"] as? String, "mint failed")
        guard case .mintFailed(let status, let error)? = events.first else { return XCTFail() }
        XCTAssertEqual(status, 502)
        XCTAssertTrue(error is Boom)
    }

    // MARK: - Tool calls

    @MainActor func testToolCallOnlyForDeclaredTools() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true, tools: tools)
        await host.onPlayerMessage(#"{"type":"TWAI_TOOL_CALL","v":1,"name":"host_delete_everything","args":{}}"#)
        await host.onPlayerMessage(#"{"type":"TWAI_TOOL_CALL","v":1,"args":{}}"#)
        XCTAssertTrue(events.isEmpty)

        await host.onPlayerMessage(#"""
        {"type":"TWAI_TOOL_CALL","v":1,"name":"host_add_to_cart",
         "args":{"sku":"E-1","qty":2,"flag":true,"half":2.5,"nested":{"a":1},"list":[1]}}
        """#)
        XCTAssertEqual(events.count, 1)
        guard case .toolCall(let call) = events[0] else { return XCTFail() }
        XCTAssertEqual(call.name, "host_add_to_cart")
        XCTAssertEqual(call.args, ["sku": .string("E-1"), "qty": .integer(2)])
        XCTAssertEqual(call.string("sku"), "E-1")
        XCTAssertEqual(call.integer("qty"), 2)
        XCTAssertNil(call.integer("sku"))
    }

    @MainActor func testToolCallWithoutToolsIsDropped() async {
        let host = makeHost()
        host.configure(look: look, session: TwaiPlayerSession(sessionKey: "k1"), autostart: true)
        await host.onPlayerMessage(#"{"type":"TWAI_TOOL_CALL","v":1,"name":"host_add_to_cart","args":{}}"#)
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: - Card JSON

    func testCardIsCutToThePlayersLimits() {
        let long = TwaiCard(
            id: String(repeating: "i", count: 85),
            title: String(repeating: "t", count: 130),
            eyebrow: "   ",
            imageUrl: "http://insecure.example.com/x.jpg",
            details: ["a", " ", "b", "c", "d", "e", "f"],
            action: TwaiCardAction(id: "add", label: String(repeating: "l", count: 30)))
        let j = long.toJSON()
        XCTAssertEqual((j["id"] as? String)?.utf16.count, 80)
        let title = j["title"] as? String
        XCTAssertEqual(title?.utf16.count, 120)
        XCTAssertEqual(title?.hasSuffix("…"), true)
        XCTAssertNil(j["eyebrow"])
        XCTAssertNil(j["imageUrl"])
        XCTAssertEqual(j["details"] as? [String], ["a", "b", "c", "d", "e"])
        XCTAssertEqual(((j["action"] as? [String: Any])?["label"] as? String)?.utf16.count, 24)
    }

    // MARK: - Delivery script and navigation

    func testDeliveryScriptIsAStringLiteral() throws {
        let msg: [String: Any] = ["type": "TWAI_SEND", "v": 1, "text": "\"); alert(1); (\" </script>"]
        let script = try XCTUnwrap(TwaiPartnerHost.deliveryScript(for: msg))
        let prefix = "window.__twaiPartnerDeliver && window.__twaiPartnerDeliver("
        XCTAssertTrue(script.hasPrefix(prefix))
        XCTAssertTrue(script.hasSuffix(")"))
        let literal = String(script.dropFirst(prefix.count).dropLast())
        // The argument is one JSON string, and that string is the message.
        let inner = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(literal.utf8), options: [.fragmentsAllowed]) as? String)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["text"] as? String, "\"); alert(1); (\" </script>")
    }

    func testNavigationPinnedToThePlayer() {
        let origin = "https://player.2wai.ai"
        XCTAssertEqual(TwaiPlayerNavigation.origin(of: TwaiPartnerHost.defaultPlayerURL), origin)
        func ok(_ s: String) -> Bool { TwaiPlayerNavigation.allowed(URL(string: s), playerOrigin: origin) }
        XCTAssertTrue(ok("https://player.2wai.ai/?embed=partner"))
        XCTAssertTrue(ok("https://PLAYER.2wai.ai/x"))
        XCTAssertTrue(ok("about:blank"))
        XCTAssertTrue(ok("about:srcdoc"))
        XCTAssertTrue(ok("blob:https://player.2wai.ai/1234-abcd"))
        XCTAssertFalse(ok("https://evil.example.com/"))
        XCTAssertFalse(ok("https://player.2wai.ai.evil.com/"))
        XCTAssertFalse(ok("http://player.2wai.ai/"))
        XCTAssertFalse(ok("https://player.2wai.ai:8443/"))
        XCTAssertFalse(ok("blob:https://evil.example.com/1234"))
        XCTAssertFalse(ok("javascript:alert(1)"))
        XCTAssertFalse(ok("data:text/html,hi"))
        XCTAssertFalse(TwaiPlayerNavigation.allowed(nil, playerOrigin: origin))
    }
}
