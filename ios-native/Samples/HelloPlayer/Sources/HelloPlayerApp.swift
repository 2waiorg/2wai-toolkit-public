// HelloPlayer: an on-device check for TwaiPlayerKit, the hosted 2wai player.
//
// No server and no keys. It mints a shopping host (Renata) through the MMM
// demo server (shop.2wai.ai/api/session, which holds its own key and daily
// cap), the same path the Android test used on 2026-12-25. It offers her the
// shopping app's 8 host tools and logs every TwaiPlayerEvent on screen and to
// the Xcode console (lines tagged [helloplayer]).
//
// PASS: she plays with sound; "Add air fryer" logs TOOL host_add_to_cart and
// the cart count goes up; Call mode (in the player) hears you; after
// backgrounding the app she still answers. "End session" takes the player
// down with the session: she stops, and "Add air fryer" then logs "not ready
// yet" because isReady is false. "Reopen" brings her back — LOADED and READY
// again, and she greets.

import SwiftUI
import TwaiPlayerKit

private let shopAPI = URL(string: "https://shop.2wai.ai")!
private let shopHost = "renata"
private let skus = ["E-319761", "E-223430", "E-441028", "E-660712", "E-208844", "E-513290",
                    "E-771145", "E-902337", "E-155208", "E-608974", "E-334517", "E-127853"]

// twai_home_shopping's tools (app/lib/product_chat_screen.dart).
private let tools: [TwaiHostTool] = [
    TwaiHostTool(name: "host_show_product",
                 description: "Use when the shopper asks about, wants to see, or picks one product from today's show (\"show me the air fryer\", \"tell me about the laptop\", \"anything for the kitchen?\"). Puts it on their screen with its facts.",
                 parameters: [.string("sku", description: "The product's SKU", enumValues: skus)]),
    TwaiHostTool(name: "host_add_to_cart",
                 description: "Use when the shopper wants to buy something or says \"add it\", \"I'll take it\", \"put two in my cart\". Adds it to their cart.",
                 parameters: [.string("sku", description: "The product's SKU", required: false, enumValues: skus),
                              .integer("qty", required: false, minimum: 1, maximum: 9)]),
    TwaiHostTool(name: "host_open_cart",
                 description: "Use when the shopper wants to see their cart or what they've picked (\"what's in my cart\", \"show me my cart\")."),
    TwaiHostTool(name: "host_back_to_host",
                 description: "Use when the shopper wants to close the cart, menu or checkout and get back to talking with you."),
]

@main
struct HelloPlayerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

@MainActor
final class Demo: ObservableObject {
    @Published var look: TwaiPartnerLook?
    @Published var log: [String] = []
    @Published var cartCount = 0
    /// Bumped by "Reopen": the player treats a new sessionKey as a new
    /// conversation, which is what makes it greet again.
    @Published var generation = 1
    private var sessionId: String?
    private let started = Date()

    func add(_ line: String) {
        let t = String(format: "%7.2fs", Date().timeIntervalSince(started))
        log.append("\(t)  \(line)")
        print("[helloplayer] \(t)  \(line)")
    }

    func loadLook() async {
        var c = URLComponents(url: shopAPI.appendingPathComponent("api/avatar"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "host", value: shopHost)]
        do {
            let (data, _) = try await URLSession.shared.data(from: c.url!)
            let j = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard let id = j["id"] as? String, let name = j["name"] as? String, let idle = j["idleUrl"] as? String else {
                add("LOOK  unexpected response")
                return
            }
            look = TwaiPartnerLook(id: id, name: name, idleUrl: idle, posterUrl: j["posterUrl"] as? String)
            add("LOOK  \(name) \(id)")
        } catch {
            add("LOOK  failed: \(error.localizedDescription)")
        }
    }

    func mint() async throws -> TwaiPlayerMint {
        add("MINT  POST /api/session host=\(shopHost)")
        var req = URLRequest(url: shopAPI.appendingPathComponent("api/session"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "sku": "E-441028",
            "sessionKey": "helloplayer-\(Int(Date().timeIntervalSince1970))",
            "host": shopHost,
        ])
        let (data, _) = try await URLSession.shared.data(for: req)
        let j = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard j["ok"] as? Bool == true,
              let url = j["livekitUrl"] as? String,
              let token = j["token"] as? String,
              let room = j["room"] as? String else {
            let status = j["status"] as? Int ?? 502
            add("MINT  refused status=\(status)")
            throw TwaiMintRefused(status: status, message: j["error"] as? String ?? "")
        }
        sessionId = j["sessionId"] as? String
        add("MINT  ok room=\(room) session=\(sessionId ?? "-")")
        return TwaiPlayerMint(livekitUrl: url, token: token, room: room)
    }

