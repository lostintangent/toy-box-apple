import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

struct ChannelSidebarRow: View {
    let channel: Channel
    let agents: [ChannelAgent]
    let working: [ChannelAgent]
    let attention: Channel.Attention?
    let now: Date
    /// The channel's server, which an image avatar loads from.
    var api: ChannelAPI? = nil
    /// Only a collapsed split view draws the chevron. The scene decides, because UIKit gives the
    /// expanded sidebar column a compact width of its own.
    var isCollapsed = false
    /// The swipe-to-talk recorder, only while it's on this row.
    var talk: TalkRecorder? = nil
    /// The done check the avatar wears once the row's card sends.
    var check: CardChecks.Check? = nil
    /// How far the time steps in while the check shows, to where the card's content ended.
    var cardInset: CGFloat = 0
    /// Opens the channel from the time and chevron, on a row whose tap opens its inbox card, so the
    /// chevron means the same on every row.
    var openChannel: (() -> Void)? = nil
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewState private var activityWidth: CGFloat = 0

    /// Apple's smallest tap target.
    private static let minimumTarget: CGFloat = 44

    var body: some View {
        HStack(spacing: 12) {
            // The avatar keeps its own colors on the accent selection, as on the Mac.
            ChannelMark(channel.avatar, api: api, size: 28)
                .inboxCheck(check)
                .talkSlot(.mark, talk)
            VStack(alignment: .leading, spacing: 8) {
                heading
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            detail(yields: true)
                            if !working.isEmpty {
                                AgentAvatarStack(agents: working, size: Self.faceSize, limit: 3)
                            }
                            attentionMark.talkSlot(.trailing, talk)
                        }
                    } else {
                        // Line 2 keeps the faces' height whatever it shows, so the name and time
                        // never move.
                        secondLine.frame(minHeight: hasSecondLine ? Self.faceSize : nil)
                    }
                }
                .talkSlot(.line, talk)
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 72)
        // The time ends the row, so its target runs the row's full height there.
        .overlay(alignment: .trailing) {
            if let openChannel, !dynamicTypeSize.isAccessibilitySize {
                OpenChannelTarget(action: openChannel).frame(width: max(Self.minimumTarget, activityWidth))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(channel.name)
        .accessibilityActions {
            if let openChannel { Button("Open Channel", action: openChannel) }
        }
        .talkValue(talk, details: accessibilityDetails)
    }

    @ViewBuilder private var heading: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                title
                activity
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title.lineLimit(1).truncationMode(.tail)
                activity
            }
        }
    }

    private var activity: some View {
        Activity(channel: channel, now: now, isCollapsed: isCollapsed, talk: talk)
            // The card's time sat in from the row's, so the landing row holds it there as the check shows.
            .padding(.trailing, check == .sent && talk == nil ? cardInset : 0)
            .animation(CardMotion.settle.animation, value: check)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { activityWidth = $0 }
            // Under the name at accessibility sizes, the time is its own target.
            .overlay {
                if let openChannel, dynamicTypeSize.isAccessibilitySize {
                    OpenChannelTarget(action: openChannel)
                        .frame(minWidth: Self.minimumTarget, minHeight: Self.minimumTarget)
                }
            }
    }

    private var title: some View {
        Text(channel.name)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let faceSize: CGFloat = 20

    /// Whether line 2 shows anything. A row with only its name centers it.
    private var hasSecondLine: Bool {
        channel.directory?.isEmpty == false || channel.purposePreview != nil || attention != nil || !working.isEmpty
    }

    private var secondLine: some View {
        let limits = AgentAvatarStack.faceLimits(for: working.count)
        return ViewThatFits(in: .horizontal) {
            ForEach(limits, id: \.self) { limit in
                secondLine(faceLimit: limit, detailYields: false)
            }
            secondLine(faceLimit: limits.last ?? 0, detailYields: true)
        }
    }

    private func secondLine(faceLimit: Int, detailYields: Bool) -> some View {
        HStack(spacing: 8) {
            detail(yields: detailYields)
            Spacer(minLength: 0)
            if faceLimit > 0 {
                AgentAvatarStack(agents: working, size: Self.faceSize, limit: faceLimit)
                    .fixedSize()
            }
            attentionMark.talkSlot(.trailing, talk).fixedSize()
        }
    }

    @ViewBuilder private func detail(yields: Bool) -> some View {
        if let path = channel.directory, !path.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "folder")
                Text(Channel.folderName(of: path))
            }
                .font(.footnote)
                .foregroundStyle(ChannelInk.secondary(for: prominence))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.middle)
                .fixedSize(horizontal: !yields, vertical: false)
                .layoutPriority(1)
        } else if let purpose = channel.purposePreview {
            Text(purpose)
                .font(.footnote)
                .foregroundStyle(ChannelInk.secondary(for: prominence))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .frame(minWidth: 0, idealWidth: yields ? nil : 60, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        }
    }

    private var attentionMark: some View {
        ChannelAttentionMark(attention, font: .footnote.weight(.semibold))
    }

    private var accessibilityDetails: String {
        var parts = [channel.group == .pinned ? "Pinned" : "", channel.directory ?? channel.purpose ?? ""]
        if attention == .unread || attention == .waiting, let inbox = channel.inboxSpoken {
            parts.append(inbox)
        } else if let attention {
            parts.append(attention.accessibilityLabel)
        }
        if !working.isEmpty { parts.append(working.map(\.name).formatted(.list(type: .and)) + " working") }
        parts.append("Team: " + agents.map(\.name).formatted(.list(type: .and)))
        if let date = try? Date(channel.updatedAt, strategy: .iso8601) {
            parts.append(ChannelActivityTime.accessibilityLabel(for: date, now: now))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

extension ChannelSidebarRow {
    /// The time and chevron's tap, which the row's own label speaks for.
    private struct OpenChannelTarget: View {
        let action: () -> Void

        var body: some View {
            Button(action: action) { Color.clear.contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
        }
    }

    /// A pinned channel's pin, then the row's last activity time, then the chevron when the split
    /// view is collapsed, where it pushes the channel. The talk card's time takes the time's place.
    struct Activity: View {
        let channel: Channel
        let now: Date
        var isCollapsed = false
        var talk: TalkRecorder? = nil
        @Environment(\.backgroundProminence) private var prominence

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if channel.group == .pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(ChannelInk.secondary(for: prominence))
                        .accessibilityHidden(true)
                }
                ZStack {
                    if let date = try? Date(channel.updatedAt, strategy: .iso8601) {
                        Text(ChannelActivityTime.label(for: date, now: now))
                            .font(.caption)
                            .foregroundStyle(ChannelInk.secondary(for: prominence))
                    }
                }
                .talkSlot(.time, talk)
                if isCollapsed {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(uiColor: prominence == .increased ? .white : .tertiaryLabel))
                        .talkSlot(.trailing, talk)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize()
        }
    }
}
