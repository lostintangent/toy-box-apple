import ToyBoxKit
import SwiftUI

/// The shared agent avatar, matching the pane's `AgentAvatar`: the agent's 24-unit vector mark
/// stroked at 64% on its color, an initial when it has no profile, or a removed-agent symbol.
/// Profile colors fill with their soft top-light gradient so avatars read as slightly raised. It has
/// no shadow, which smears stacks, and the stroke never thickens at small sizes, or dense marks fill in.
public struct AgentAvatarView: View {
    public let agent: ChannelAgent
    public var size: CGFloat

    public init(agent: ChannelAgent, size: CGFloat = 32) {
        self.agent = agent
        self.size = size
    }

    public var body: some View {
        ZStack {
            if agent.deleted == true {
                Circle().fill(.quaternary)
                Image(systemName: "person.crop.circle.badge.xmark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.6, height: size * 0.6)
                    .foregroundStyle(.secondary)
            } else if let face = agent.avatar.flatMap({ AvatarFace($0, size: size) }) {
                face
            } else {
                Circle().fill(Color.cyan.opacity(0.15))
                Text(agent.name.prefix(1).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A profile's mark on its color, filling the shape its caller clips it to. Members and channels
/// draw their marks with it.
struct AvatarFace: View {
    private let fill: Color
    private let mark: Path
    private let ink: Color
    private let size: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    /// Nil when the avatar's color or mark doesn't parse.
    init?(_ avatar: AgentAvatar, size: CGFloat) {
        guard let fill = Color(hex: avatar.color), let mark = try? SVGPath.parse(avatar.mark),
              let ink = avatar.resolvedInk.flatMap({ Color(hex: $0) }) else { return nil }
        (self.fill, self.mark, self.ink, self.size) = (fill, mark, ink, size)
    }

    var body: some View {
        ZStack {
            if contrast == .increased {
                Rectangle().fill(fill)
            } else {
                Rectangle().fill(fill.gradient)
            }
            AvatarMark(path: mark)
                .stroke(ink, style: StrokeStyle(lineWidth: 2.25 * size * 0.64 / 24, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.64, height: size * 0.64)
        }
    }
}

/// Scales a 24 x 24 viewBox path into the frame it is drawn in.
private struct AvatarMark: Shape {
    let path: Path

    func path(in rect: CGRect) -> Path {
        path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
            .translatedBy(x: rect.minX * 24 / rect.width, y: rect.minY * 24 / rect.height))
    }
}

extension Color {
    /// Parses `#rgb` or `#rrggbb` agent colors.
    public init?(hex: String) {
        var digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