    func endSession(_ controller: TwaiPlayerController? = nil) async {
        guard let sid = sessionId else { add("END   no session"); return }
        sessionId = nil
        // Tear the player down too. Deleting the session server-side does not
        // stop the page, so without this the avatar keeps playing a room that
        // no longer exists and the button looks like it did nothing.
        controller?.close()
        // close() is what makes controller.isReady false; the DELETE alone
        // would leave the page playing a room that no longer exists.
        if let controller { add("CLOSE player down; ready=\(controller.isReady)") }
        var req = URLRequest(url: shopAPI.appendingPathComponent("api/session/\(sid)"))
        req.httpMethod = "DELETE"
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            add((200..<300).contains(code) ? "END   \(sid)" : "END   \(sid) server status=\(code)")
        } catch {
            // Don't report success for a DELETE that never landed.
            add("END   \(sid) delete failed: \(error.localizedDescription)")
        }
    }

    func handle(_ event: TwaiPlayerEvent) {
        switch event {
        case .loaded(let caps):
            add("LOADED caps=\(caps.sorted().joined(separator: ","))")
        case .roomReady(let room):
            add("READY \(room)")
        case .turnDone:
            add("TURN  done")
        case .toolCall(let call):
            add("TOOL  \(call.name) sku=\(call.string("sku") ?? "-") qty=\(call.integer("qty").map(String.init) ?? "-")")
            if call.name == "host_add_to_cart" { cartCount += call.integer("qty") ?? 1 }
        case .cardAction(let cardId, let actionId):
            add("CARD  \(cardId) \(actionId)")
        case .error(let reason, let ref, let detail):
            add("ERROR \(reason) ref=\(ref ?? "-") \(detail ?? "")")
        case .sessionEnded(let cause):
            add("ENDED \(cause)")
        case .mintFailed(let status, let error):
            add("MINT  failed \(status) \(error.localizedDescription)")
        }
    }
}

struct ContentView: View {
    @StateObject private var demo = Demo()
    @StateObject private var controller = TwaiPlayerController()
    private var session: TwaiPlayerSession {
        TwaiPlayerSession(
            sessionKey: "helloplayer-\(demo.generation)",
            context: "On screen now: 8-Quart Digital Air Fryer with Dual-Basket, SKU E-441028.",
            opener: "Greet me in one short sentence."
        )
    }

    var body: some View {
        let demo = self.demo
        VStack(spacing: 8) {
            Group {
                if let look = demo.look {
                    TwaiPlayerView(
                        look: look,
                        session: session,
                        mint: { try await demo.mint() },
                        onEvent: { event in Task { @MainActor in demo.handle(event) } },
                        tools: tools,
                        controller: controller
                    )
                } else {
                    ProgressView("Loading host…")
                }
            }
            .frame(maxHeight: .infinity)

            HStack {
                Button("Add air fryer") {
                    let sent = controller.sendText("Add the air fryer to my cart, please.")
                    demo.add(sent ? "SEND  add the air fryer" : "SEND  not ready yet")
                }
                Button("End session") { Task { await demo.endSession(controller) } }
                // close() leaves the player down for good. This brings it
                // back: the log shows LOADED and READY again, because the
                // host resends the avatar, card and tools on the new READY.
                // The session key is bumped first — on the SAME key the
                // player picks the conversation up where it left off and
                // does NOT greet again, which is what the device check found
                // on 2026-12-26.
                Button("Reopen") {
                    demo.generation += 1
                    controller.reload()
                    demo.add("RELOAD key=helloplayer-\(demo.generation); ready=\(controller.isReady)")
                }
            }
            .buttonStyle(.borderedProminent)

            Text("Cart: \(demo.cartCount)").font(.headline)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(demo.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 11, design: .monospaced))
                    }
                }
            }
            .frame(height: 200)
        }
        .padding(8)
        .task { await demo.loadLook() }
    }
}
