import ToyBoxClient
import ToyBoxKit
import SwiftUI

// The recorder is a card over the list. It opens on the held row's cell and draws the row's own
// content in the same places, so its mark, time and second line swap in their own slots, then it
// grows over the dimmed rows. As it lands, its fill and then its row fade over the list's own row,
// which carries the check in its own ink. The cell itself never changes height.
// Both apps share it, the Mac at its own sizes.

extension View {
    /// Lets the card swap the row's `kind` of slot once it grows from the row. The mark becomes the
    /// mic and then the check, the last-activity time the counter on its baseline and trailing edge,
    /// the second line the waveform, and the trailing column leaves its space empty until it lands.
    package func talkSlot(_ kind: TalkSlot.Kind, _ recorder: TalkRecorder?) -> some View {
        modifier(TalkSlot(kind: kind, recorder: recorder))
    }

    /// The row's accessibility value, its `details`, which the note's state replaces while the
    /// recorder is on the row.
    package func talkValue(_ recorder: TalkRecorder?, details: String) -> some View {
        accessibilityValue(recorder?.rowValue(details: details) ?? details)
    }

    /// Offers Talk on a channel row when `offered`, then `message` where there is one, and dims the
    /// row while another row records. The row shows its bottom `line` whenever the recorder doesn't
    /// hide it.
    package func talkRow(_ target: ChannelTarget, recorder: TalkRecorder, offered: Bool = true, line: Visibility = .automatic,
                 message: (() -> Void)? = nil, start: @escaping () -> Void) -> some View {
        modifier(TalkRow(target: target, recorder: recorder, offered: offered, line: line, message: message, start: start))
    }

    /// Floats the recorder over the list from the held row, drawn by `row`. Holds the list while the
    /// card is lifted, and ends the note as a draft when anything in `context` changes, such as
    /// opening a channel, Search or Settings, or when the held channel leaves `targets`. Pass
    /// `onGlass` for the unfolded Liquid Glass sidebar, which no opaque base can match.
    package func talkList<Row: View>(_ recorder: TalkRecorder, targets: [ChannelTarget], onGlass: Bool = false,
                             endsWhenChanging context: [AnyHashable?],
                             @ViewBuilder row: @escaping (ChannelTarget) -> Row) -> some View {
        modifier(TalkList(recorder: recorder, targets: targets, onGlass: onGlass, context: context, row: row))
    }
}

/// Whether the card has grown from the row, so the card's first frame draws the ordinary row, and
/// how far before line 2's trailing edge the card's content ends. The list's own row follows from
/// Send, so it already wears the card's check when the card hands it back.
private struct TalkSlotsKey: EnvironmentKey {
    static let defaultValue = (grown: false, trailingInset: CGFloat(0))
}

extension EnvironmentValues {
    fileprivate var talkSlots: (grown: Bool, trailingInset: CGFloat) {
        get { self[TalkSlotsKey.self] }
        set { self[TalkSlotsKey.self] = newValue }
    }
}

/// Where the row's mark ends, where its text ends, the time's trailing edge or nil when the time
/// leads its own line, and where its second line ends.
private struct TalkEnds: PreferenceKey {
    var mark: Anchor<CGPoint>?
    var text: Anchor<CGPoint>?
    var line: Anchor<CGPoint>?

    static let defaultValue = TalkEnds()
    static func reduce(value: inout TalkEnds, nextValue: () -> TalkEnds) {
        let next = nextValue()
        value = TalkEnds(mark: value.mark ?? next.mark, text: value.text ?? next.text, line: value.line ?? next.line)
    }
}

/// The held row as the list lays it out, which the card opens on and returns to. The list keeps it
/// while the recorder holds a row, and the row reports where it sits. It's keyed by channel, so
/// talking again on a row that still wears the check keeps its card, and the check swaps straight
/// to the mic.
@MainActor @Observable private final class TalkHold {
    /// The held row's frame in the window, and how far before its trailing edge the row's text
    /// ends, which is the time's trailing edge unless the time leads its own line, and its second
    /// line ends.
    struct Cell: Equatable {
        #if os(macOS)
        /// The Mac's card takes the row highlight's frame, which sits 6 points outside the row, and
        /// its content ends on the time's trailing edge.
        static let cardLeading: CGFloat = 6
        static let cardMargin: CGFloat = 14
        #else
        /// The card's sides sit this far outside the row's text.
        static let cardLeading: CGFloat = 12
        static let cardMargin: CGFloat = 12
        #endif

