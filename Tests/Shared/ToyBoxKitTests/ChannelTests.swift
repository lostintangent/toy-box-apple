import Foundation
import Testing
@testable import ToyBoxKit

struct ChannelTests {
    let ada = ChannelAgent(id: "ada", name: "Ada")

    @Test func purposePreviewKeepsTheOriginalFirstLineSemantics() {
        func preview(_ purpose: String?) -> String? {
            Channel(id: "c", name: "C", purpose: purpose, model: .init(provider: "p", name: "m"),
                    updatedAt: "2026-10-01T00:00:00Z").purposePreview
        }
        #expect(preview("  Ship the demo  \nThen the docs") == "Ship the demo")
        #expect(preview("\n\nFirst\r\nSecond") == "First")
        #expect(preview(" \nSecond") == nil)
        #expect(preview("") == nil)
        #expect(preview(nil) == nil)
    }

    @Test func attentionAndIdentity() {
        var channel = Channel(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                              latestSequence: 10, seenThrough: 4, completedSequence: 7, requestSequence: 8,
                              inbox: [message(8, request: true), message(9)], updatedAt: "2026-10-01T00:00:00Z")
        #expect(channel.sidebarAttention(isOpen: true) == .waiting)
        channel.inbox.removeFirst()
        #expect(channel.attention == .finished && channel.canMarkRead, "The inbox decides, not requestSequence")
        #expect(channel.sidebarAttention(isOpen: true) == nil)
        channel.seenThrough = 7
        #expect(channel.attention == .unread)
        channel.read(through: 10)
        #expect(channel.attention == nil)
        #expect(ChannelAgent(id: "removed", in: [ada]).name == "Deleted agent")
    }

    @Test func agentsTalkingAmongThemselvesLeaveAChannelRead() {
        var channel = Channel(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                              latestSequence: 10, seenThrough: 4, updatedAt: "2026-10-01T00:00:00Z")
        #expect(channel.attention == nil && !channel.canMarkRead, "Six messages you haven't read, none of them for you")
        channel.inbox = [message(10)]
        #expect(channel.attention == .unread && channel.canMarkRead)
    }

