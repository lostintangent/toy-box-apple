import CoreGraphics
import Foundation
import ToyBoxKit
import TranscriptKit

/// One row of a transcript list: a message, a system group, a divider, a message on its way, or
/// the paging row above them. Each row owns the gap below it, so a row only ever changes at its
/// bottom, and dividers are rows of their own, so New moving is one row leaving and another arriving.
public struct TranscriptListRow: Equatable, Identifiable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Load Older's progress or its Retry.
        case olderHistory
        /// The rule above an item or a message on its way, where a day and New share one line.
        case divider(TranscriptDivider)
        case item(TranscriptItem)
        /// A message the outbox is sending, by its id.
        case sending(UUID)
        /// What a channel with nothing to show lands on.
        case empty
    }

    public static let olderHistoryID = "list-paging"
    public static let emptyID = "list-empty"

    public let id: String
    public let content: Content
    public private(set) var gapBelow: CGFloat = 0

    /// Whether the reader can be on this row. A target may still name any row, like New's divider.
    public var holdsPlace: Bool {
        switch content {
        case .item, .sending: true
        case .olderHistory, .divider, .empty: false
        }
    }

    /// The height the list assumes until the row measures.
    public var estimatedHeight: CGFloat {
        let height: CGFloat = switch content {
        case .olderHistory: 44
        case .divider: 36
        case .item, .sending: 120
        case .empty: 0
        }
        return height + gapBelow
    }

    public var transcriptItem: Transcript<String>.Item {
        .init(id: id, estimatedHeight: estimatedHeight, holdsPlace: holdsPlace)
    }

    /// The list's rows, top to bottom. `sending` pairs each message on its way with the divider it
    /// will have once it's sent. A message keeps one row from Send through its echo, under the id the
    /// server confirms it with, so it's never one row leaving and another arriving.
    public static func rows(_ items: [TranscriptItem], sending: [(id: UUID, divider: TranscriptDivider?)],
                            showsOlderHistory: Bool) -> [TranscriptListRow] {
        var rows: [TranscriptListRow] = []
        rows.reserveCapacity(items.count + sending.count + 2)
        func add(_ id: String, _ content: Content, gapAbove: CGFloat, divider: TranscriptDivider?) {
            if let divider {
                add("divider-\(id)", .divider(divider), gapAbove: gapAbove, divider: nil)
                add(id, content, gapAbove: TranscriptSpacing.divider, divider: nil)
                return
            }
            if !rows.isEmpty { rows[rows.count - 1].gapBelow = gapAbove }
            rows.append(TranscriptListRow(id: id, content: content))
        }
        if showsOlderHistory { add(olderHistoryID, .olderHistory, gapAbove: 0, divider: nil) }
        for item in items {
            add(item.id, .item(item), gapAbove: item.spacing, divider: item.divider)
        }
        let shown = Set(items.map(\.id))
        for (index, message) in sending.enumerated() where !shown.contains(message.id.uuidString) {
            let gap = items.isEmpty && index == 0 ? 0 : TranscriptSpacing.above(message.divider)
            add(message.id.uuidString, .sending(message.id), gapAbove: gap, divider: message.divider)
        }
        if rows.isEmpty { add(emptyID, .empty, gapAbove: 0, divider: nil) }
        return rows
    }
}