        var target: ChannelTarget
        var frame: CGRect
        var markEnd: CGFloat
        var textInset: CGFloat
        var lineInset: CGFloat
    }

    var cell: Cell?
    /// The row whose card has grown. The card's growth, every slot's swap and the list's dim follow
    /// it, so they run in the card's own spring, since the swipe action's transaction doesn't animate.
    var grown: ChannelTarget?

    func isGrown(_ target: ChannelTarget?) -> Bool { target != nil && grown == target }

    /// Lets go of the row once the recorder does, so the next note grows afresh.
    func release() {
        cell = nil
        grown = nil
    }
}

/// The recorder: a card over the list that opens on the held row's cell, draws the row's own
/// content in the same places, then grows over the dimmed rows to reveal the note below the row's
/// first two lines, its words, any notice and the controls.
private struct TalkCard<Row: View>: View {
    let recorder: TalkRecorder
    let hold: TalkHold
    let held: TalkHold.Cell
    /// The list's visible area in the window, inside the safe area and any bottom bar.
    let list: CGRect
    let onGlass: Bool
    /// The list's key focus, which the card takes while it's lifted.
    let focus: FocusState<TalkFocus?>.Binding
    @ViewBuilder let row: Row
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var headingFocused: Bool
    @AccessibilityFocusState private var wordsFocused: Bool
    /// The note's height besides its words, once it has measured, which tells the card its room
    /// for five lines.
    @ViewState private var chrome: CGFloat?
    /// The words' height as laid out, which runs past what they show once they pass the limit.
    @ViewState private var wordsHeight: CGFloat?
    /// The height of five lines of the words' own text, as laid out.
    @ViewState private var fiveLines: CGFloat?

    /// The room the card keeps from the visible area's ends.
    private static var inset: CGFloat { 8 }

    /// How far past the row's frame its content draws, as the mic's 64-point halo does.
    private static var reach: CGFloat { 32 }

    /// Where the channel's name starts in its row.
    #if os(macOS)
    private static var nameInset: CGFloat { 48 }
    #else
    private static var nameInset: CGFloat { 40 }
    #endif

