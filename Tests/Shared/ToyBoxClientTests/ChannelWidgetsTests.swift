import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxKit
import ToyBoxTesting
import UniformTypeIdentifiers

@MainActor
struct ChannelWidgetsTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "widgets-\(UUID().uuidString)")

    @Test func theListKeepsEveryWidgetAnOpenChannelSharedAndForgetsChannelsTheServerNoLongerLists() async throws {
        let avatar = ChannelAvatar.image("/api/serve/a/avatar.png")
        let channels = Mutex([channel("a", avatar: avatar), channel("b")])
        let transport = MockTransport(catalogOnly: true) { _, _ in
            try .json(ChannelCatalog(lead: testLeadProfile, channels: channels.withLock { $0 }))
        }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        _ = try catalog.channel(id: "a").apply(.snapshot(state(try #require(catalog.channels.first { $0.id == "a" }), artifacts: [
            artifact("Holiday.widget", shared: "2026-12-18T21:00:00Z"),
            artifact("Itinerary.md", shared: "2026-12-18T22:00:00Z"),
            artifact("Packing.widget", shared: "2026-12-18T23:00:00Z"),
        ])))
        var reloads = 0
        let widgets = ChannelWidgets(folder: folder) { reloads += 1 }

        widgets.update(catalogs: [catalog])
        #expect(widgets.files.map(\.title) == ["Packing", "Holiday"], "Only its widgets, the newest first")
        #expect(widgets.files.first?.channelName == "a" && widgets.files.first?.avatar == avatar)
        #expect(widgets.files.first?.url.absoluteString == transport.address() + "/api/serve/a/Packing.widget")
        #expect(ChannelWidgets.saved(in: folder) == widgets.files && reloads == 1)
        #expect(widgets.file(for: try #require(catalog.channel(id: "a").target))?.title == "Packing",
                "A channel's widget is its newest")
        #expect(widgets.file(for: try #require(catalog.channel(id: "b").target)) == nil)
        widgets.update(catalogs: [catalog])
        #expect(reloads == 1, "Nothing changed, so the widget doesn't reload")

        let reopened = ChannelWidgets(folder: folder) {}
        channels.withLock { $0[0].name = "Holiday Season" }
        let fresh = ChannelCatalogStore(api: try transport.api())
        await fresh.refresh()
        reopened.update(catalogs: [fresh])
        #expect(reopened.files.map(\.title) == ["Packing", "Holiday"] && reopened.files.first?.channelName == "Holiday Season",
                "A closed channel keeps its widgets, named as its server lists it now")

        channels.withLock { $0.removeFirst() }
        await fresh.refresh()
        reopened.update(catalogs: [fresh])
        #expect(reopened.files.isEmpty, "A deleted channel's widgets go")
        widgets.update(catalogs: [])
        #expect(widgets.files.isEmpty, "And so do a removed server's")
    }

    @Test func loadingShrinksItsImagesAndShowsTheLastCopyOutOfDateWhileTheServerIsAway() async throws {
        let reachable = Mutex(true)
        let widget = Data(#"{ "small": [{ "image": "Specimen.png", "label": "Specimen" }], "medium": [{ "text": "Hi" }] }"#.utf8)
        let transport = MockTransport { request, _ in
            guard reachable.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }
            switch request.url?.path {
            case "/api/serve/abc/Shearwater.widget": return MockResponse(contentType: "application/octet-stream", body: widget)
            case "/api/serve/abc/Specimen.png", "/api/serve/abc/avatar.png": return MockResponse(contentType: "image/png", body: png(400, 200))
            default: return MockResponse(status: 404)
            }
        }
        let server = try #require(URL(string: transport.address()))
        let file = ChannelWidgetFile(server: server, channelID: "shearwater", channelName: "Shearwater",
                                     avatar: .image("/api/serve/abc/avatar.png"), artifactID: "Shearwater.widget",
                                     title: "Shearwater", url: server.appending(path: "api/serve/abc/Shearwater.widget"))
        let fetchedAt = Date(timeIntervalSince1970: 1_000)

        let loaded = try #require(await file.load(maxPixelSize: 64, cache: folder, session: MockTransport.session(), now: fetchedAt))
        #expect(try loaded.widget.get().small == [.image(.init(path: "Specimen.png", label: "Specimen"))] && !loaded.isStale)
        #expect(loaded.images["Specimen.png"].map { ($0.width, $0.height) } ?? (0, 0) == (64, 32),
                "Its image comes shrunk to the widget, within its memory")
        #expect(loaded.avatar.map { max($0.width, $0.height) } ?? 0 <= 96)

        reachable.withLock { $0 = false }
        let away = try #require(await file.load(maxPixelSize: 64, cache: folder, session: MockTransport.session()))
        #expect(away.isStale && away.fetchedAt == fetchedAt && (try? away.widget.get()) == (try? loaded.widget.get()))
        #expect(away.images["Specimen.png"]?.width == 64 && away.avatar != nil)

        var unseen = file
        unseen.artifactID = "Other.widget"
        #expect(await unseen.load(maxPixelSize: 64, cache: folder, session: MockTransport.session()) == nil,
                "With no copy yet, there's nothing to show")
    }

    @Test func theListLoadsEachChannelsNewestWidgetOnceSoRowsAndCardsOnlyRead() async throws {
        let fetches = Mutex<[String]>([])
        let list = ChannelCatalog(lead: testLeadProfile, channels: [channel("a")])
        let transport = MockTransport(catalogOnly: true) { request, _ in
            guard let path = request.url?.path, path.hasPrefix("/api/serve/") else { return try .json(list) }
            fetches.withLock { $0.append((path as NSString).lastPathComponent) }
            return MockResponse(body: Data(#"{ "small": [{ "text": "Hi" }], "medium": [{ "value": "0.1.80" }] }"#.utf8))
        }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        _ = try catalog.channel(id: "a").apply(.snapshot(state(try #require(catalog.channels.first), artifacts: [
            artifact("Holiday.widget", shared: "2026-12-18T21:00:00Z"),
            artifact("Packing.widget", shared: "2026-12-18T23:00:00Z"),
        ])))
        let widgets = ChannelWidgets(folder: folder, session: MockTransport.session())

        widgets.update(catalogs: [catalog])
        let target = try #require(catalog.channel(id: "a").target)
        let packing = try #require(widgets.file(for: target))
        try await eventually { widgets.loaded(packing) != nil }
        widgets.update(catalogs: [catalog])
        await widgets.load(packing)
        #expect(fetches.withLock { $0 } == ["Packing.widget", "Packing.widget"],
                "The list fetched the channel's widget once by itself, and a card's open fetched it again")
    }

    @Test func theAppKeepsEachWidgetsLastLoadAndItsCopyWhileTheServerIsAway() async throws {
        let reachable = Mutex(true)
        let transport = MockTransport { _, _ in
            guard reachable.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }
            return MockResponse(body: Data(#"{ "small": [{ "text": "Hi" }], "medium": [{ "value": "0.1.80" }] }"#.utf8))
        }
        let server = try #require(URL(string: transport.address()))
        let file = ChannelWidgetFile(server: server, channelID: "a", channelName: "a", artifactID: "Shipping.widget",
                                     title: "Shipping", url: server.appending(path: "api/serve/a/Shipping.widget"))
        let widgets = ChannelWidgets(folder: folder, session: MockTransport.session())
        #expect(widgets.loaded(file) == nil)

        await widgets.load(file)
        let loaded = try #require(widgets.loaded(file))
        #expect(try loaded.widget.get().medium == [.value("0.1.80", label: nil)] && !loaded.isStale)

        reachable.withLock { $0 = false }
        let away = ChannelWidgets(folder: folder, session: MockTransport.session())
        await away.load(file)
        #expect(away.loaded(file)?.isStale == true, "A fresh launch with the server away draws the copy, out of date")
    }

    @Test func aFileWithAProblemLoadsItsProblem() async throws {
        let transport = MockTransport { _, _ in MockResponse(body: Data(#"{ "tint": "green" }"#.utf8)) }
        let server = try #require(URL(string: transport.address()))
        let file = ChannelWidgetFile(server: server, channelID: "a", channelName: "a", artifactID: "Holiday.widget",
                                     title: "Holiday", url: server.appending(path: "api/serve/a/Holiday.widget"))
        let loaded = try #require(await file.load(maxPixelSize: 64, cache: folder, session: MockTransport.session()))
        let problem = #expect(throws: ChannelWidget.Problem.self) { try loaded.widget.get() }
        #expect(problem?.description == #"Add a "small"."# && !loaded.isStale, "It loaded, so the artifact page can say what to fix")
    }

    private func channel(_ id: String, avatar: ChannelAvatar? = nil) -> Channel {
        var channel = Channel(id: id, name: id, model: .init(provider: "test", name: "test"), updatedAt: "2026-12-18T20:00:00Z")
        channel.avatar = avatar
        return channel
    }

    private func artifact(_ name: String, shared: String) -> ChannelArtifact {
        ChannelArtifact(file: .init(kind: "session", sessionId: "a", path: name), title: (name as NSString).deletingPathExtension,
                        sharedAt: shared, url: "/api/serve/a/\(name)")
    }

    private func state(_ channel: Channel, artifacts: [ChannelArtifact]) -> ChannelState {
        ChannelState(revision: 1, channel: channel,
                     lead: .lead(id: "lead"),
                     artifacts: artifacts)
    }
}

private func png(_ width: Int, _ height: Int) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}
