import SwiftUI

/// A zoom asked of one page (`BrowserViewModel.stepZoom`). The page's zoom
/// button shows its percent while the model holds one for its engine.
struct PageZoomChange: Equatable {
    let serial: Int
    let engine: ObjectIdentifier
}

/// The zoom indicator's rules (owner, 2026-12-07, after Brave's): a badge in
/// the address bar while the page is not at 100%; a click opens − percent +
/// and Reset; ⌘+ ⌘- ⌘0 show the new percent beside the badge for a moment.
enum PageZoomIndicator {
    /// How long the percent stays beside the badge after a zoom.
    static let flashDuration: TimeInterval = 2.5

    /// The badge shows while the page is zoomed, while its controls are open
    /// (Brave keeps it there after Reset, the controls still open) and while
    /// a zoom just made shows its percent (⌘0's 100% too).
    static func isShown(factor: Double, controlsOpen: Bool, flashing: Bool) -> Bool {
        controlsOpen || flashing || !PageZoom.isDefault(factor)
    }

    /// A magnifier with + when the page is larger, − when smaller.
    static func symbol(for factor: Double) -> String {
        if PageZoom.isDefault(factor) { return "magnifyingglass" }
        return factor > 1 ? "plus.magnifyingglass" : "minus.magnifyingglass"
    }

    static func percentText(_ factor: Double) -> String {
        "\(PageZoom.percent(factor))%"
    }

    static func accessibilityLabel(_ factor: Double) -> String {
        "Page zoom \(percentText(factor))"
    }

    static func help(_ factor: Double) -> String {
        "Zoom \(percentText(factor)). Click for zoom controls (⌘+, ⌘-, ⌘0)"
    }

    /// The badge floats over the page's top corner only where no address bar
    /// shows the page: the card's toolbar off (or sliding away on its own)
    /// and the sidebar's URL field not on screen.
    static func floatsOverPage(cardToolbarShown: Bool, cardToolbarAutoHides: Bool, sidebarURLFieldShown: Bool) -> Bool {
        let toolbarHoldsIt = cardToolbarShown && !cardToolbarAutoHides
        return !toolbarHoldsIt && !sidebarURLFieldShown
    }

    /// `change` was made on `engine`'s page.
    static func isFor(_ change: PageZoomChange?, engine: any WebEngine) -> Bool {
        change?.engine == ObjectIdentifier(engine)
    }
}

/// The page's zoom in an address bar (the sidebar's URL field, the card's
/// toolbar, a split pane's row, a private window's field). It is there only
/// while the page is not at 100%; a click opens `PageZoomControlsView`.
struct PageZoomAddressButton: View {
    let model: BrowserViewModel
    let engine: any WebEngine
    var ink: Color = .secondary
    var size: CGFloat = 12
    /// Over the page, where no address bar is: a capsule that always says its percent.
    var floating = false
    @State private var showsControls = false

    var body: some View {
        let factor = engine.zoomFactor
        let flashing = PageZoomIndicator.isFor(model.pageZoomChange, engine: engine)
        Group {
            if PageZoomIndicator.isShown(factor: factor, controlsOpen: showsControls, flashing: flashing) {
                Button { showsControls.toggle() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: PageZoomIndicator.symbol(for: factor))
                            .font(.system(size: size, weight: .medium))
                        if floating || flashing {
                            Text(PageZoomIndicator.percentText(factor))
                                .font(.system(size: size - 1, weight: .semibold).monospacedDigit())
                                .transition(.opacity)
                        }
                    }
                    .foregroundStyle(ink)
                    .padding(.horizontal, floating ? 10 : (flashing ? 5 : 0))
                    .frame(minWidth: 22, minHeight: 22)
                    .background {
                        if floating {
                            Capsule().fill(.ultraThinMaterial)
                        } else {
                            // Held down while its controls are open, as the site controls are.
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(showsControls ? 0.10 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                    .animation(.easeOut(duration: 0.18), value: flashing)
                }
                .buttonStyle(.plain)
                .addressBarControlFocus()
                .transformPreference(AddressBarFocusPreference.self) { $0 = $0 || showsControls }
                .popover(isPresented: $showsControls, arrowEdge: .bottom) {
                    PageZoomControlsView(model: model, engine: engine)
                }
                .darniHelp(PageZoomIndicator.help(factor))
                .accessibilityLabel(PageZoomIndicator.accessibilityLabel(factor))
                .accessibilityIdentifier("page-zoom-button")
            }
        }
    }
}

/// The zoom indicator over the page's top corner, under its toolbar row
/// (`topInset`), where no address bar shows the page (`PageZoomIndicator.floatsOverPage`).
struct PageZoomBadge: View {
    let model: BrowserViewModel
    let engine: any WebEngine
    var topInset: CGFloat = 0

    var body: some View {
        PageZoomAddressButton(model: model, engine: engine, ink: .primary, size: 12, floating: true)
            .padding(10)
            .padding(.top, topInset)
    }
}

/// The zoom controls: the percent, −, + and Reset, as in Brave's, drawn as
/// Darni's own controls. Each press acts at once and the popover stays open;
/// ⌘+ ⌘- ⌘0 change what it shows while it is open.
struct PageZoomControlsView: View {
    let model: BrowserViewModel
    let engine: any WebEngine

    var body: some View {
        let factor = engine.zoomFactor
        HStack(spacing: 6) {
            Text(PageZoomIndicator.percentText(factor))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(minWidth: 46, alignment: .leading)
            PageZoomStepButton(symbol: "minus", label: "Zoom Out (⌘-)", enabled: PageZoom.canZoomOut(from: factor)) {
                model.stepZoom(.zoomOut, on: engine)
            }
            PageZoomStepButton(symbol: "plus", label: "Zoom In (⌘+)", enabled: PageZoom.canZoomIn(from: factor)) {
                model.stepZoom(.zoomIn, on: engine)
            }
            let canReset = !PageZoom.isDefault(factor)
            Button { model.stepZoom(.reset, on: engine) } label: {
                Text("Reset")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(Color.accentColor.opacity(canReset ? 0.14 : 0.05), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canReset ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            .disabled(!canReset)
            .darniHelp("Reset to 100% (⌘0)")
            .accessibilityLabel("Reset Zoom")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom controls")
    }
}

private struct PageZoomStepButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 24)
                .background(Color.primary.opacity(hovering && enabled ? 0.10 : 0.05),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .darniHelp(label)
        .accessibilityLabel(label)
    }
}