    var body: some View {
        // The held row's content and the list's visible area, in the card's space.
        let cell = held.frame.offsetBy(dx: -list.minX, dy: -list.minY)
        let bounds = CGRect(origin: .zero, size: list.size)
        let grown = hold.isGrown(recorder.target)
        let lifted = grown && recorder.isLifted
        let landed = recorder.phase == .landed
        let margin = TalkHold.Cell.cardMargin
        let room = bounds.insetBy(dx: 0, dy: Self.inset)
        let left = max(bounds.minX, cell.minX - TalkHold.Cell.cardLeading)
        let right = min(bounds.maxX, cell.maxX - held.textInset + margin)
        // The counter, waveform, words and Send all end on the time's trailing edge.
        let contentEnd = right - margin
        // Cancel's trailing column returns as the card lands, past the card's edge, where the card
        // is already invisible.
        let overflow = recorder.hidesTrailingColumn ? 0 : max(cell.maxX - right, 0) + margin
        let lines = fiveLines ?? 5 * Self.lineHeight(dynamicTypeSize)
        let chrome = self.chrome ?? 0
        let placement = CardPlacement(row: cell, room: room)
        // The highest the card rises, at its tallest, with five lines of words.
        let highest = placement.top(height: cell.height + chrome + lines)
        let wordsLimit = max(lines / 5, min(lines, room.maxY - highest - cell.height - chrome))
        let card = VStack(alignment: .leading, spacing: 0) {
            row
                .frame(width: cell.width, height: cell.height)
                // Its text fades over the list's own row as the fill finishes fading, so the card's
                // ink eases into the sidebar's, never stepping at the hand-back or dimming through
                // the fill. The opaque mark stays until the card leaves, so its check never doubles
                // with the row's own.
                .mask(alignment: .leading) {
                    HStack(spacing: 0) {
                        Rectangle().frame(width: held.markEnd + Self.reach)
                        Rectangle().animation(recorder.isLifted ? nil : .easeOut(duration: 0.15).delay(0.3)) {
                            $0.opacity(recorder.isLifted ? 1 : 0)
                        }
                    }
                    .padding(-Self.reach)
                }
                .environment(\.cardMarkTaps, false)
                .accessibilityActions {
                    if recorder.canResume { Button("Resume", action: recorder.resume) }
                }
                .accessibilityFocused($headingFocused)
            note(grown: grown, wordsLimit: wordsLimit)
                .frame(width: max(contentEnd - cell.minX, 0))
                .fixedSize(horizontal: false, vertical: true)
                .opacity(lifted ? 1 : 0)
                .transaction(value: lifted) { if !lifted { $0.animation = .easeOut(duration: 0.15) } }
                .accessibilityHidden(!recorder.isLifted)
        }
        .padding(.leading, cell.minX - left)
        .frame(width: max(right - left, 0), alignment: .leading)
        // Sized by layout rather than a measurement, so the card's edge always moves in the same
        // transaction as the controls.
        .frame(maxHeight: max(lifted ? room.maxY - highest : cell.height, 0), alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        // Reveals the note as the card grows, and clips everything the card draws to its shape.
        .clipShape(CardShape(overflow: overflow))
        .background {
            // SwiftUI spaces body lines wider than the font's own line height, so the limit comes
            // from laying out five real lines.
            Text(verbatim: "A\nA\nA\nA\nA")
                .font(.body)
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fiveLines = $0 }
        }
        .background { surface(grown: grown, lifted: lifted) }
        .environment(\.talkSlots, (grown, cell.maxX - held.lineInset - contentEnd))
        .allowsHitTesting(recorder.isLifted)
        // Leaves once its fill and row have faded over the list's own row.
        .animation(nil) { $0.opacity(landed ? 0 : 1) }
        .accessibilityHidden(landed)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(recorder.isLifted ? .isModal : [])
        // Grows once the note has measured, in one transaction with every slot's swap.
        .onChange(of: self.chrome != nil) { _, measured in
            if measured, !grown {
                withAnimation(CardMotion.open.animation(reduceMotion: reduceMotion)) { hold.grown = recorder.target }
            }
        }
        .onChange(of: recorder.phase == .sent) { _, sent in
            if sent { headingFocused = true }
        }
        // Talking again from the check reuses the card, so focus follows each opening.
        .onChange(of: recorder.isLifted, initial: true) { _, lifted in
            if lifted { wordsFocused = true }
            #if os(macOS)
            if lifted { focus.wrappedValue = .card }
            #endif
        }
        #if os(macOS)
        // Takes key focus, so the list's arrows and typing wait while Return sends and Escape cancels.
        .focusable(recorder.isLifted)
        .focusEffectDisabled()
        .focused(focus, equals: .card)
        #endif
        CardLayout(placement: placement, x: left, isLifted: lifted) { card }
    }

