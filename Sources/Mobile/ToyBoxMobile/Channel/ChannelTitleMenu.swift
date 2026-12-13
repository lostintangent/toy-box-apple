import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// The channel's avatar and name as a floating glass button in the title's place, like the Mac's,
/// which opens its menu: Channel Actions in a channel, or the other channels on the Inbox page. The
/// system title menu would add a chevron and its own bar.
struct ChannelTitleMenu<Content: View>: View {
    let target: ChannelTarget?
    let api: ChannelAPI
    let title: String
    let subtitle: String?
    /// The widest the name can be.
    let maxWidth: CGFloat?
    /// What VoiceOver says the menu shows.
    var hint = "Shows channel actions"
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    /// The avatar comes from the catalog, as the list row's does. Reading it here keeps the
    /// catalog's changes from redrawing the whole screen.
    private var avatar: ChannelAvatar? {
        target.flatMap { model.catalogs.listed($0) }?.avatar
    }

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: ChannelTitleMetrics.avatarGap) {
                ChannelMark(avatar, api: api, size: ChannelTitleMetrics.avatarSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: maxWidth, alignment: .leading)
            }
        }
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle ?? "")
        .accessibilityHint(hint)
    }
}

/// The title menu's metrics, which the name's maximum width allows for.
enum ChannelTitleMetrics {
    /// The list row's avatar, so the channel you tapped stays with you.
    static let avatarSize: CGFloat = 28
    static let avatarGap: CGFloat = 8
}
