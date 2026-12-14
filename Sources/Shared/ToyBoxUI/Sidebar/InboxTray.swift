import SwiftUI
import ToyBoxKit

/// The Inbox's tray, wearing its summary's mark with the margin the system's badged symbols clear
/// around theirs. The mark overflows the tray's frame, so the tray never moves as it comes and goes.
public struct InboxTray: View {
    let attention: Channel.Attention?

    public init(attention: Channel.Attention?) {
        self.attention = attention
    }

    /// What VoiceOver and the help tag say, since the mark is only drawn.
    public var label: String {
        switch attention {
        case .waiting: "Inbox, needs you"
        case .unread: "Inbox, unread"
        case .finished, nil: "Inbox"
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        let badge = attention.flatMap(Badge.init)
        Image(systemName: "tray")
            .mask {
                GeometryReader { proxy in
                    let unit = proxy.size.width / 24
                    ZStack {
                        Rectangle()
                        if let attention, let badge {
                            ForEach(0..<17, id: \.self) { step in
                                let angle = CGFloat(step) * .pi / 8
                                let reach = step == 16 ? 0 : Badge.margin * unit
                                mark(attention, badge, unit: unit)
                                    .offset(x: cos(angle) * reach, y: sin(angle) * reach)
                            }
                            .blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
                }
            }
            .overlay {
                if let attention, let badge {
                    GeometryReader { proxy in
                        mark(attention, badge, unit: proxy.size.width / 24)
                            .foregroundStyle(attention.color(in: colorScheme))
                    }
                }
            }
    }

    private func mark(_ attention: Channel.Attention, _ badge: Badge, unit: CGFloat) -> some View {
        Image(systemName: attention.symbol)
            .font(.system(size: badge.pointSize * unit))
            .position(x: badge.center.x * unit, y: badge.center.y * unit)
    }

    /// Where a mark sits on a 24-point-wide tray, sized like the system's `tray.badge`.
    private struct Badge {
        static let margin: CGFloat = 1.75
        let pointSize: CGFloat
        let center: CGPoint

        init?(_ attention: Channel.Attention) {
            switch attention {
            case .unread: (pointSize, center) = (6, CGPoint(x: 17, y: 2.8))
            case .waiting: (pointSize, center) = (9.5, CGPoint(x: 20, y: 2.5))
            case .finished: return nil
            }
        }
    }
}
