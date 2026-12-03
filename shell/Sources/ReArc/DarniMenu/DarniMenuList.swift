import SwiftUI

/// A Darni menu's rows on its panel: the + menu's look. 13 pt titles in
/// 26 pt rows, a soft grey chip under the highlighted row, a hairline
/// between groups, on a rounded panel with a thin edge. A menu of choices
/// has a check mark before the one in effect; a row that is off is dimmed.
struct DarniMenuList: View {
    let state: DarniMenuState
    var minWidth: CGFloat = DarniMenuMetrics.minWidth

    @Environment(\.colorScheme) private var colorScheme
    /// VoiceOver follows the highlight as the arrows move it.
    @AccessibilityFocusState private var spoken: Int?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DarniMenuMetrics.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(state.items.enumerated()), id: \.offset) { index, item in
                if item.isSeparator {
                    Divider()
                        .padding(.vertical, 4)
                        .padding(.horizontal, DarniMenuMetrics.rowInset)
                        .accessibilityHidden(true)
                } else {
                    row(item, at: index)
                }
            }
        }
        .padding(DarniMenuMetrics.padding)
        .frame(minWidth: minWidth, maxWidth: max(minWidth, DarniMenuMetrics.maxWidth))
        .fixedSize()
        .background {
            shape.fill(.regularMaterial)
                .overlay(shape.fill(surface.opacity(0.9)))
        }
        .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
        .clipShape(shape)
        .onChange(of: state.highlighted) { _, now in spoken = now }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.label)
    }

    private var dark: Bool { colorScheme == .dark }

    /// The panel's own colour over the material, as Little Darni's space picker has it.
    private var surface: Color {
        dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.985, green: 0.985, blue: 0.995)
    }

    private func row(_ item: DarniMenuItem, at index: Int) -> some View {
        Button {
            state.pick(index)
        } label: {
            DarniMenuRowLabel(title: item.title, systemImage: item.systemImage, shortcut: item.shortcut,
                              showsImage: state.showsImages, showsCheck: state.showsChecks, isChecked: item.isChecked,
                              isEnabled: item.isEnabled, isHighlighted: state.highlighted == index)
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .background(DarniMenuRowPointer { state.hover(index, inside: $0) })
        .accessibilityLabel(item.title)
        .accessibilityHint(item.help ?? "")
        .accessibilityAddTraits(item.isChecked ? .isSelected : [])
        .accessibilityFocused($spoken, equals: index)
    }
}

/// Tells a row that the pointer is on it or has left. A Darni menu's panel is
/// never the key window while Darni is in front (`DarniMenuPanel`), and
/// SwiftUI's `onHover` is not promised there: this area is live whatever
/// window has the keyboard.
struct DarniMenuRowPointer: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> DarniMenuRowPointerView {
        let view = DarniMenuRowPointerView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: DarniMenuRowPointerView, context: Context) { view.onHover = onHover }
}

final class DarniMenuRowPointerView: NSView {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The row's own button takes the click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// One row's look in a Darni menu, and in the + menu (`PlusMenuPanel`), which these rows
/// were taken from: 13 pt title in a 26 pt row, the symbol in an 18 pt column, the
/// shortcut at the trailing edge, a soft grey chip while highlighted.
struct DarniMenuRowLabel: View {
    let title: String
    var systemImage: String?
    var shortcut: String?
    /// The menu keeps a column for symbols: a row with none leaves it empty.
    var showsImage = true
    /// The menu keeps a column for the check mark (a menu of choices).
    var showsCheck = false
    var isChecked = false
    var isEnabled = true
    var isHighlighted = false

    var body: some View {
        HStack(spacing: 8) {
            if showsCheck {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 12)
                    .opacity(isChecked ? 1 : 0)
            }
            if showsImage {
                Image(systemName: systemImage ?? "circle")
                    .frame(width: 18)
                    .foregroundStyle(Color.secondary.opacity(isEnabled ? 1 : 0.5))
                    .opacity(systemImage == nil ? 0 : 1)
            }
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if let shortcut {
                Text(shortcut).foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: DarniMenuMetrics.fontSize))
        .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.35))
        .padding(.horizontal, DarniMenuMetrics.rowInset)
        .frame(height: DarniMenuMetrics.rowHeight)
        .background(isHighlighted ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: DarniMenuMetrics.rowRadius, style: .continuous))
        .contentShape(Rectangle())
    }
}