    private static func lineHeight(_ size: DynamicTypeSize) -> CGFloat {
        #if os(macOS)
        NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: .body))
        #else
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
        #endif
    }

    /// The words, any notice and the controls, where the words show at most `wordsLimit` before
    /// the oldest line slides under the fade.
    private func note(grown: Bool, wordsLimit: CGFloat) -> some View {
        let shownWords = wordsHeight.map { min($0, wordsLimit) }
        let notice = self.notice
        return VStack(alignment: .trailing, spacing: 4) {
            words(grown: grown, notice: notice, shownHeight: shownWords)
            if let notice, hasWords {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(ChannelInk.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            controls
                // Send's circle, not its hit target, ends on the card's content.
                .padding([.trailing, .bottom], -(CardMetrics.hitTarget - CardMetrics.control) / 2)
                .opacity(grown ? 1 : 0)
                .scaleEffect(grown ? 1 : 0.9, anchor: .trailing)
                .animation(CardMotion.open.animation(reduceMotion: reduceMotion).delay(0.06), value: grown)
        }
        // Lines up with the channel's name, and ends where the card's content does.
        .padding(.leading, Self.nameInset)
        .padding(.bottom, 12)
        // The words' share is their shown height, so the room for everything else holds still as
        // lines arrive.
        .onGeometryChange(for: CGFloat?.self) { proxy in
            shownWords.map { proxy.size.height - $0 }
        } action: { measured in
            guard let measured else { return }
            withAnimation(grown ? .smooth(duration: 0.25) : nil) { chrome = measured }
        }
        .accessibilityElement(children: .contain)
        #if os(iOS)
        .accessibilityAction(.magicTap) { send() }
        #endif
        .accessibilityAction(.escape) { recorder.cancel() }
    }

    private var hasWords: Bool { !recorder.finalizedWords.isEmpty || !recorder.tentativeWords.isEmpty }

    private var notice: String? {
        if let access = recorder.dictation.accessOff, recorder.canResume {
            return access == .microphone ? "Microphone access is off." : "Speech recognition access is off."
        }
        return recorder.dictation.notice?.text
    }

    private func words(grown: Bool, notice: String?, shownHeight: CGFloat?) -> some View {
        let finalized = recorder.finalizedWords
        let tentative = recorder.tentativeWords
        let placeholder = notice ?? (recorder.canResume ? "Paused" : "Listening…")
        let scrolled = max((wordsHeight ?? 0) - (shownHeight ?? 0), 0)
        return Group {
            if hasWords {
                Text("\(Text(finalized))\(Text(tentative).foregroundStyle(ChannelInk.secondary))")
            } else {
                Text(placeholder).foregroundStyle(ChannelInk.secondary)
            }
        }
        .font(.body)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A new line lays out before the words measure it, so until then it waits below the clip,
        // and the lines already shown hold still.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            withAnimation(grown ? .smooth(duration: 0.25) : nil) { wordsHeight = height }
        }
        // Past the limit, the oldest line slides up under a short fade.
        .offset(y: -scrolled)
        .frame(height: shownHeight, alignment: .top)
        .clipped()
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: scrolled > 1 ? 12 : 0)
                Color.black
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Note to Lead")
        .accessibilityValue(hasWords ? DictationTranscript.join(finalized, tentative) : placeholder)
        .accessibilityFocused($wordsFocused)
    }

    /// Cancel and Send, which the Mac sends with Return. Send stays lit while the note's last words
    /// finish, so the circle never flickers gray.
    private var controls: some View {
        let isSending = recorder.phase == .sending
        let active = recorder.canSend || isSending
        // The circles keep their gap however far their hit targets reach past them.
        return HStack(spacing: CardMetrics.controlGap - (CardMetrics.hitTarget - CardMetrics.control)) {
            Button(action: recorder.cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: CardMetrics.control * 14 / 32, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: CardMetrics.control, height: CardMetrics.control)
                    .background(Color.primary.opacity(0.12), in: Circle())
                    .frame(width: CardMetrics.hitTarget, height: CardMetrics.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel")
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: CardMetrics.control * 17 / 32, weight: .medium))
                    .frame(width: CardMetrics.control, height: CardMetrics.control)
                    .background(active ? Color.accentColor : Self.unavailable, in: Circle())
                    .foregroundStyle(active ? .white : .secondary)
                    .frame(width: CardMetrics.hitTarget, height: CardMetrics.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!recorder.canSend)
            #if os(macOS)
            .keyboardShortcut(.defaultAction)
            #else
            .keyboardShortcut(.return, modifiers: .command)
            #endif
            .accessibilityLabel("Send to Lead")
        }
    }

    #if os(macOS)
    private static var unavailable: Color { Color(nsColor: .quaternaryLabelColor) }
    #else
    private static var unavailable: Color { Color(uiColor: .quaternaryLabel) }
    #endif

    private func send() {
        Task { await recorder.send() }
    }

    /// The card's surface: opaque, so the dimmed rows never show through, under the phone's
    /// own-message fill. It shows only while the card is lifted, and fades as the card lands, on
    /// Send as on Cancel.
    private func surface(grown: Bool, lifted: Bool) -> some View {
        // Once the card is back on the row, the cell's own background, separator or selection
        // shows through it again.
        let based = recorder.isLifted
        // Glass can't be matched, so there the row steps once to the card's own color, edge and all.
        let filled = (grown || onGlass) && based
        let edged = onGlass ? based : lifted
        // The card lands about 0.2 seconds into its shrink, so its fill, edge and shadow fade from
        // there.
        let lands = Animation.easeOut(duration: 0.2).delay(0.2)
        let lift: Animation = lifted ? .easeInOut(duration: 0.2) : lands
        // Folded, the base matches the list's own background, so it's solid from the first frame
        // and the dimmed rows never show through. Only the wash fades in.
        return CardSurface(surface: .user, tint: .accentColor, base: (based, based ? nil : lands),
                           wash: (filled, filled ? (onGlass ? nil : .easeInOut(duration: 0.2)) : lands),
                           edge: (edged, onGlass && edged ? nil : lift), shadow: (lifted, lift))
    }
}

