import ToyBoxKit
import CoreGraphics
import CryptoKit
import Foundation
import Observation
import Synchronization
import UniformTypeIdentifiers

public struct ComposerAttachment: Equatable, Identifiable, Sendable {
    /// The most the server takes in one attachment, before base64. A video over it is refused
    /// rather than compressed, while an image shrinks to its own smaller limit.
    public static let maximumVideoBytes = 20_000_000

    public var id: UUID
    public var name: String
    public var mimeType: String
    public var data: Data

    public init(id: UUID = UUID(), name: String, mimeType: String, data: Data) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }

    public var attachment: ChannelAttachment {
        .init(name: name, mimeType: mimeType, base64: data.base64EncodedString())
    }

    public var isVideo: Bool { Self.isVideo(mimeType) }

    /// A video type's MIME type, or the one the file's extension names when the type is only
    /// `public.movie`, which has none.
    public static func videoMIMEType(for type: UTType?, url: URL? = nil) -> String? {
        [type, url.flatMap { UTType(filenameExtension: $0.pathExtension) }].lazy
            .compactMap { $0?.preferredMIMEType }.first(where: isVideo)
    }

    /// The server's own test, which takes any `video/*` type.
    private static func isVideo(_ mimeType: String) -> Bool { mimeType.hasPrefix("video/") }

    /// A video's first frame, so a sending message draws its poster at once. The player reads only
    /// files, so the bytes sit in a temporary one while it does.
    func firstFrame() async -> CGImage? {
        let suffix = UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "mov"
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(suffix)")
        guard (try? data.write(to: file)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        return await ChannelThumbnails.firstFrame(of: file)
    }

    /// The image as a send carries it: unchanged when it's within the limits, otherwise a JPEG that
    /// is. The limits are the server's 8000 pixels and 5 MB, or smaller ones, which also bound the
    /// decode and the request for a memory-limited extension.
    public func preparedForSending(maximumDimension: Int = .max, maximumBytes: Int = .max) throws -> ComposerAttachment {
        let dimension = min(maximumDimension, ComposerImageEncoding.maximumDimension)
        let bytes = min(maximumBytes, ComposerImageEncoding.maximumBytes)
        return try ComposerImageEncoding.passthrough(self, maximumDimension: dimension, maximumBytes: bytes)
            ?? ComposerImageEncoding.normalize(self, fallback: nil, maximumDimension: dimension, maximumBytes: bytes)
    }
}

@MainActor @Observable
public final class ComposerDraft {
    public enum Scope: Hashable {
        case conversation
        case quickSend
        case quickSendIncoming
        case inboxReply(sequence: Int)

        fileprivate var storageComponent: String? {
            switch self {
            case .conversation: nil
            case .quickSend: "quick-send"
            case .quickSendIncoming: "quick-send-incoming"
            case .inboxReply(let sequence): "inbox-reply:\(sequence)"
            }
        }
    }

    private struct SavedImage: Codable, Sendable {
        var id: UUID
        var name: String
        var mimeType: String
    }

    private struct Saved: Codable, Sendable {
        var text: String
        var images: [SavedImage]
    }

    private static var drafts: [String: ComposerDraft] = [:]
    public var text = "" {
        didSet {
            if text != oldValue {
                revision = UUID()
                saveAfterPause()
            }
        }
    }
    public private(set) var attachments: [ComposerAttachment] = []
    public private(set) var revision = UUID()
    private var loadingAttachmentCount = 0
    private var failedAttachmentIDs: Set<UUID> = []
    private var changedAttachmentIDs: Set<UUID> = []
    private var reattachments: [UUID: UUID] = [:]
    /// False once a write fails, and true again only when the newest draft is on disk.
    public private(set) var isSavedLocally = true
    /// Whether a write of this draft is still running or waiting, including typing's pause.
    private(set) var isSaving = false
    public private(set) var isNew = true
    /// True while a session hands these words to the outbox, until they're saved, so no other
    /// session on this draft, like the channel's while its card sends, offers them again.
    public internal(set) var isSubmitting = false
    public var error: String?
    private let fileURL: URL?
    private let writer: Writer?
    /// How many saves this draft has handed its writer, which writes each at most once.
    @ObservationIgnored private(set) var saveGeneration = 0
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// Drafts whose typing waits out its pause, which `finishSaving` writes at once.
    private static var pausing: [ObjectIdentifier: ComposerDraft] = [:]
    /// Typing writes at most once in this long, from its first key. A burst writes once, and a crash
    /// loses at most the last second of typing.
    static let savePause = Duration.seconds(1)
    private let imageIsReadable: @MainActor (Data) -> Bool
    // AppKit also renders SVG sources for which ImageIO reports zero images.
    private let rasterizeImage: (@Sendable (Data, Int) async -> CGImage?)?
    @ObservationIgnored var thumbnailDecoder: @Sendable (Data, Int) async -> CGImage? = {
        ChannelImageDecoder.thumbnail(data: $0, maxPixelSize: $1)
    }
    private var restoring = true

