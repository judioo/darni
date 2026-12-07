import AppKit
import SwiftUI
import SidebarModel

/// An area or element capture where it was taken (Arc's result, owner's
/// report of 2026-12-07): the page dims around it, the capture keeps its
/// place with a white outline, and a Darni menu sits beside it. Esc or a
/// click on the page beside them dismisses it.
struct CaptureResultLayer: View {
    let model: BrowserViewModel
    let result: PageCaptureResult

    @State private var menu = CaptureResultMenuState()
    @State private var menuSize = CGSize(width: CaptureResultMenuView.width, height: 260)

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let region = CGRect(x: result.region.x * size.width, y: result.region.y * size.height,
                                width: result.region.width * size.width, height: result.region.height * size.height)
            let origin = CaptureResultMenuLayout.origin(region: CaptureRect(region), menuWidth: Double(menuSize.width),
                                                        menuHeight: Double(menuSize.height),
                                                        viewWidth: Double(size.width), viewHeight: Double(size.height))
            let menuFrame = CGRect(x: origin.x, y: origin.y, width: menuSize.width, height: menuSize.height)
            ZStack(alignment: .topLeading) {
                CaptureDimShape(hole: region)
                    .fill(Color.black.opacity(0.28), style: FillStyle(eoFill: true))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 1, coordinateSpace: .local) { point in
                        if CaptureResultMenuLayout.clickDismisses(x: point.x, y: point.y, region: CaptureRect(region),
                                                                  menu: CaptureRect(menuFrame)) {
                            model.dismissCaptureResult()
                        }
                    }
                    .accessibilityHidden(true)
                capturedImage
                    .frame(width: region.width, height: region.height)
                    .overlay(Rectangle().strokeBorder(Color.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                    .offset(x: region.minX, y: region.minY)
                    .accessibilityLabel("Capture of \(result.record.sourceTitle)")
                CaptureResultMenuView(model: model, menu: $menu)
                    .background(GeometryReader { Color.clear.preference(key: CaptureMenuSizeKey.self, value: $0.size) })
                    .offset(x: origin.x, y: origin.y)
            }
            .onPreferenceChange(CaptureMenuSizeKey.self) { menuSize = $0 }
        }
        .onAppear { menu.hiddenActions = model.captureResultHiddenActions }
    }

    @ViewBuilder private var capturedImage: some View {
        if let image = NSImage(data: result.png) {
            Image(nsImage: image).resizable()
        } else {
            Color.clear
        }
    }
}

/// The page with a hole where the capture is (even-odd fill).
private struct CaptureDimShape: Shape {
    var hole: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRect(hole)
        return path
    }
}

private struct CaptureMenuSizeKey: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private extension CaptureRect {
    init(_ rect: CGRect) {
        self.init(x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }
}

/// The menu: "Send To…" on top, then Arc's rows in their groups, in a Darni
/// menu's look (`DarniMenuList`'s panel and `DarniMenuRowLabel`'s rows).
/// While something is typed, the rows are the Easels and spaces that match.
struct CaptureResultMenuView: View {
    static let width: CGFloat = 248

    let model: BrowserViewModel
    @Binding var menu: CaptureResultMenuState

    @FocusState private var fieldFocused: Bool
    @State private var hovered: CaptureResultMenuState.Row?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.bottom, 4)
            if menu.isSearching {
                if menu.targets.isEmpty {
                    Text("No Easels or spaces match")
                        .font(.system(size: DarniMenuMetrics.fontSize))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DarniMenuMetrics.rowInset)
                        .frame(height: DarniMenuMetrics.rowHeight)
                } else {
                    ForEach(menu.targets, id: \.self) { target in
                        row(.target(target), title: target.title, systemImage: target.systemImage)
                    }
                }
            } else {
                ForEach(Array(menu.actionGroups.enumerated()), id: \.offset) { index, group in
                    if index > 0 {
                        Divider()
                            .padding(.vertical, 4)
                            .padding(.horizontal, DarniMenuMetrics.rowInset)
                            .accessibilityHidden(true)
                    }
                    ForEach(group, id: \.self) { action in
                        row(.action(action), title: action.title, systemImage: action.systemImage)
                    }
                }
            }
        }
        .padding(DarniMenuMetrics.padding)
        .frame(width: Self.width, alignment: .leading)
        .darniMenuSurface(shadow: Self.shadow)
        .onExitCommand { model.dismissCaptureResult() }
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture")
    }

    static let shadow = DarniMenuSurface.Shadow(lightOpacity: 0.22, darkOpacity: 0.22, radius: 14, y: 6)

    /// Little Darni's space picker's search look: the magnifier in the rows'
    /// symbol column and the typed text where the row titles start.
    private var searchField: some View {
        HStack(spacing: DarniMenuMetrics.imageSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DarniMenuMetrics.fontSize, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: DarniMenuMetrics.imageColumn)
                .accessibilityHidden(true)
            field
        }
        .padding(.horizontal, DarniMenuMetrics.rowInset)
        .frame(height: 28)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: DarniMenuMetrics.rowRadius, style: .continuous))
    }

    private var field: some View {
        TextField(CaptureResultAction.sendToPlaceholder, text: Binding(
            get: { menu.query },
            set: { menu.setQuery($0, targets: model.captureSendTargets(matching: $0)) }
        ))
        .textFieldStyle(.plain)
        .font(.system(size: DarniMenuMetrics.fontSize))
        .focused($fieldFocused)
        .onSubmit { if let row = menu.submittedRow { pick(row) } }
        .onKeyPress(.downArrow) { menu.move(by: 1); return .handled }
        .onKeyPress(.upArrow) { menu.move(by: -1); return .handled }
        .onKeyPress(.escape) { model.dismissCaptureResult(); return .handled }
        .accessibilityLabel("Send To")
    }

    private func row(_ row: CaptureResultMenuState.Row, title: String, systemImage: String) -> some View {
        let highlighted = menu.submittedRow == row || (menu.highlighted == nil && hovered == row)
        return Button { pick(row) } label: {
            DarniMenuRowLabel(title: title, systemImage: systemImage, isHighlighted: highlighted)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside ? row : (hovered == row ? nil : hovered)
            if inside { menu.highlight(row) } else if menu.submittedRow == row { menu.highlight(nil) }
        }
        .accessibilityLabel(title)
    }

    private func pick(_ row: CaptureResultMenuState.Row) {
        switch row {
        case .action(let action): model.performCaptureResultAction(action)
        case .target(let target): model.sendCaptureResult(to: target)
        }
    }
}