/// One of the row's own slots, which the card swaps once it grows from the row: the mark, the time,
/// the second line or the trailing column.
package struct TalkSlot: ViewModifier {
    package enum Kind { case mark, time, line, trailing }

    let kind: Kind
    let recorder: TalkRecorder?
    @Environment(\.talkSlots) private var slots
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.backgroundProminence) private var prominence

    /// A slot's old face leaves first, then the new one fades in.
    private static let exit = Animation.easeIn(duration: 0.15)
    private static let entry = Animation.easeOut(duration: 0.15).delay(0.15)

    #if os(macOS)
    private static var waveformHeight: CGFloat { 18 }
    #else
    private static var waveformHeight: CGFloat { 24 }
    #endif

    private static func steadyLevels(_ level: Double) -> [Double] {
        (0..<TalkRecorder.sampleCount).map { level * (0.45 + 0.55 * abs(sin(Double($0) * 0.9))) }
    }

    @ViewBuilder package func body(content: Content) -> some View {
        switch kind {
        case .mark: mark(content)
        case .time: time(content)
        case .line: line(content)
        case .trailing: trailing(content)
        }
    }

    /// The mic while recording, the done check once sent, then the channel's own avatar as the row
    /// settles. The recorder's mark starts with the avatar, so the swap itself is invisible and the
    /// avatar can morph into the mic.
    private func mark(_ avatar: Content) -> some View {
        ZStack {
            if let recorder {
                let glyph = self.glyph(recorder)
                let level = recorder.isListening ? recorder.dictation.level : 0
                Button(action: recorder.resume) { avatar.cardMark(glyph) }
                    .buttonStyle(TalkMarkButtonStyle())
                    // A disabled button grays its accent, so the mic only stops taking taps.
                    .allowsHitTesting(recorder.canResume)
                    .background {
                        if glyph == .mic {
                            // The glow is wider than the mark, so the halo keeps the mark's own frame.
                            ZStack {
                                Circle()
                                    .fill(RadialGradient(colors: [.accentColor, .accentColor.opacity(0)],
                                                         center: .center, startRadius: 0, endRadius: 32))
                                    .frame(width: 64, height: 64)
                                    .opacity(0.3 * level)
                                TalkHalo(scale: reduceMotion ? 1.4 : 1 + 0.4 * level)
                                    .fill(Color.accentColor.opacity(0.25), style: FillStyle(eoFill: true))
                                    .opacity(reduceMotion ? level : 1)
                                    .frame(width: CardMetrics.mark, height: CardMetrics.mark)
                            }
                        }
                    }
                    .animation(.linear(duration: 0.08), value: level)
                    .transition(.identity)
            } else {
                avatar.transition(.identity)
            }
        }
        .transformAnchorPreference(key: TalkEnds.self, value: .trailing) { ends, anchor in
            if recorder != nil { ends.mark = anchor }
        }
    }

    private func glyph(_ recorder: TalkRecorder) -> CardMark.Glyph {
        guard slots.grown else { return .channel }
        return switch recorder.phase {
        case .recording, .sending: .mic
        case .sent, .landed, .cancelled, nil: recorder.isChecked ? .check : .channel
        }
    }

    /// The counter or Offline in place of the row's time. Each face leaves with a blur and fade,
    /// then the next fades in, so two never show together.
    private func time(_ content: Content) -> some View {
        let face = slots.grown ? recorder?.timeSlot : nil
        let replaced = face != nil
        // The time trails the title, or leads its own line below it at accessibility sizes.
        let edge: HorizontalAlignment = dynamicTypeSize.isAccessibilitySize ? .leading : .trailing
        return ZStack(alignment: Alignment(horizontal: edge, vertical: .firstTextBaseline)) {
            content
                .modifier(TalkFaceExit(gone: replaced))
                .animation(replaced ? Self.exit : Self.entry, value: replaced)
            if let recorder, let face {
                Group {
                    switch face {
                    case .counter:
                        TimelineView(.periodic(from: recorder.listeningSince ?? .now, by: 1)) { context in
                            let seconds = Int(recorder.elapsed(at: context.date))
                            Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                                .monospacedDigit()
                        }
                    case .offline: Text("Offline")
                    }
                }
                #if os(iOS)
                .font(.caption)
                #endif
                // The Mac's counter takes the font its row gives the time.
                .foregroundStyle(ChannelInk.secondary(for: prominence))
                .lineLimit(1)
                .fixedSize()
                .id(face)
                .transition(.asymmetric(
                    insertion: .opacity.animation(Self.entry),
                    removal: .modifier(active: TalkFaceExit(gone: true), identity: TalkFaceExit(gone: false))
                        .animation(Self.exit)))
            }
        }
        .transformAnchorPreference(key: TalkEnds.self, value: .trailing) { ends, anchor in
            if recorder != nil, !dynamicTypeSize.isAccessibilitySize { ends.text = anchor }
        }
    }

    /// The waveform in place of the row's second line, as bars that flow out of the mic down the
    /// row, newest at the leading edge.
    private func line(_ content: Content) -> some View {
        let shows = slots.grown && recorder?.isLifted == true
        return content
            .modifier(TalkFaceExit(gone: shows))
            // Line 2 leaves quickly, and returns over the second half of the card's shrink.
            .animation(shows ? .easeOut(duration: 0.15) : .easeIn(duration: 0.175).delay(0.175), value: shows)
            .frame(minHeight: shows ? 18 : nil)
            .transformAnchorPreference(key: TalkEnds.self, value: .trailing) { ends, anchor in
                if recorder != nil { ends.line = anchor }
            }
            // The waveform overflows line 2's slot instead of resizing it, so the mark stays put. It
            // ends where Send's circle does.
            .overlay(alignment: .leading) {
                if let recorder, shows {
                    let listening = recorder.isListening
                    // Under Reduce Motion, the bars stay in place and only their heights follow the level.
                    let levels = reduceMotion
                        ? Self.steadyLevels(listening ? recorder.dictation.level : 0)
                        : recorder.levels
                    TalkBars(levels: levels, amplitude: listening ? 1 : 0)
                        .fill(LinearGradient(colors: [.accentColor, .accentColor.opacity(0.25)],
                                             startPoint: .leading, endPoint: .trailing))
                        .animation(.easeOut(duration: 0.2), value: listening)
                        .frame(height: Self.waveformHeight)
                        .padding(.trailing, slots.trailingInset)
                        .transition(.asymmetric(
                            insertion: .modifier(active: TalkRise(scale: 0.2), identity: TalkRise(scale: 1))
                                .combined(with: .opacity),
                            removal: .opacity.animation(.easeOut(duration: 0.15))))
                }
            }
    }

    /// The chevron and attention mark, which fade out with the time, and back as Send's card lands
    /// or as Cancel's starts to shrink.
    private func trailing(_ content: Content) -> some View {
        let fades = slots.grown && recorder?.hidesTrailingColumn == true
        return content
            .opacity(fades ? 0 : 1)
            .animation(fades ? .easeIn(duration: 0.15) : .easeOut(duration: 0.4), value: fades)
    }
}

