import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ToyBoxKit

struct ChannelMessageTests {
    @Test func agentCountsExcludeUsersSystemRowsAndOtherSendersAtTheExactBoundary() {
        let messages = [message(1, .agent("lead")), message(2, .user), message(3, .system),
                        message(4, .agent("member")), message(5, .init(type: "other"))]
        #expect(messages.agentMessageCount() == 2)
        for (boundary, count) in [(0, 2), (1, 1), (3, 1), (4, 0), (5, 0)] {
            #expect(messages.agentMessageCount(after: boundary) == count)
        }
        #expect([ChannelMessage]().agentMessageCount() == 0)
    }

    @Test func unnamedImagesAreNamedByPositionAndDataURLsNeverNameAFile() {
        let inline = ChannelAttachment(url: "data:image/png;base64,iVBORw0KGgo=", mimeType: "image/png")
        #expect(inline.filename == nil)
        #expect(inline.displayName == "Image")
        #expect(inline.imageName(index: 1, count: 3) == "Image 2 of 3")
        #expect(inline.imageName(index: 0, count: 1) == "Image")
        let remote = ChannelAttachment(url: "http://localhost:3210/files/plan.png", mimeType: "image/png")
        #expect(remote.imageName(index: 0, count: 2) == "plan.png")
        #expect(ChannelAttachment().displayName == "Attachment")
        #expect(ChannelAttachment(name: "", url: "/files/plan%20one.png").filename == "plan one.png")
        #expect(ChannelAttachment(name: "Own name", url: "/files/other.png").filename == "Own name")
        #expect(ChannelAttachment(url: "https://server.test/").filename == nil)
        #expect(ChannelAttachment(name: " ").filename == " ")
    }

    @Test func anImageCarriesTheServersSizeAndAVideoNone() throws {
        let served = #"[{"name":"photo.jpg","url":"/api/serve/photo.jpg","mimeType":"image/jpeg","width":3024,"height":4032},"#
            + #"{"name":"clip.mp4","url":"/api/serve/clip.mp4","mimeType":"video/mp4"}]"#
        let attachments = try JSONDecoder().decode([ChannelAttachment].self, from: Data(served.utf8))
        #expect(attachments.map(\.width) == [3024, nil] && attachments.map(\.height) == [4032, nil])
    }

    @Test func onlyTheLeadsRequestsAndWordsThatDontHandOffWorkAreForTheUser() {
        func message(_ text: String, from sender: ChannelMessageSender = .agent("lead"), request: Bool? = nil) -> ChannelMessage {
            .init(id: "m", sequence: 1, timestamp: "2026-10-01T00:00:00Z", sender: sender, content: .text(text), request: request)
        }
        #expect(message("The guide is ready, thanks to @docs").isForUser(leadID: "lead"), "A credit stays the user's")
        #expect(!message("@docs fixed it").isForUser(leadID: "lead"), "Opening with a mention hands work off")
        #expect(!message("  @Ada, take the review").isForUser(leadID: "lead"))
        #expect(!message("@ada").isForUser(leadID: "lead"))
        #expect(message("@ada: which layout?", request: true).isForUser(leadID: "lead"), "A request always is")
        #expect(message("@User here's where things stand").isForUser(leadID: "lead"))
        #expect(message("@ada, ship it, then tell @user").isForUser(leadID: "lead"), "Mentioning @user anywhere counts")
        #expect(!message("@users is a word here").isForUser(leadID: "lead"))
        #expect(!message("@ada, write to me@user.example").isForUser(leadID: "lead"), "An address isn't a mention")
        #expect(message("Write to me@example.com").isForUser(leadID: "lead"))
        #expect(!message("Done, see the guide", from: .agent("ada")).isForUser(leadID: "lead"), "Members answer to the lead")
        #expect(message("Done. @user, the guide is ready", from: .agent("ada")).isForUser(leadID: "lead"))
        #expect(!message("Thanks @user", from: .user).isForUser(leadID: "lead"))
        // Code is text, as the transcript draws it, so it neither opens with a mention nor names @user.
        #expect(message("`@critic` can you check this?").isForUser(leadID: "lead"))
        #expect(message("    @critic run this").isForUser(leadID: "lead"))
        #expect(!message("@writer Show how a member's `@user` reply looks.").isForUser(leadID: "lead"))
        #expect(!message("Done. `@user` is the reserved handle", from: .agent("ada")).isForUser(leadID: "lead"))
    }

    @Test func attachmentTypesPreferMIMEThenFilenameAndRecognizeSVG() {
        let pdf = ChannelAttachment(name: "misleading.png", mimeType: "application/pdf")
        #expect(pdf.contentType == .pdf)
        #expect(!pdf.isImage)
        #expect(ChannelAttachment(name: "drawing.svg").isImage)
        #expect(ChannelAttachment(mimeType: "image/svg+xml").isImage)
        #expect(ChannelAttachment(url: "/files/photo.png").isImage)
        #expect(ChannelAttachment().contentType == nil)
        #expect(!ChannelAttachment().isImage)
    }

    /// Newest first, with a placeholder for a message that hasn't loaded or that the server would
    /// never bookmark, and the first message wins when an unconfirmed send shares its sequence.
    @Test func bookmarksListNewestFirstAndResolveOnlyLoadedConversationMessages() {
        var confirmed = message(4, .user)
        confirmed.content = .text("Confirmed")
        let pending = ChannelMessage(id: "pending", sequence: 4, timestamp: "2026-10-24T08:00:00Z",
                                     sender: .user, content: .text("Pending"))
        let system = ChannelMessage(id: "3", sequence: 3, timestamp: "2026-10-24T08:00:00Z",
                                    sender: .system, content: .system(.init(type: "member_added")))
        let messages = [message(2, .agent("lead")), system, confirmed, pending]
        let list = ChannelBookmark.list([1, 2, 3, 4], in: messages)
        #expect(list.map(\.id) == [4, 3, 2, 1])
        #expect(list.map(\.message) == [confirmed, nil, messages[0], nil])
        #expect(list.map { $0.preview(agents: []) } == ["Confirmed", nil, "Update", nil])
        #expect(ChannelBookmark.list([], in: messages).isEmpty)
    }

    /// The first line of plain text, like a notification's, or the attachment count without words.
    /// An agent's leading mentions drop out like the transcript's, and the user's stay.
    @Test func bookmarkPreviewsTheFirstPlainLineOrCountsAttachments() {
        let agents = [ChannelAgent(id: "ada", name: "Ada"), ChannelAgent(id: "pixel", name: "Pixel")]
        func preview(_ text: String, attachments: Int = 0, from sender: ChannelMessageSender = .user) -> String? {
            var message = message(1, sender)
            message.content = .text(text)
            message.attachments = attachments == 0 ? nil : Array(repeating: ChannelAttachment(), count: attachments)
            return ChannelBookmark(sequence: 1, message: message).preview(agents: agents)
        }
        #expect(preview("@ada @pixel Connect the **public** transcript", from: .agent("lead"))
                == "Connect the public transcript")
        #expect(preview("@ada Connect it") == "@ada Connect it")
        #expect(preview("## Plan\n\nShip **it**") == "Plan")
        #expect(preview("", attachments: 1) == "1 attachment")
        #expect(preview("  \n---\n", attachments: 2) == "2 attachments")
    }

    private func message(_ sequence: Int, _ sender: ChannelMessageSender) -> ChannelMessage {
        .init(id: "\(sequence)", sequence: sequence, timestamp: "2026-10-24T08:00:00Z",
              sender: sender, content: .text("Update"))
    }
}
