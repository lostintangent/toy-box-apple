import ToyBoxKit
import SwiftUI

/// Who a message will notify, in both apps' composers, Quick Send and the phone's share sheet.
public struct AudiencePill: View {
    let text: String
    let agents: [ChannelAgent]
    let acknowledgesRequest: Bool
    /// When false, only the avatars or the orange warning show. The full label stays in
    /// accessibility and the context menu.
    let showsLabel: Bool
    /// When false, the pill has no capsule or side inset, as in Quick Send's controls.
    let hasBackground: Bool

    /// `agents` starts with the channel's lead.
    public init(
        text: String,
        agents: [ChannelAgent],
        acknowledgesRequest: Bool,
        showsLabel: Bool = true,
        hasBackground: Bool = true
    ) {
        self.text = text
        self.agents = agents
        self.acknowledgesRequest = acknowledgesRequest
        self.showsLabel = showsLabel
        self.hasBackground = hasBackground
    }

    public var body: some View {
        if let lead = agents.first {
            let recipients = AgentMentions(parsing: text).audience(
                sender: .user, lead: lead, members: Array(agents.dropFirst()),
                acknowledgedRequest: acknowledgesRequest
            )
            let names = recipients.map(\.name).joined(separator: ", ")
            let label = recipients.isEmpty ? "No one will be notified"
                : "To \(AgentMentions.audienceLabel(for: recipients, reachableCount: agents.count))"
            Group {
                if showsLabel {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            avatars(recipients)
                            Text(label).lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        HStack(spacing: 4) {
                            avatars(Array(recipients.prefix(1)))
                            Text(recipients.isEmpty ? "No recipients" : "\(recipients.count)")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                } else {
                    HStack(spacing: 4) {
                        avatars(recipients)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            // The Mac's takes its row's 12-point type.
            #if !os(macOS)
            .font(.caption)
            #endif
            .padding(.horizontal, hasBackground ? 7 : 0)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
            .background(fill(warns: recipients.isEmpty), in: Capsule())
            .foregroundStyle(recipients.isEmpty ? Color.primary : ChannelInk.secondary)
            #if os(macOS)
            .help(recipients.isEmpty ? label : "Notifies \(names)")
            #else
            .frame(minHeight: 44)
            .contextMenu {
                Text(recipients.isEmpty ? label : "Notifies \(names)")
            }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(recipients.isEmpty ? label : "To \(names)")
        }
    }

    private func fill(warns: Bool) -> AnyShapeStyle {
        guard hasBackground else { return AnyShapeStyle(.clear) }
        if warns { return AnyShapeStyle(Color.orange.opacity(0.1)) }
        #if os(macOS)
        return AnyShapeStyle(Color.secondary.opacity(0.08))
        #else
        return AnyShapeStyle(.fill.secondary)
        #endif
    }

    @ViewBuilder
    private func avatars(_ recipients: [ChannelAgent]) -> some View {
        if recipients.isEmpty {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else {
            ForEach(recipients.prefix(3)) { agent in AgentAvatarView(agent: agent, size: 16) }
        }
    }
}
