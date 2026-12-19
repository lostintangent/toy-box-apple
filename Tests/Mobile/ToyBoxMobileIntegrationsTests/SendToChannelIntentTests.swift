import Foundation
import Synchronization
import Testing
import ToyBoxClient
import ToyBoxKit
@testable import ToyBoxMobileIntegrations
import ToyBoxTesting

@MainActor
struct SendToChannelIntentTests {
    @Test func aWidgetButtonPostsItsMessageWithoutTheApp() async throws {
        let posts = Mutex<[String]>([])
        let reachable = Mutex(true)
        let server = MockTransport { request, _ in
            guard reachable.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/channels/studio/messages" else {
                return MockResponse(status: 404)
            }
            let body = try JSONDecoder().decode([String: String].self, from: requestBody(request))
            posts.withLock { $0.append(body["content"] ?? "") }
            return try .json(ChannelMessage(id: body["id"] ?? "", sequence: 16, timestamp: "2026-12-18T22:00:00Z",
                                            sender: .user, content: .text(body["content"] ?? "")), status: 201)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "widget-send-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let outbox = ChannelOutbox(folder: folder, sendsOnce: true)

        let address = try #require(URL(string: server.address()))
        let now = Date(timeIntervalSince1970: 1_000)

        let sent = await SendToChannelIntent.send("Ship iPhone 0.1.79 to TestFlight", to: "studio", on: address,
                                                  outbox: outbox, session: MockTransport.session(), now: { now })
        #expect(posts.withLock { $0 } == ["Ship iPhone 0.1.79 to TestFlight"])
        #expect(outbox.messages(in: "studio", on: address).isEmpty, "Sent, so nothing waits for the app")
        #expect(sent?.sentAt == now, "So the button says it sent")

        reachable.withLock { $0 = false }
        let waiting = try #require(await SendToChannelIntent.send("What's next?", to: "studio", on: address, outbox: outbox,
                                                                  session: MockTransport.session(), now: { now }))
        #expect(waiting.sentAt == nil && ChannelOutbox.holds(waiting.message, in: folder),
                "A server that can't take it leaves the message waiting for the app, and the button Not sent")
    }
}
