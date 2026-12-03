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
        let highlighted = state.highlighted == index
        let ink = Color.primary.opacity(item.isEnabled ? 1 : 0.35)
        return Button {
            state.pick(index)
        } label: {
            HStack(spacing: 8) {
                if state.showsChecks {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 12)
                        .opacity(item.isChecked ? 1 : 0)
                }
                if state.showsImages {
                    Image(systemName: item.systemImage ?? "circle")
                        .frame(width: 18)
                        .foregroundStyle(Color.secondary.opacity(item.isEnabled ? 1 : 0.5))
                        .opacity(item.systemImage == nil ? 0 : 1)
                }
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 12)
                if let shortcut = item.shortcut {
                    Text(shortcut).foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: DarniMenuMetrics.fontSize))
            .foregroundStyle(ink)
            .padding(.horizontal, DarniMenuMetrics.rowInset)
            .frame(height: DarniMenuMetrics.rowHeight)
            .background(highlighted ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: DarniMenuMetrics.rowRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .onHover { state.hover(index, inside: $0) }
        .help(item.help ?? "")
        .accessibilityLabel(item.title)
        .accessibilityHint(item.help ?? "")
        .accessibilityAddTraits(item.isChecked ? .isSelected : [])
        .accessibilityFocused($spoken, equals: index)
    }
}