    @Test func aChoiceSendsOnlyWhileItsRequestIsTheOneOpen() {
        var channel = Channel(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                              latestSequence: 12, inbox: [message(10, request: true), message(11)],
                              updatedAt: "2026-10-01T00:00:00Z")
        #expect(channel.choiceSends(answering: 10))
        channel.inbox.append(message(12, request: true))
        #expect(!channel.choiceSends(answering: 10) && !channel.choiceSends(answering: 12),
                "A reply answers both, so a choice joins it")
        channel.inbox = [message(12, request: true)]
        #expect(!channel.choiceSends(answering: 10), "A choice on a request that's gone joins the reply")
    }

    private func message(_ sequence: Int, request: Bool = false) -> ChannelMessage {
        .init(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-01T00:00:00Z", sender: .agent("test"),
              content: .text("For you"), request: request ? true : nil)
    }

    @Test func anArchivedChannelKeepsItsRowsAttentionButNothingCountsIt() {
        var channel = Channel(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                              latestSequence: 10, seenThrough: 4, requestSequence: 8,
                              inbox: [message(8, request: true), message(9)], updatedAt: "2026-10-01T00:00:00Z")
        for group in [nil, Channel.Group.pinned] {
            channel.group = group
            #expect(channel.countedAttention() == .waiting)
        }
        channel.group = .archived
        #expect(channel.sidebarAttention(isOpen: false) == .waiting)
        #expect(channel.countedAttention() == nil)
        channel.inbox.removeFirst()
        #expect(channel.sidebarAttention(isOpen: false) == .unread)
        #expect(channel.countedAttention() == nil)
    }

    @Test func anAvatarDecodesAsAMarkOrAnImageAndIsAbsentWhenNeverSet() throws {
        func channel(_ avatar: String) throws -> Channel {
            try JSONDecoder().decode(Channel.self, from: Data("""
            {"id":"c","name":"C","model":{"provider":"p","name":"m"},"latestSequence":4,"seenThrough":4,
             "completedSequence":null,"requestSequence":null,"updatedAt":"2026-10-01T00:00:00Z"\(avatar)}
            """.utf8))
        }
        let image = ChannelAvatar.image("/api/serve/machine/channels/c/avatar-0123.png")
        let marked = try channel(##","avatar":{"mark":"M4 12H20","color":"#123456"}"##)
        #expect(marked.avatar == .mark(.init(mark: "M4 12H20", color: "#123456")))
        #expect(try channel(#","avatar":{"image":"/api/serve/machine/channels/c/avatar-0123.png"}"#).avatar == image)
        #expect(try channel("").avatar == nil)
    }

    @Test func pinnedChannelsLeadTheListAndArchivedOnesWaitApart() {
        let groups: [Channel.Group?] = [nil, .archived, .pinned, nil, .pinned]
        let channels = groups.enumerated().map { index, group in
            var channel = Channel(id: "\(index)", name: "\(index)", model: .init(provider: "p", name: "m"),
                                  updatedAt: "2026-10-01T00:00:00Z")
            channel.group = group
            return channel
        }
        #expect(channels.listOrder.map(\.id) == ["2", "4", "0", "3"])
        #expect(channels.archived.map(\.id) == ["1"])
        #expect(channels.listOrder(showingArchived: true).map(\.id) == ["2", "4", "0", "3", "1"])
    }

    @Test func anAvatarChangeSetsTheChannelsAvatarAsARenameSetsItsName() throws {
        let url = try #require(Bundle.module.url(forResource: "channel-snapshot", withExtension: "json",
                                                subdirectory: "Fixtures"))
        var state = try JSONDecoder().decode(ChannelState.self, from: Data(contentsOf: url))
        state.channel.seenThrough = state.channel.latestSequence
        let sequence = state.channel.latestSequence + 1
        let message = try JSONDecoder().decode(ChannelMessage.self, from: Data("""
            {"id":"avatar","sequence":\(sequence),"timestamp":"2026-11-12T05:30:00.000Z","sender":{"type":"system"},
             "content":{"type":"channel_avatar_changed","actor":{"type":"agent","agentId":"lead"},
                        "avatar":{"image":"/api/serve/machine/channels/c/avatar-0123.png"}}}
            """.utf8))
        let system = try #require(message.system)
        #expect(system.actor == .agent("lead"))
        #expect(system.avatar == .image("/api/serve/machine/channels/c/avatar-0123.png"))

        let next = state.applying(.change(.message(message), revision: state.revision + 1))
        #expect(next.channel.avatar == system.avatar)
        #expect(next.channel.updatedAt == message.timestamp)
        #expect(next.channel.unreadAfter == sequence - 1)
        let missing = Data(#"{"type":"channel_avatar_changed","actor":{"type":"user"}}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ChannelSystemContent.self, from: missing) }
    }

    /// Mirrors Toy Box 0.4.5's `reduceChannel`, which moves the server's read position the same way.
    @Test func yourMessageReadsTheChannelThroughItselfAndClearsACompletion() throws {
        let url = try #require(Bundle.module.url(forResource: "channel-snapshot", withExtension: "json",
                                                subdirectory: "Fixtures"))
        var state = try JSONDecoder().decode(ChannelState.self, from: Data(contentsOf: url))
        func post(_ sender: String) throws {
            let sequence = state.channel.latestSequence + 1
            let message = try JSONDecoder().decode(ChannelMessage.self, from: Data("""
                {"id":"m\(sequence)","sequence":\(sequence),"timestamp":"2026-11-12T05:30:00.000Z",
                 "sender":\(sender),"content":"Found a regression."}
                """.utf8))
            state = state.applying(.change(.message(message), revision: state.revision + 1))
        }

        try post(#"{"type":"agent","agentId":"\#(state.lead.id)"}"#)
        state.channel.requestSequence = nil
        state.channel.completedSequence = state.channel.latestSequence
        #expect(state.channel.attention == .finished)
        try post(#"{"type":"user"}"#)
        #expect(state.channel.seenThrough == state.channel.latestSequence)
        #expect(state.channel.attention == nil)
    }

    @Test func folderNamesUseTheLastComponentAndPreserveRootAndEmptyPaths() {
        #expect(Channel.folderName(of: "/srv/work/toy-box") == "toy-box")
        #expect(Channel.folderName(of: "/srv/work/toy-box/") == "toy-box")
        #expect(Channel.folderName(of: "/") == "/")
        #expect(Channel.folderName(of: "") == "")
    }
}
