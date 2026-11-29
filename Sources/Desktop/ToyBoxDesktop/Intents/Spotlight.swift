import AppIntents
import AppKit
import CoreSpotlight
import OSLog
import SwiftUI

/// Keeps one kind of entity in Spotlight in step with the servers saved in Settings, one batch at a
/// time. Each kind gives its entries from the app's catalogs and the entity Spotlight shows for one.
@MainActor
final class Spotlight<Entry: Identifiable & Equatable, Entity: IndexedEntity> where Entry.ID == String, Entity.ID == String {
    /// What Spotlight holds, by ID.
    typealias Indexed = [String: Entry]

    /// The changes that bring Spotlight to a catalog, applied in this order.
    struct Plan: Equatable {
        var removesAll = false
        var removes: [String] = []
        var indexes: [Entry] = []

        var isEmpty: Bool { !removesAll && removes.isEmpty && indexes.isEmpty }
    }

    /// Spotlight's index for the app, or a fake in tests.
    struct Index: Sendable {
        var add: @Sendable ([Entity]) async throws -> Void
        var remove: @Sendable ([String]) async throws -> Void
        var removeAll: @Sendable () async throws -> Void

        static var spotlight: Index {
            Index(add: { try await CSSearchableIndex.default().indexAppEntities($0) },
                  remove: { try await CSSearchableIndex.default().deleteAppEntities(identifiedBy: $0, ofType: Entity.self) },
                  removeAll: { try await CSSearchableIndex.default().deleteAppEntities(ofType: Entity.self) })
        }
    }

    let entity: @MainActor (Entry) async -> Entity
    private let index: Index
    private let entries: @MainActor (AppModel) -> [Entry]?
    private let logger = Logger(subsystem: "dev.toybox.desktop", category: "Spotlight")
    /// What the last write left, nil until the app replaces whatever an earlier launch left, or
    /// after Spotlight fails.
    private(set) var indexed: Indexed?
    private var latest: [Entry]?
    private var tail: Task<Void, Never>?

    init(index: Index, entries: @escaping @MainActor (AppModel) -> [Entry]?,
         entity: @escaping @MainActor (Entry) async -> Entity) {
        self.index = index
        self.entries = entries
        self.entity = entity
    }

    /// Follows the app's servers and catalogs for as long as the app runs.
    func observe(_ model: AppModel) {
        let latest = withObservationTracking { entries(model) } onChange: { [weak self] in
            Task { @MainActor in self?.observe(model) }
        }
        update(latest)
    }

    /// Brings Spotlight to the entries, nil until a server's catalog has loaded and every other
    /// has loaded or failed.
    func update(_ entries: [Entry]?) {
        latest = entries
        enqueue { Self.plan(from: $0, to: entries) }
    }

    /// Replaces everything Spotlight holds with the latest entries, or only the named ones.
    func reindex(_ ids: [String]? = nil) async {
        let latest = latest
        enqueue { indexed in
            guard let ids, let indexed else { return Self.plan(from: nil, to: latest) }
            return (Plan(removes: ids.filter { indexed[$0] == nil }, indexes: ids.compactMap { indexed[$0] }), indexed)
        }
        await settle()
    }

    /// Waits for every change so far to reach Spotlight.
    func settle() async {
        await tail?.value
    }

    static func plan(from indexed: Indexed?, to all: [Entry]?) -> (plan: Plan, indexed: Indexed?) {
        // An earlier launch's entities stay until the catalogs arrive, and what's indexed stays
        // while a server you add loads.
        guard let all else { return (Plan(), indexed) }
        var seen: Set<String> = []
        let entries = all.filter { seen.insert($0.id).inserted }
        let next = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        guard let indexed else { return (Plan(removesAll: true, indexes: entries), next) }
        return (Plan(removes: indexed.keys.filter { next[$0] == nil }.sorted(),
                     indexes: entries.filter { indexed[$0.id] != $0 }),
                next)
    }

    /// Plans each change against the last write, once the one before it lands.
    private func enqueue(_ plan: @escaping @MainActor (Indexed?) -> (plan: Plan, indexed: Indexed?)) {
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let (plan, next) = plan(indexed)
            var entities: [Entity] = []
            for entry in plan.indexes { entities.append(await entity(entry)) }
            do {
                if plan.removesAll { try await index.removeAll() }
                if !plan.removes.isEmpty { try await index.remove(plan.removes) }
                if !entities.isEmpty { try await index.add(entities) }
                indexed = next
            } catch {
                // What Spotlight holds is unknown now, so the next change replaces all of it.
                indexed = nil
                logger.error("Could not update \(String(describing: Entity.self), privacy: .public) in Spotlight: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A 64pt view as Spotlight's PNG thumbnail.
    static func thumbnail(_ view: some View) -> Data? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
