import Accessibility
import ToyBoxKit
import Foundation
import Observation

// What the cards share, the talk card and the inbox's cards, so they move, sit and settle alike.

/// A card's beats, which the app animates. A talk card that closes without sending plays `open` in
/// reverse, and an inbox card lowered without sending lands in `sent`'s.
public enum CardMotion: Sendable {
    case open, sent, settle

    /// Tells VoiceOver a card sent, ahead of whatever speech its close brings.
    @MainActor public static func announce(_ announcement: String) {
        var announcement = AttributedString(announcement)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }
}

/// Where an open card sits over the list: on its row, growing down until its bottom meets the
/// room's, then holding that bottom and growing up, never past the room's top.
package struct CardPlacement: Equatable, Sendable {
    /// The card's row, in the list's space.
    package var row: CGRect
    /// The part of the list's visible area the card keeps inside.
    package var room: CGRect

    package init(row: CGRect, room: CGRect) {
        self.row = row
        self.room = room
    }

    /// The card's top when it's `height` tall.
    package func top(height: CGFloat) -> CGFloat {
        row.minY - max(0, min(row.minY + height - room.maxY, row.minY - room.minY))
    }
}

/// The done check a list row wears once its card sends: through the card's shrink and two seconds
/// more, then it settles back to the channel's mark. The list owns one, and each row's check settles
/// on its own. The talk card plays its beats through its motion.
@MainActor @Observable
public final class CardChecks {
    public enum Check: Equatable, Sendable {
        /// The card has shrunk back into its row, which wears the check.
        case sent
        /// The check swaps back to the channel's mark.
        case settling
    }

    /// The rows wearing a check, by channel on its server.
    package private(set) var rows: [ChannelTarget: Check] = [:]
    @ObservationIgnored private var settles: [ChannelTarget: Task<Void, Never>] = [:]
    @ObservationIgnored private let play: @MainActor (CardMotion, () -> Void, @escaping @MainActor () -> Void) -> Void
    /// Waits while a beat's motion plays, before the next beat.
    @ObservationIgnored package let pause: @MainActor (Duration) async -> Void

    /// - Parameters:
    ///   - animate: Applies one beat's change in that beat's motion, and calls back once it has played.
    ///   - pause: Waits a set time, as a check holds before it settles.
    public init(animate: @escaping @MainActor (CardMotion, () -> Void, _ completion: @escaping @MainActor () -> Void) -> Void,
                 pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.play = animate
        self.pause = pause
    }

    public subscript(target: ChannelTarget) -> Check? { rows[target] }

    /// Applies one beat's change in that beat's motion, calling `completion` once the motion has played.
    package func animate(_ motion: CardMotion, _ change: () -> Void,
                         completion: @escaping @MainActor () -> Void = {}) {
        play(motion, change, completion)
    }

    /// Puts the check on the row as its card starts closing, and settles it `hold` later, about two
    /// seconds after the card lands.
    package func sent(_ target: ChannelTarget, settlingAfter hold: Duration = .seconds(2.35)) {
        settles[target]?.cancel()
        rows[target] = .sent
        settles[target] = Task { [weak self] in
            await self?.pause(hold)
            guard let self, !Task.isCancelled else { return }
            animate(.settle) { rows[target] = .settling }
            await pause(.seconds(0.45))
            guard !Task.isCancelled else { return }
            rows[target] = nil
            settles[target] = nil
        }
    }

    /// Takes the check off the row at once, as when a new card replaces it.
    package func clear(_ target: ChannelTarget) {
        settles.removeValue(forKey: target)?.cancel()
        rows[target] = nil
    }
}