    public static func storageKey(serverURL: URL, channelID: String, scope: Scope = .conversation) -> String {
        let identity = "\(ChannelTarget.normalizedServer(serverURL))\n\(channelID)"
            + (scope.storageComponent.map { "\n\($0)" } ?? "")
        return SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Where every draft is saved, as a file with a folder of its images beside it.
    private nonisolated static var folder: URL { URL.savedWriting().appendingPathComponent("Drafts", isDirectory: true) }

    public static func shared(serverURL: URL, channelID: String, scope: Scope = .conversation,
                              imageIsReadable: @escaping @MainActor (Data) -> Bool,
                              rasterizeImage: (@Sendable (Data, Int) async -> CGImage?)? = nil) -> ComposerDraft {
        let key = storageKey(serverURL: serverURL, channelID: channelID, scope: scope)
        if let draft = drafts[key] { return draft }
        let fileURL = folder.appendingPathComponent("\(key).json")
        let draft = ComposerDraft(fileURL: fileURL, imageIsReadable: imageIsReadable, rasterizeImage: rasterizeImage)
        drafts[key] = draft
        return draft
    }

    public init(fileURL: URL? = nil, imageIsReadable: @escaping @MainActor (Data) -> Bool,
                rasterizeImage: (@Sendable (Data, Int) async -> CGImage?)? = nil) {
        self.imageIsReadable = imageIsReadable
        self.rasterizeImage = rasterizeImage
        self.fileURL = fileURL
        writer = fileURL.map(Writer.init(fileURL:))
        isSavedLocally = fileURL != nil
        load()
    }

    private func load() {
        restoring = true
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            let imagesURL = fileURL.deletingPathExtension()
            isNew = false
            do {
                let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: fileURL))
                text = saved.text
                attachments = saved.images.map { image in
                    do {
                        let data = try Data(contentsOf: imagesURL.appendingPathComponent(image.id.uuidString))
                        return .init(id: image.id, name: image.name, mimeType: image.mimeType, data: data)
                    } catch {
                        self.error = "\(image.name) could not be restored. Remove it and attach it again: \(error.localizedDescription)"
                        return .init(id: image.id, name: image.name, mimeType: image.mimeType, data: Data())
                    }
                }
                if attachments.contains(where: { !isReadable($0) }), error == nil {
                    error = "A saved attachment cannot be read. Remove it and attach it again."
                }
            } catch {
                self.error = "The saved draft could not be restored: \(error.localizedDescription)"
                isSavedLocally = false
            }
        }
        restoring = false
        normalizeUnsentImages()
    }

    public var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    public var hasUnreadableAttachment: Bool {
        attachments.contains(where: isUnreadable)
    }

    /// Whether an attachment can't be sent until it's reattached: its preparation failed, an image
    /// can't be decoded, or a video's bytes are gone, since a video goes as it is.
    public func isUnreadable(_ attachment: ComposerAttachment) -> Bool {
        failedAttachmentIDs.contains(attachment.id) || !isReadable(attachment)
    }

    private func isReadable(_ image: ComposerAttachment) -> Bool {
        image.isVideo ? !image.data.isEmpty : imageIsReadable(image.data)
    }
    public var isLoadingAttachments: Bool { loadingAttachmentCount > 0 }
    public var isOverLimit: Bool { text.utf16.count > ChannelMessage.maxLength }

    /// Puts `incoming` after `existing`, a blank line apart, or on the same line when `existing` is only
    /// @handles, like Reply's. A side that's only whitespace adds nothing, and `existing` drops its
    /// trailing whitespace first, so the gap is always one blank line or one space.
    public nonisolated static func joined(_ existing: String, _ incoming: String) -> String {
        guard let edit = joining(incoming, to: existing) else { return existing }
        return (existing as NSString).replacingCharacters(in: edit.range, with: edit.text)
    }

    /// The edit that makes `joined(existing, incoming)`: the range of `existing` it replaces, which is
    /// its trailing whitespace, and the text that goes there. Nil when `incoming` adds nothing.
    public nonisolated static func joining(_ incoming: String, to existing: String) -> (range: NSRange, text: String)? {
        guard incoming.contains(where: { !$0.isWhitespace }) else { return nil }
        let length = existing.utf16.count
        guard let end = existing.lastIndex(where: { !$0.isWhitespace }) else {
            return (NSRange(location: 0, length: length), incoming)
        }
        let start = existing.utf16.distance(from: existing.startIndex, to: existing.index(after: end))
        let gap = isOnlyHandles(existing) ? " " : "\n\n"
        return (NSRange(location: start, length: length - start), gap + incoming)
    }

    private nonisolated static func isOnlyHandles(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            word.count > 1 && word.first == "@"
                && word.dropFirst().allSatisfy { $0 == "-" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
        }
    }

    /// Whether the text holds `choice` as a paragraph of its own, after any handles, as adding a
    /// choice to the reply leaves it.
    public func holds(choice: String) -> Bool {
        func words(_ text: Substring) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
        let choice = words(Substring(choice))
        guard !choice.isEmpty else { return false }
        return text.components(separatedBy: "\n\n").contains { paragraph in
            Array(words(Substring(paragraph)).drop { Self.isOnlyHandles(String($0)) }) == choice
        }
    }

    /// Puts `words`, trimmed, after the text, as `joined` does.
    public func append(_ words: String) {
        text = Self.joined(text, words.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func isSendable(hasAdditionalContent: @autoclosure () -> Bool = false) -> Bool {
        (hasContent || hasAdditionalContent()) && !isLoadingAttachments && !hasUnreadableAttachment && !isOverLimit
    }

    public func removeAttachment(id: UUID) {
        ComposerThumbnails.remove(id: id)
        attachments.removeAll { $0.id == id }
        failedAttachmentIDs.remove(id)
        reattachments[id] = nil
        changed()
    }

    /// Keeps the original slot and attempted payload until preparation succeeds.
    /// A removed or superseded slot is never restored by an older operation.
    @discardableResult
    public func reattach(id: UUID, from url: URL) async -> Bool {
        guard let original = attachments.first(where: { $0.id == id }) else {
            error = "\(url.lastPathComponent) could not be reattached because the original attachment was removed."
            return false
        }
        let token = UUID()
        let previousError = error
        reattachments[id] = token
        loadingAttachmentCount += 1
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            loadingAttachmentCount -= 1
            if reattachments[id] == token { reattachments[id] = nil }
        }
        do {
            let reading = Task.detached { try Self.importFile(url, allowingLocalPaths: false) }
            let imported = try await withTaskCancellationHandler {
                try await reading.value
            } onCancel: {
                reading.cancel()
            }
            try Task.checkCancellation()
            guard case .attachment(var image) = imported else { throw AttachmentError.unsupported }
            guard isReadable(image) else { throw AttachmentError.unreadable }
            image.id = id
            let prepared = image.isVideo ? image : try await prepareImage(image)
            try Task.checkCancellation()
            guard reattachments[id] == token, attachments.contains(original) else { return false }
            replacePrepared(prepared, original: original)
            if !hasUnreadableAttachment, error == previousError, fileURL == nil || isSavedLocally { error = nil }
            return true
        } catch {
            guard reattachments[id] == token, attachments.contains(original) else { return false }
            self.error = error is CancellationError
                ? "Reattaching \(url.lastPathComponent) was cancelled."
                : Self.failure(error, name: url.lastPathComponent)
            return false
        }
    }

    public func append(_ image: ComposerAttachment) {
        if image.isVideo {
            guard image.data.count <= ComposerAttachment.maximumVideoBytes else {
                error = AttachmentError.videoTooLarge.message(named: image.name)
                return
            }
            appendPrepared(image)
            return
        }
        guard imageIsReadable(image.data) else {
            error = "\(image.name) cannot be decoded as an image. Attach a readable image file."
            return
        }
        if let prepared = ComposerImageEncoding.passthrough(image) {
            appendPrepared(prepared)
        } else {
            changed()
            normalize(image, replacingSavedImage: false)
        }
    }

    private func appendPrepared(_ image: ComposerAttachment) {
        attachments.append(image)
        changed()
    }

    /// Only looks up a completed thumbnail, rejecting retained results after preparation failure.
    /// Decoding belongs in `loadThumbnail(for:)`.
    public func thumbnail(for image: ComposerAttachment, retaining loaded: CGImage? = nil) -> CGImage? {
        failedAttachmentIDs.contains(image.id) ? nil : ComposerThumbnails.image(for: image) ?? loaded
    }

    public func loadThumbnail(for image: ComposerAttachment) async -> CGImage? {
        guard !Task.isCancelled, !failedAttachmentIDs.contains(image.id) else { return nil }
        let thumbnail = await ComposerThumbnails.load(for: image, decode: thumbnailDecoder, rasterize: rasterizeImage)
        return Task.isCancelled || failedAttachmentIDs.contains(image.id) ? nil : thumbnail
    }

    private func normalizeUnsentImages() {
        guard !restoring else { return }
        for image in attachments where !image.isVideo && imageIsReadable(image.data) {
            if let prepared = ComposerImageEncoding.passthrough(image) {
                if prepared != image { replacePrepared(prepared, original: image) }
            } else {
                normalize(image, replacingSavedImage: true)
            }
        }
    }

    private func normalize(_ image: ComposerAttachment, replacingSavedImage: Bool) {
        loadingAttachmentCount += 1
        Task {
            defer { loadingAttachmentCount -= 1 }
            do {
                let prepared = try await prepareImage(image)
                if replacingSavedImage { replacePrepared(prepared, original: image) }
                else { appendPrepared(prepared) }
            } catch {
                if replacingSavedImage {
                    guard attachments.contains(image) else { return }
                    failedAttachmentIDs.insert(image.id)
                }
                self.error = "\(image.name): \(error.localizedDescription)"
            }
        }
    }

    private func prepareImage(_ image: ComposerAttachment) async throws -> ComposerAttachment {
        let rasterize = rasterizeImage
        let preparing = Task.detached {
            try Task.checkCancellation()
            if let prepared = ComposerImageEncoding.passthrough(image) {
                try Task.checkCancellation()
                return prepared
            }
            let fallback: CGImage?
            if ComposerImageEncoding.needsNativeRasterization(image.data) {
                fallback = await rasterize?(image.data, ComposerImageEncoding.maximumDimension)
            } else {
                fallback = nil
            }
            try Task.checkCancellation()
            let prepared = try ComposerImageEncoding.normalize(image, fallback: fallback)
            try Task.checkCancellation()
            return prepared
        }
        return try await withTaskCancellationHandler {
            try await preparing.value
        } onCancel: {
            preparing.cancel()
        }
    }

    private func replacePrepared(_ image: ComposerAttachment, original: ComposerAttachment) {
        guard let index = attachments.firstIndex(of: original) else { return }
        if image.data != original.data {
            changedAttachmentIDs.insert(image.id)
            ComposerThumbnails.remove(id: original.id)
        }
        attachments[index] = image
        failedAttachmentIDs.remove(image.id)
        changed()
    }

    public func attachFiles(_ urls: [URL]) {
        attachFiles(urls, allowingLocalPaths: false)
    }

    /// Holds Send while `load` brings in attachments the draft doesn't read itself, like photos still
    /// arriving from the phone's picker, so no composer sharing the draft sends without them.
    public func loadingAttachments(_ load: () async -> Void) async {
        loadingAttachmentCount += 1
        defer { loadingAttachmentCount -= 1 }
        await load()
    }

    public func attachFiles(_ urls: [URL], allowingLocalPaths: Bool) {
        guard !urls.isEmpty else { return }
        loadingAttachmentCount += 1
        Task {
            var failures: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                do {
                    let imported = try await Task.detached {
                        try Self.importFile(url, allowingLocalPaths: allowingLocalPaths)
                    }.value
                    switch imported {
                    case .attachment(let image): append(image)
                    case .path(let path): text = Self.joined(text, path)
                    }
                } catch {
                    failures.append(Self.failure(error, name: url.lastPathComponent))
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            loadingAttachmentCount -= 1
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        }
    }

    @discardableResult
    public func attachProvider(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            loadingAttachmentCount += 1
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                Task { @MainActor in
                    if let url { self.attachFiles([url]) }
                    else {
                        self.error = "This file could not be opened: \(error?.localizedDescription ?? "The dropped file has no readable URL.")"
                    }
                    self.loadingAttachmentCount -= 1
                }
            }
            return true
        }
        guard let identifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true || UTType($0)?.conforms(to: .movie) == true
        }), let type = UTType(identifier) else {
            error = "Drop an image or video to attach it to this message."
            return false
        }
        if type.conforms(to: .movie) {
            loadingAttachmentCount += 1
            // The file is only there until the handler returns, so it's read, within the limit, inside.
            let suggestedName = provider.suggestedName
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
                let name = suggestedName ?? url?.lastPathComponent ?? "Dropped video"
                let read = Result { () throws -> ComposerAttachment in
                    guard let url else { throw error ?? AttachmentError.unreadable }
                    return try Self.video(at: url, named: name, advertised: type)
                }
                Task { @MainActor in
                    switch read {
                    case .success(let video): self.append(video)
                    case .failure(let error): self.error = Self.failure(error, name: name)
                    }
                    self.loadingAttachmentCount -= 1
                }
            }
            return true
        }
        guard let mimeType = type.preferredMIMEType else {
            error = "Drop an image or video to attach it to this message."
            return false
        }
        loadingAttachmentCount += 1
        let name = provider.suggestedName ?? "Dropped image"
        provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
            Task { @MainActor in
                if let data {
                    self.append(.init(name: name, mimeType: mimeType, data: data))
                } else {
                    self.error = "The dropped image could not be read: \(error?.localizedDescription ?? "No image data was provided.")"
                }
                self.loadingAttachmentCount -= 1
            }
        }
        return true
    }

    public func clear(ifUnchanged revision: UUID) {
        guard self.revision == revision else { return }
        for image in attachments { ComposerThumbnails.remove(id: image.id) }
        restoring = true
        text = ""
        attachments = []
        failedAttachmentIDs = []
        self.revision = UUID()
        restoring = false
        save()
    }

    private func changed() {
        revision = UUID()
        save()
    }

    public func append(contentsOf other: ComposerDraft) {
        guard other !== self else { return }
        text = Self.joined(text, other.text)
        for image in other.attachments {
            var copy = image
            copy.id = UUID()
            if isReadable(copy) { append(copy) }
            else { attachments.append(copy) }
        }
        if !other.attachments.isEmpty {
            changed()
        }
        if let error = other.error { self.error = error }
        save()
    }

    @MainActor
    private enum ComposerThumbnails {
        private final class Entry {
            let image: CGImage?
            init(_ image: CGImage?) { self.image = image }
        }

        private final class Pending {
            let task: Task<CGImage?, Never>
            var cancelled = false
            init(task: Task<CGImage?, Never>) { self.task = task }
        }

        private static var pending: [UUID: Pending] = [:]

        private static let cache: NSCache<NSUUID, Entry> = {
            let cache = NSCache<NSUUID, Entry>()
            cache.countLimit = 128
            cache.totalCostLimit = 16 * 1024 * 1024
            return cache
        }()

        static func image(for image: ComposerAttachment) -> CGImage? {
            cache.object(forKey: image.id as NSUUID)?.image
        }

        static func load(for image: ComposerAttachment, decode: @escaping @Sendable (Data, Int) async -> CGImage?,
                         rasterize: (@Sendable (Data, Int) async -> CGImage?)?) async -> CGImage? {
            let key = image.id as NSUUID
            if let cached = cache.object(forKey: key) { return cached.image }
            let work: Pending
            if let existing = pending[image.id] {
                work = existing
            } else {
                work = Pending(task: Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { return nil }
                    let bound = ComposerImageEncoding.thumbnailDimension
                    let thumbnail: CGImage?
                    if image.isVideo {
                        thumbnail = await image.firstFrame()
                    } else if let decoded = await decode(image.data, bound) {
                        thumbnail = decoded
                    } else {
                        thumbnail = await rasterize?(image.data, bound)
                    }
                    return Task.isCancelled ? nil : thumbnail
                })
                pending[image.id] = work
            }
            let thumbnail = await work.task.value
            guard !work.cancelled else { return nil }
            if pending[image.id] === work {
                pending[image.id] = nil
                cache.setObject(Entry(thumbnail), forKey: key,
                                cost: thumbnail.map { $0.bytesPerRow * $0.height } ?? 0)
            }
            return Task.isCancelled ? nil : thumbnail
        }

        static func remove(id: UUID) {
            if let work = pending.removeValue(forKey: id) {
                work.cancelled = true
                work.task.cancel()
            }
            cache.removeObject(forKey: id as NSUUID)
        }
    }

    public func retrySave() {
        error = nil
        save()
    }

    /// Writes every draft's typing at once and waits for every write, for an app that's quitting or
    /// leaving the foreground. It returns at once when nothing is waiting, and typing never calls it.
    public static func finishSaving() {
        for draft in pausing.values { draft.save() }
        Writer.queue.sync {}
    }

    /// Typing saves once its pause ends, so each key changes only memory.
    private func saveAfterPause() {
        isNew = false
        guard !restoring, writer != nil, pause == nil else { return }
        isSaving = true
        Self.pausing[ObjectIdentifier(self)] = self
        pause = Task {
            try? await Task.sleep(for: Self.savePause)
            if !Task.isCancelled { save() }
        }
    }

    /// Writes at once, ending typing's pause, as a send's clear, an attachment and a retry do.
    private func save() {
        isNew = false
        pause?.cancel()
        pause = nil
        Self.pausing[ObjectIdentifier(self)] = nil
        guard !restoring, let writer else { return }
        saveGeneration += 1
        if !isSaving { isSaving = true }
        let snapshot = Snapshot(generation: saveGeneration, text: text, attachments: attachments,
                                changedAttachmentIDs: changedAttachmentIDs)
        changedAttachmentIDs = []
        writer.save(snapshot) { [weak self] generation, failure in
            // The main queue keeps the writer's order, so an older result never lands after a newer one.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.saved(generation: generation, failure: failure) }
            }
        }
    }

    private func saved(generation: Int, failure: String?) {
        let isNewest = generation == saveGeneration
        if let failure {
            isSavedLocally = false
            error = "This draft could not be saved locally: \(failure)"
        } else if isNewest, !isSavedLocally {
            isSavedLocally = true
        }
        if isNewest, pause == nil { isSaving = false }
    }

    private struct Snapshot: Sendable {
        var generation: Int
        var text: String
        var attachments: [ComposerAttachment]
        /// Images whose bytes changed since they were last written, so a file of the same ID is stale.
        var changedAttachmentIDs: Set<UUID>

        /// `written` is the attachments the last write left on disk. When they're unchanged, only the
        /// text is written, since the folders exist and every image file is current.
        func write(to fileURL: URL, written: Set<UUID>?) throws {
            let files = FileManager.default
            let imagesURL = fileURL.deletingPathExtension()
            let imagesChanged = written != Set(attachments.map(\.id)) || !changedAttachmentIDs.isEmpty
            if imagesChanged {
                try files.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createDirectory(at: imagesURL, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700])
                for image in attachments where !image.data.isEmpty {
                    let imageURL = imagesURL.appendingPathComponent(image.id.uuidString)
                    if changedAttachmentIDs.contains(image.id) || !files.fileExists(atPath: imageURL.path) {
                        try image.data.write(to: imageURL, options: .atomic)
                        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: imageURL.path)
                    }
                }
            }
            let metadata = attachments.map { SavedImage(id: $0.id, name: $0.name, mimeType: $0.mimeType) }
            let encoded = try JSONEncoder().encode(Saved(text: text, images: metadata))
            try encoded.write(to: fileURL, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            guard imagesChanged else { return }
            let retained = Set(attachments.map { $0.id.uuidString })
            for url in try files.contentsOfDirectory(at: imagesURL, includingPropertiesForKeys: nil)
                where !retained.contains(url.lastPathComponent) {
                try files.removeItem(at: url)
            }
        }
    }

    /// Writes drafts off the main actor, one at a time across every draft and in the order they
    /// were saved. A draft keeps at most one save waiting behind its running write, and a newer save
    /// replaces it, so a burst of keys costs one more write.
    private final class Writer: Sendable {
        private struct Pending {
            var waiting: Snapshot?
            /// Images from a failed write, which the next write must still save.
            var unwritten: Set<UUID> = []
            /// The attachments the last write left on disk, or nil after a failure.
            var written: Set<UUID>?
        }

        static let queue = DispatchQueue(label: "dev.toybox.composer-drafts", qos: .userInitiated)
        private let fileURL: URL
        private let pending = Mutex(Pending())

        init(fileURL: URL) {
            self.fileURL = fileURL
        }

        func save(_ snapshot: Snapshot, finished: @escaping @Sendable (Int, String?) -> Void) {
            let isScheduled = pending.withLock { pending in
                var snapshot = snapshot
                snapshot.changedAttachmentIDs.formUnion(pending.unwritten)
                pending.unwritten = []
                let replaced = pending.waiting
                if let replaced { snapshot.changedAttachmentIDs.formUnion(replaced.changedAttachmentIDs) }
                pending.waiting = snapshot
                return replaced != nil
            }
            guard !isScheduled else { return }
            Self.queue.async { self.writeWaiting(finished: finished) }
        }

        private func writeWaiting(finished: @Sendable (Int, String?) -> Void) {
            guard let (snapshot, written) = pending.withLock({ pending in
                defer { pending.waiting = nil }
                return pending.waiting.map { ($0, pending.written) }
            }) else { return }
            do {
                try snapshot.write(to: fileURL, written: written)
                pending.withLock { $0.written = Set(snapshot.attachments.map(\.id)) }
                finished(snapshot.generation, nil)
            } catch {
                pending.withLock { pending in
                    pending.written = nil
                    if pending.waiting == nil { pending.unwritten.formUnion(snapshot.changedAttachmentIDs) }
                    else { pending.waiting?.changedAttachmentIDs.formUnion(snapshot.changedAttachmentIDs) }
                }
                finished(snapshot.generation, error.localizedDescription)
            }
        }
    }

    private enum ImportedFile: Sendable {
        case attachment(ComposerAttachment)
        case path(String)
    }

    private nonisolated static func importFile(_ url: URL, allowingLocalPaths: Bool) throws -> ImportedFile {
        try Task.checkCancellation()
        guard url.isFileURL else { throw AttachmentError.unsupported }
        let resource = try url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        guard resource.isRegularFile == true else { throw AttachmentError.unsupported }
        let imported: ImportedFile
        if let type = resource.contentType, type.conforms(to: .image), let mime = type.preferredMIMEType {
            imported = .attachment(ComposerAttachment(name: url.lastPathComponent, mimeType: mime,
                                                     data: try Data(contentsOf: url)))
        } else if ComposerAttachment.videoMIMEType(for: resource.contentType) != nil {
            do {
                imported = .attachment(try video(at: url, advertised: resource.contentType))
            } catch AttachmentError.videoTooLarge where allowingLocalPaths {
                // On the Mac it runs on, a path still reaches a video too large to send.
                imported = .path(url.path)
            }
        } else {
            guard allowingLocalPaths else { throw AttachmentError.unsupported }
            imported = .path(url.path)
        }
        try Task.checkCancellation()
        return imported
    }

    /// A video handed over as a file, typed by what its sender advertised, or by the file itself
    /// when that's only `public.movie`. Its size is checked before reading, so a long recording is
    /// refused without loading it, and again after, since a URL can keep a size it read earlier.
    public nonisolated static func video(at url: URL, named name: String? = nil,
                                         advertised type: UTType? = nil) throws -> ComposerAttachment {
        guard let mimeType = ComposerAttachment.videoMIMEType(for: type, url: url) else {
            throw AttachmentError.unsupported
        }
        let limit = ComposerAttachment.maximumVideoBytes
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw AttachmentError.videoTooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw AttachmentError.videoTooLarge }
        return ComposerAttachment(name: name ?? url.lastPathComponent, mimeType: mimeType, data: data)
    }

    /// One line naming the file that couldn't be attached, and why.
    public nonisolated static func failure(_ error: any Error, name: String) -> String {
        (error as? AttachmentError)?.message(named: name) ?? "\(name): \(error.localizedDescription)"
    }

    private enum AttachmentError: Error {
        case unsupported, unreadable, videoTooLarge

        func message(named name: String) -> String {
            switch self {
            case .unsupported: "\(name): Only images and videos can be attached."
            case .unreadable: "\(name) cannot be read. Attach a readable image or video."
            case .videoTooLarge:
                "\(name) is over \(ComposerAttachment.maximumVideoBytes / 1_000_000) MB, so it wasn't attached."
            }
        }
    }
}