/// Undimmed while disabled, since the mic is only a button once listening stops.
private struct TalkMarkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: CardMetrics.hitTarget, height: CardMetrics.hitTarget)
            .contentShape(Circle())
            .frame(width: CardMetrics.mark, height: CardMetrics.mark)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The voice's halo: a ring around the mark's rounded square that widens with the level and
/// vanishes at silence.
private struct TalkHalo: Shape {
    var scale: Double

    var animatableData: Double {
        get { scale }
        set { scale = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let grow = rect.width * (scale - 1) / 2
        let outer = rect.insetBy(dx: -grow, dy: -grow)
        var path = ChannelMark.shape(size: outer.width).path(in: outer)
        path.addPath(ChannelMark.shape(size: rect.width).path(in: rect))
        return path
    }
}

/// A slot's old face leaving: a 2-point blur and fade. It comes back with only the fade.
private struct TalkFaceExit: ViewModifier {
    let gone: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: gone ? 2 : 0)
            .opacity(gone ? 0 : 1)
    }
}

/// The waveform rising out of line 2's slot.
private struct TalkRise: ViewModifier {
    let scale: CGFloat

    func body(content: Content) -> some View {
        content.scaleEffect(x: 1, y: scale)
    }
}

/// 3-point bars with 3-point gaps, from 3 points tall to 2 short of the waveform's height.
private struct TalkBars: Shape {
    var levels: [Double]
    var amplitude: Double

