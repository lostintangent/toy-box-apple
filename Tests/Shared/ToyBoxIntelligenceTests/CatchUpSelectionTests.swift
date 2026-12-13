import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxIntelligence

struct CatchUpSelectionTests {
    typealias T = TestChannel

    @Test func needsFourAgentMessagesAndAScreenOfText() throws {
        let long = T.paragraph + " " + T.paragraph
        let three = try T.state([T.message(1, "Hi"), T.message(2, from: "ada-engineer", long),
                                 T.message(3, from: "moss-reviewer", long), T.message(4, from: "kit-writer", long)])
        #expect(CatchUpRequest(server: T.server, state: three, unreadAfter: 1) == nil)

        let short = try T.state((2...9).map { T.message($0, from: "ada-engineer", "On it, \($0).") })
        #expect(CatchUpRequest(server: T.server, state: short, unreadAfter: 1) == nil)

        let busy = try T.state([T.message(1, "Hi"), T.message(2, from: "ada-engineer", long),
                                T.message(3, from: "user", long), T.message(4, from: "moss-reviewer", long),
                                T.message(5, from: "kit-writer", long), T.message(6, "On it.")])
        let request = try #require(CatchUpRequest(server: T.server, state: busy, unreadAfter: 1))
        #expect(request.unreadFromOthers == 4)
        #expect(request.through == 6)
        #expect(request.key == .init(server: "http://127.0.0.1:3210", channelId: "studio-demo", unreadAfter: 1, through: 6, request: nil,
                                     scope: .unread))
        #expect(CatchUpRequest(server: T.server, state: busy, unreadAfter: nil) == nil)
    }

    @Test func ownMessagesAndChannelEventsDoNotCount() throws {
        let long = T.paragraph
        var messages = (2...4).map { T.message($0, from: "ada-engineer", long + " \($0)") }
        messages += (5...12).map { T.message($0, from: "user", long + " \($0)") }
        messages += (13...20).map { T.event($0, ChannelSystemContent(type: "preview_changed", actor: .agent("studio-demo"))) }
        #expect(CatchUpRequest(server: T.server, state: try T.state(messages), unreadAfter: 1) == nil)
    }

    @Test func pendingRequestFeedsNeedsYouOnly() throws {
        let messages = [
            T.message(3, "Should we keep the sidebar? Reply with your preference.", request: true),
            T.message(4, from: "ada-engineer", "Moved the sidebar into a split view."),
            T.message(5, from: "user", "Looks good so far."),
            T.message(6, from: "moss-reviewer", "Reviewed the split view."),
        ]
        let state = try T.state(messages, requestSequence: 3)
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 3,
                                                  minimumUnread: 1, minimumCharacters: 0))
        #expect(request.request?.sequence == 3)
        #expect(request.entries.map(\.sequence) == [4, 6])
        #expect(request.unreadFromOthers == 2)
    }

    @Test func theNewestOpenRequestWaitsEvenBeforeTheLoadedMessages() throws {
        let state = try T.state([
            T.message(10, from: "ada-engineer", "Moved the sidebar into a split view."),
            T.message(11, from: "moss-reviewer", "Reviewed the split view."),
        ], requestSequence: 4)
        let open = [T.message(2, "Which accent color?", request: true),
                    T.message(4, "Should we keep the sidebar? Reply with your preference.", request: true)]
        let request = try #require(CatchUpRequest(server: T.server, state: state, openRequests: open, unreadAfter: 9,
                                                  minimumUnread: 1, minimumCharacters: 0))
        #expect(request.request?.line == "[4] Lead: Should we keep the sidebar? Reply with your preference.")
        #expect(request.entries.map(\.sequence) == [10, 11])
        #expect(CatchUpDigest(state: state, openRequests: open, unreadAfter: 9).request?.sequence == 4)

        // A summary made before the list's requests arrived can't stand in for one that has them.
        let before = try #require(CatchUpRequest(server: T.server, state: state, openRequests: [], unreadAfter: 9,
                                                 minimumUnread: 1, minimumCharacters: 0))
        #expect(before.key != request.key)
    }

    @Test func repeatedTextCollapsesToItsLatestCopy() throws {
        let state = try T.fixture("history-demo")
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 450))
        let fingerprints = request.entries.map { $0.text.fingerprint }
        #expect(Set(fingerprints).count == fingerprints.count)
        #expect(request.entries.count < 10)
        #expect(request.entries.contains { $0.sequence == 479 })
        #expect(!request.entries.contains { $0.sequence == 478 })
        #expect(request.request?.sequence == 480)
        #expect(!request.entries.contains { $0.sequence == 480 })
    }

    @Test func dailyDigestCannotReuseAnUnreadSummaryWithAnOlderPendingRequest() throws {
        let state = try T.fixture("history-demo")
        let unread = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 450))
        var dailyState = state
        dailyState.channel.requestSequence = nil
        let daily = try #require(CatchUpRequest(server: T.server, state: dailyState, unreadAfter: 450,
                                               scope: .dailyDigest))
        #expect(unread.key.unreadAfter == daily.key.unreadAfter && unread.through == daily.through)
        #expect(unread.key != daily.key)
        #expect(daily.key.scope == .dailyDigest && daily.request == nil)
    }

    @Test func linesNameSpeakersAndAddressees() throws {
        let state = try T.fixture("studio-demo")
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 8,
                                                  minimumUnread: 1, minimumCharacters: 0))
        let lines = request.entries.map(\.line)
        #expect(lines.contains("[9] Lead to Ada, Pixel: Connect the public transcript, then make the team's progress easy to follow."))
        #expect(lines.contains("[12] Ada to Moss: Messages and reconnects now use the same public Channel state. Moss Please review the handoff. (attached 2 images)"))
        #expect(lines.contains { $0.hasPrefix("[10] Pixel shared the file \u{201C}") })
        #expect(lines.contains("[14] Lead changed the preview."))
        #expect(lines.contains("[13] The routine \u{201C}Daily review\u{201D} was scheduled."))
        #expect(!lines.contains { $0.hasPrefix("[16]") || $0.hasPrefix("[17]") })
    }

    @Test func removedArtifactsReadAsRemovalsInCatchUp() throws {
        var state = try T.fixture("studio-demo")
        let index = try #require(state.messages.firstIndex { $0.sequence == 10 })
        let shared = try #require(state.messages[index].system)
        state.messages[index].content = .system(ChannelSystemContent(
            type: "artifact_removed", actor: shared.actor, artifact: shared.artifact))
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 8,
                                                  minimumUnread: 1, minimumCharacters: 0))
        let lines = request.entries.map(\.line)
        #expect(lines.contains { $0.hasPrefix("[10] Pixel removed the file \u{201C}") })
        #expect(!lines.contains { $0.hasPrefix("[10] Pixel shared") })
    }

    @Test func removalsNameTheirRemoverInCatchUp() throws {
        let nova = ChannelAgent(id: "nova-accessibility", name: "Nova")
        let state = try T.state([
            T.message(9, from: "ada-engineer", "Handing off the release notes."),
            T.event(10, ChannelSystemContent(type: "member_left", actor: .user, member: nova)),
            T.event(11, ChannelSystemContent(type: "member_left", actor: .agent("studio-demo"), member: nova)),
        ])
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 8,
                                                  minimumUnread: 1, minimumCharacters: 0))
        #expect(request.entries.filter { $0.sequence >= 10 }.map(\.line)
            == ["[10] You removed Nova.", "[11] Lead removed Nova."])
    }

    @Test func avatarChangesReadLikeRenamesInCatchUp() throws {
        func entry(_ type: String) throws -> CatchUpEntry {
            var state = try T.fixture("studio-demo")
            let index = try #require(state.messages.firstIndex { $0.sequence == 14 })
            let preview = try #require(state.messages[index].system)
            state.messages[index].content = .system(ChannelSystemContent(type: type, actor: preview.actor, name: "Studio"))
            let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 8,
                                                      minimumUnread: 1, minimumCharacters: 0))
            return try #require(request.entries.first { $0.sequence == 14 })
        }
        let avatar = try entry("channel_avatar_changed")
        #expect(avatar.line == "[14] Lead changed the channel's avatar.")
        #expect(try avatar.priority == entry("channel_renamed").priority)
    }

    @Test func eventsAndAddressedMessagesOutrankCoordination() throws {
        let state = try T.fixture("studio-demo")
        let request = try #require(CatchUpRequest(server: T.server, state: state, unreadAfter: 8,
                                                  minimumUnread: 1, minimumCharacters: 0))
        let priority = Dictionary(uniqueKeysWithValues: request.entries.map { ($0.sequence, $0.priority) })
        #expect(try #require(priority[10]) > #require(priority[14]))
        #expect(try #require(priority[12]) > #require(priority[13]))
    }

    @Test func markdownBecomesOneLineOfProse() {
        let agents = [ChannelAgent(id: "ada", name: "Ada")]
        let text = """
            ## Done
            **Shipped** `ChannelStore` and [the spec](https://example.com), cc @ada.
            - one
            - two
            ```swift
            let x = 1
            ```
            """.plainProse(agents: agents)
        #expect(text == "Done Shipped ChannelStore and the spec, cc Ada.; one; two (code)")
    }

    @Test func imageKeysAreTheNormalizedServerAndDigestNotTheFile() {
        let a = AltTextRequest(server: URL(string: "HTTP://LocalHost:3210/")!, digest: "abc", fileURL: URL(filePath: "/a"))
        let b = AltTextRequest(server: URL(string: "http://localhost:3210")!, digest: "abc", fileURL: URL(filePath: "/b"))
        let c = AltTextRequest(server: URL(string: "http://localhost:3211")!, digest: "abc", fileURL: URL(filePath: "/a"))
        let d = AltTextRequest(server: URL(string: "http://localhost:3210")!, digest: "def", fileURL: URL(filePath: "/a"))
        #expect(a.key == b.key)
        #expect(a.key != c.key)
        #expect(a.key != d.key)
    }
}
