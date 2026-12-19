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
        let server = MockTransport { request, _ in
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

        await SendToChannelIntent.send("Ship iPhone 0.1.79 to TestFlight", to: "studio",
                                       on: try #require(URL(string: server.address())), outbox: outbox,
                                       session: MockTransport.session())
        #expect(posts.withLock { $0 } == ["Ship iPhone 0.1.79 to TestFlight"])
        #expect(outbox.messages(in: "studio", on: try #require(URL(string: server.address()))).isEmpty,
                "Sent, so nothing waits for the app")
    }
}
