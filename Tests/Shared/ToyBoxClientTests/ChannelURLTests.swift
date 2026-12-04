import ToyBoxClient
import CoreGraphics
import Foundation
import Testing

struct ChannelURLTests {
    @Test(arguments: [
        ("mac-mini.tail1234.ts.net", "https://mac-mini.tail1234.ts.net"),
        (" my-server:3100/toy-box ", "https://my-server:3100/toy-box"),
        ("http://localhost:3100", "http://localhost:3100"),
    ])
    func anAddressWithoutASchemeIsHTTPS(typed: String, url: String) throws {
        #expect(try ChannelAPI(serverURL: typed).baseURL.absoluteString == url)
    }

    @Test(arguments: [
        ("ftp://studio.example", "Use HTTP or HTTPS for your Toy Box server."),
        ("https://", "Include your server's hostname or IP address."),
        ("https://me:secret@studio.example", "Remove usernames and passwords from the server URL."),
        ("studio.example/?channel=1", "Use the server's base URL without a query or fragment."),
        ("studio example", "Enter an HTTP or HTTPS server URL."),
    ])
    func aBadAddressSaysWhatToFix(typed: String, message: String) {
        #expect(throws: ChannelAPIError.invalidServerURL(message)) { try ChannelAPI(serverURL: typed) }
    }

    @Test func browserLinksKeepTheDeploymentPrefixAndJSONChannelSelection() throws {
        let api = try ChannelAPI(serverURL: "https://example.test/deploy%20root/")
        let channelID = "channel/&?%"
        let url = try #require(api.channelURL(channelID: channelID))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.percentEncodedPath == "/deploy%20root/")
        let value = try #require(components.queryItems?.first { $0.name == "channels" }?.value)
        #expect(try JSONDecoder().decode([String].self, from: Data(value.utf8)) == [channelID])
        #expect(components.queryItems?.count == 1)
    }

    @Test func socketsKeepTheDeploymentPrefix() throws {
        // A socket's request reports wss as https and ws as http, and its task traps on any other scheme.
        for (server, expected) in [("https://example.test/deploy%20root/", "https://example.test/deploy%20root/socket"),
                                   ("HTTP://[::1]:3100", "http://[::1]:3100/socket")] {
            let socket = try ChannelAPI(serverURL: server).screenSocket(id: "window:1",
                                                                         size: CGSize(width: 1279.6, height: 800.2))
            defer { socket.cancel() }
            let url = try #require(socket.originalRequest?.url)
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(url.absoluteString.hasPrefix(expected + "?"))
            #expect(components.queryItems == [.init(name: "service", value: "screens"), .init(name: "screen", value: "window:1"),
                                              .init(name: "width", value: "1280"), .init(name: "height", value: "800")])
            // Thrush adds the shell's ID and grid, and turns http and https, in any case, into ws and wss.
            #expect(try ChannelAPI(serverURL: server).terminalSocketURL.absoluteString.lowercased()
                == expected + "?service=terminal")
        }
    }
}
