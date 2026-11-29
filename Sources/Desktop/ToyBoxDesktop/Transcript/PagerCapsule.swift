import SwiftUI

/// The glass capsule of thumbnails between Previous and Next, shared by the image and artifact viewers.
struct PagerCapsule<ID: Hashable, Thumbnail: View>: View {
    /// The singular noun in the Previous and Next labels, such as "Image".
    let noun: String
    let ids: [ID]
    let selection: ID?
    let canShowPrevious: Bool
    let canShowNext: Bool
    let move: (Int) -> Void
    let select: (ID) -> Void
    /// Each item's spoken name and help, given its index in `ids`.
    let name: (Int) -> String
    /// A 1-point border inside each thumbnail, for images that would otherwise bleed into the glass.
    var hairline: Color?
    /// Each item's thumbnail, given its index in `ids`, laid into a 32-point square and clipped.
    @ViewBuilder let thumbnail: (Int) -> Thumbnail

    private static var cell: CGFloat { 32 }
    private static var spacing: CGFloat { 6 }
    private static var visibleCells: Int { 9 }

    private var stripWidth: CGFloat {
        let count = CGFloat(min(ids.count, Self.visibleCells))
        return count * Self.cell + (count - 1) * Self.spacing
    }

    var body: some View {
        HStack(spacing: 4) {
            arrow("chevron.backward", help: "Previous \(noun)", enabled: canShowPrevious) { move(-1) }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: Self.spacing) {
                        ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                            item(id, index: index).id(id)
                        }
                    }
                    // Room for the current thumbnail's ring inside the scroll view's clip.
                    .padding(4)
                }
                .scrollIndicators(.never)
                .scrollDisabled(ids.count <= Self.visibleCells)
                .frame(width: stripWidth + 8, height: Self.cell + 8)
                .padding(-4)
                .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
                .onChange(of: selection) { _, id in
                    if let id { withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            arrow("chevron.forward", help: "Next \(noun)", enabled: canShowNext) { move(1) }
        }
        .padding(8)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func arrow(_ symbol: String, help: String, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func item(_ id: ID, index: Int) -> some View {
        let isCurrent = id == selection
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button { select(id) } label: {
            Color.clear
                .frame(width: Self.cell, height: Self.cell)
                .overlay { thumbnail(index) }
                .clipShape(shape)
                .overlay { if let hairline { shape.strokeBorder(hairline, lineWidth: 1) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(isCurrent ? 1 : 0.7)
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(-4)
            }
        }
        .help(name(index))
        .accessibilityLabel("\(name(index)), \(index + 1) of \(ids.count)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
