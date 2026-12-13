import SwiftUI

/// A row's unread count in the blue dot's place, such as "3": white semibold tabular digits on a
/// capsule. Plain blue holds white digits under 4.5:1, so the fill is darkened. On the accent
/// selection, where every custom color yields to white, it inverts.
public struct ChannelUnreadCount: View {
    let label: String
    let font: Font
    let height: CGFloat
    @Environment(\.backgroundProminence) private var prominence

    public static let fill = Color.blue.mix(with: .black, by: 0.15)

    /// Each app sets its own size: 11-point digits in 16 points on the Mac, `.footnote` in 20 on the phone.
    public init(_ label: String, font: Font, height: CGFloat) {
        self.label = label
        self.font = font
        self.height = height
    }

    public var body: some View {
        let emphasized = prominence == .increased
        Text(label)
            .font(font)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(emphasized ? Self.fill : .white)
            .padding(.horizontal, height * 0.3)
            .frame(minWidth: height, minHeight: height)
            .background(emphasized ? Color.white : Self.fill, in: Capsule())
    }
}
