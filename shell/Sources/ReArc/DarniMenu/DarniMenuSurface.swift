import SwiftUI

/// A Darni menu's panel, written once (consistency's should, review of
/// aac560107..381302a90): the material, the panel's own colour over it, a
/// 0.5 pt edge, and the content clipped to the rounded shape. Darni's menus
/// (`DarniMenuList`), Little Darni's space picker and the capture menu wear it.
/// A shadow, when the view draws one, falls from the panel's shape only.
struct DarniMenuSurface: ViewModifier {
    struct Shadow: Equatable {
        var lightOpacity: Double
        var darkOpacity: Double
        var radius: CGFloat
        var y: CGFloat
    }

    var cornerRadius: CGFloat = DarniMenuMetrics.cornerRadius
    var shadow: Shadow?
    /// The panel's colour alone, with no material under it: for a panel in a
    /// window's own content, where what is under it must not show at all
    /// (the sidebar's downloads list over the tabs).
    var isOpaque = false

    @Environment(\.colorScheme) private var colorScheme

    /// The panel's own colour over the material: near white, or a dark grey.
    static func fill(dark: Bool) -> Color {
        dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.985, green: 0.985, blue: 0.995)
    }

    static let fillOpacity = 0.9
    static let edgeWidth: CGFloat = 0.5

    static func edge(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
    }

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                base(shape, dark: dark)
                    .shadow(color: shadow.map { .black.opacity(dark ? $0.darkOpacity : $0.lightOpacity) } ?? .clear,
                            radius: shadow?.radius ?? 0, y: shadow?.y ?? 0)
            }
            .overlay(shape.strokeBorder(Self.edge(dark: dark), lineWidth: Self.edgeWidth))
    }

    @ViewBuilder
    private func base(_ shape: RoundedRectangle, dark: Bool) -> some View {
        if isOpaque {
            shape.fill(Self.fill(dark: dark))
        } else {
            shape.fill(.regularMaterial)
                .overlay(shape.fill(Self.fill(dark: dark).opacity(Self.fillOpacity)))
        }
    }
}

extension View {
    func darniMenuSurface(cornerRadius: CGFloat = DarniMenuMetrics.cornerRadius, shadow: DarniMenuSurface.Shadow? = nil,
                          isOpaque: Bool = false) -> some View {
        modifier(DarniMenuSurface(cornerRadius: cornerRadius, shadow: shadow, isOpaque: isOpaque))
    }
}