    var animatableData: Double {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let pitch: CGFloat = 6
        let count = min(Int((rect.width + 3) / pitch), levels.count)
        for index in 0..<max(count, 0) {
            let level = min(max(levels[index] * amplitude, 0), 1)
            let height = 3 + (rect.height - 5) * level
            let bar = CGRect(x: rect.minX + CGFloat(index) * pitch, y: rect.midY - height / 2, width: 3, height: height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.5, height: 1.5))
        }
        return path
    }
}

private struct TalkRow: ViewModifier {
    let target: ChannelTarget
    let recorder: TalkRecorder
    let offered: Bool
    let line: Visibility
    let message: (() -> Void)?
    let start: () -> Void
    @Environment(TalkHold.self) private var hold: TalkHold?
    @AccessibilityFocusState private var focused: Bool

    func body(content: Content) -> some View {
        let isHeld = recorder.target == target
        let isGrown = isHeld && hold?.isGrown(target) == true
        // The card draws this row until it lands. The cell's own content hides beneath it while
        // it's lifted, then shows beneath its fading fill and row as it lands.
        let isDrawn = isHeld && hold?.cell?.target == target && recorder.phase != .landed
        let isCovered = isDrawn && recorder.isLifted
        // Dims with the card's growth, since rows don't animate in the swipe action's transaction.
        let isDimmed = recorder.isLifted && hold?.isGrown(recorder.target) == true && !isHeld
        let offersTalk = offered && recorder.isAvailable && !recorder.isLifted
        // Typing doesn't need dictation, so Message leads a full swipe where Talk isn't offered.
        let offersMessage = offered && !recorder.isLifted
        let hidesLine = recorder.hiddenLines.contains(target)
        content
            // From Send, the row wears the card's check beneath it, so it carries it on as the
            // card lands.
            .transformEnvironment(\.talkSlots) { $0.grown = isGrown && !recorder.isLifted }
            .animation(nil) { $0.opacity(isCovered ? 0 : 1) }
            .opacity(isDimmed ? 0.4 : 1)
            .animation(.easeInOut(duration: 0.25), value: isDimmed)
            // By the time the recorder lets go, the row already looks like itself, so nothing moves.
            .transaction(value: isHeld) { if !isHeld { $0.disablesAnimations = true } }
            // Only the held row hides its selection, which returns beneath the card's fading fill
            // as it lands. The open channel's row keeps its band while it dims.
            .selectionDisabled(isHeld && recorder.isLifted)
            .accessibilityHidden(isDrawn)
            .accessibilityFocused($focused)
            .backgroundPreferenceValue(TalkEnds.self) { ends in
                // Only the held row reports its frame, which it does as soon as the recorder holds it.
                if isHeld {
                    Color.clear.onGeometryChange(for: TalkHold.Cell.self) { proxy in
                        let inset = { (end: Anchor<CGPoint>?) in end.map { max(proxy.size.width - proxy[$0].x, 0) } ?? 0 }
                        return TalkHold.Cell(target: target, frame: proxy.frame(in: .global),
                                             markEnd: ends.mark.map { max(proxy[$0].x, 0) } ?? 0,
                                             textInset: inset(ends.text), lineInset: inset(ends.line))
                    } action: { cell in
                        hold?.cell = cell
                    }
                }
            }
            // Focus comes to the row as the card hands it back.
            .onChange(of: isHeld ? recorder.phase : nil) { old, new in
                if new == .landed || old == .cancelled && new == nil { focused = true }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if offersTalk {
                    Button("Talk", systemImage: "mic.fill", action: start)
                        .labelStyle(.iconOnly)
                        .tint(.accentColor)
                        .accessibilityLabel("Talk to Lead")
                }
                if offersMessage, let message {
                    Button("Message", systemImage: "text.bubble.fill", action: message)
                        .labelStyle(.iconOnly)
                        .tint(.gray)
                }
            }
            .listRowSeparator(hidesLine ? .hidden : line, edges: .bottom)
    }
}

