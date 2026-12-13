import ToyBoxClient
import ToyBoxKit
import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor @Observable
final class ComposerSession {
    let composer: ChannelComposerSession
    let dictation: Dictation
    let editor = ComposerEditor()
    var mentionHighlight: String?
    var dismissedMention: AgentMentions.Query?
    var restoresFocusAfterPresentation = false
    /// Height of the composer glass. The list used to be an overlay on that view, so this is the
    /// height it was proposed and still the cap that keeps it from growing up the transcript.
    var mentionListMaxHeight: CGFloat = 0
    /// Height of the composer bar, used to sit the list 8 points above the glass now that the
    /// overlay comes after `.safeAreaBar`.
    var mentionBarHeight: CGFloat = 0
    private var photoImportCount = 0
    var store: ChannelStore { composer.store }
    var draft: ComposerDraft { composer.draft }

    var mentionQuery: AgentMentions.Query? {
        guard editor.isFocused, !editor.hasMarkedText, !dictation.isSessionActive else { return nil }
        return .match(text: draft.text, selection: editor.selection)
    }

    var mentionChoices: [AgentMentions.Choice] {
        guard let query = mentionQuery, query != dismissedMention else { return [] }
        return AgentMentions.Choice.choices(matching: query.text, among: store.roster)
    }

    func preparePresentation() {
        restoresFocusAfterPresentation = editor.isFocused
        dictation.deactivate()
    }

    func presentEdit(agentId: String, using management: ManagementPresenter) {
        preparePresentation()
        if let target = store.target { management.present(.editMember(target, agentId: agentId)) }
    }

    func acceptMention(_ choice: AgentMentions.Choice, using management: ManagementPresenter) {
        guard let query = mentionQuery else { return }
        if choice.isCreate {
            guard store.phase.isConnected else { return }
            dismissedMention = query
            preparePresentation()
            if let target = store.target { management.present(.addMember(target, name: choice.name)) }
        } else {
            editor.replace(query.range, with: "\(choice.handle) ")
        }
    }

    func handleMentionKey(_ key: ComposerCompletionKey, using management: ManagementPresenter) -> Bool {
        let choices = mentionChoices
        guard !choices.isEmpty else { return false }
        let index = choices.firstIndex { $0.id == mentionHighlight } ?? 0
        switch key {
        case .previous: mentionHighlight = choices[max(0, index - 1)].id
        case .next: mentionHighlight = choices[min(choices.count - 1, index + 1)].id
        case .accept: acceptMention(choices[index], using: management)
        case .dismiss: dismissedMention = mentionQuery
        }
        return true
    }

    convenience init(store: ChannelStore, draft: ComposerDraft? = nil, dictationSystem: DictationSystem? = nil) {
        self.init(composer: ChannelComposerSession(
            store: store, draft: draft ?? .shared(serverURL: store.api.baseURL, channelID: store.id,
                                                 imageIsReadable: Self.imageIsReadable)
        ), dictationSystem: dictationSystem)
    }

    /// A session on another's reply, like the Inbox page's, which sends on the channel list's connection.
    init(composer: ChannelComposerSession, dictationSystem: DictationSystem? = nil) {
        self.composer = composer
        dictation = Dictation(system: dictationSystem ?? .live)
        dictation.draftRevision = { [draft = self.draft] in draft.revision }
        editor.selection = NSRange(location: self.draft.text.utf16.count, length: 0)
    }

    var isLoadingAttachments: Bool { photoImportCount > 0 || draft.isLoadingAttachments }

    var canSend: Bool {
        !editor.hasMarkedText && !dictation.holdsSend
            && composer.canSend(hasAdditionalContent: dictation.hasWords,
                                isLoadingAdditionalAttachments: photoImportCount > 0)
    }

    @discardableResult
    func send() async -> Bool {
        guard canSend else { return false }
        guard await dictation.stop(.send) else { return false }
        return await composer.send() != nil
    }

    func reply(to agent: ChannelAgent) {
        dictation.commitNow()
        let insertion: (String) -> Bool = { [editor, draft] prefix in
            if editor.textView != nil { return editor.replace(NSRange(location: 0, length: 0), with: prefix) }
            draft.text = prefix + draft.text
            editor.selection = NSRange(location: prefix.utf16.count, length: 0)
            return true
        }
        if composer.reply(to: agent, insertingPrefix: insertion) { editor.focus() }
    }

    /// Adds words after the reply through the text view, so Undo takes them back out, with the caret
    /// after them. Words already there only focus the reply.
    func addToReply(_ words: String) {
        dictation.commitNow()
        let replacing: (NSRange, String) -> Bool = { [editor, draft] range, text in
            if editor.textView != nil { return editor.replace(range, with: text) }
            draft.text = (draft.text as NSString).replacingCharacters(in: range, with: text)
            editor.selection = NSRange(location: range.location + text.utf16.count, length: 0)
            return true
        }
        composer.addToReply(words, replacing: replacing)
        editor.focus()
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        photoImportCount += 1
        defer { photoImportCount -= 1 }
        var failures: [String] = []
        for (index, item) in items.enumerated() {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                let name = "Video \(index + 1)"
                do {
                    switch try await item.loadTransferable(type: PickedVideo.self)?.video {
                    case .success(var video):
                        video.name = "\(name).\(UTType(mimeType: video.mimeType)?.preferredFilenameExtension ?? "mov")"
                        draft.append(video)
                    case .failure(let error): failures.append(ComposerDraft.failure(error, name: name))
                    case nil: failures.append("\(name): No readable video was provided.")
                    }
                } catch {
                    failures.append("\(name): \(error.localizedDescription)")
                }
                continue
            }
            guard let type = item.supportedContentTypes.first(where: { $0.conforms(to: .image) }),
                  let mimeType = type.preferredMIMEType else {
                failures.append("Photo \(index + 1): Only images and videos can be attached.")
                continue
            }
            let name = "Photo \(index + 1).\(type.preferredFilenameExtension ?? "image")"
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    draft.append(.init(name: name, mimeType: mimeType, data: data))
                } else {
                    failures.append("\(name): No readable image data was provided.")
                }
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { draft.error = failures.joined(separator: "\n") }
    }

    static func imageIsReadable(_ data: Data) -> Bool { UIImage(data: data) != nil }
}

/// A video from Photos, read from the file it hands over only when it's within the limit, so a
/// long recording is refused without loading it, and typed by that file.
private struct PickedVideo: Transferable {
    let video: Result<ComposerAttachment, any Error>

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedVideo(video: Result { try ComposerDraft.video(at: received.file) })
        }
    }
}