/// Who holds the talk list's key focus on the Mac: the list, or the card lifted over it.
private enum TalkFocus: Hashable {
    case list, card
}

private struct TalkList<Row: View>: ViewModifier {
    let recorder: TalkRecorder
    let targets: [ChannelTarget]
    let onGlass: Bool
    let context: [AnyHashable?]
    let row: (ChannelTarget) -> Row
    @ViewState private var hold = TalkHold()
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focus: TalkFocus?

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            // Send and Cancel hand key focus from the card back to the list, so the open channel's
            // selection keeps its accent. Focus the user moved elsewhere meanwhile stays put, and
            // leaving the card only lets go, because focus is already going somewhere else.
            .focused($focus, equals: .list)
            .onChange(of: recorder.isLifted) { _, lifted in
                guard !lifted, focus == .card else { return }
                focus = recorder.phase == .sent || recorder.phase == .cancelled ? .list : nil
            }
            #endif
            .environment(hold)
            .cardList(isLifted: recorder.isLifted, target: recorder.target, targets: targets,
                      endsWhenChanging: context, end: recorder.leave) { list in
                if let target = recorder.target, let held = hold.cell, held.target == target {
                    TalkCard(recorder: recorder, hold: hold, held: held, list: list, onGlass: onGlass, focus: $focus) {
                        row(target)
                    }
                }
            }
            // Talking again on a row that still wears the check keeps the recorder on it, so its card
            // stays up and the check swaps straight to the mic.
            .onChange(of: recorder.target) { _, target in
                if target == nil { hold.release() }
            }
            .onAppear { recorder.dictation.activate() }
            .onDisappear { recorder.deactivate() }
            .task(id: scenePhase) {
                if scenePhase == .active { await recorder.dictation.refreshLanguageSupport() }
            }
    }
}

private extension TalkRecorder {
    /// The held row's accessibility value.
    func rowValue(details: String) -> String {
        switch phase {
        case .recording: canResume ? "Paused" : isOffline ? "Recording, offline" : "Recording"
        case .sending: "Sending"
        case .sent, .landed: isChecked ? "Sent to Lead. " + details : details
        case .cancelled, nil: details
        }
    }
}
