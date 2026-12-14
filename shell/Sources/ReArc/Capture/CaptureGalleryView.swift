import AppKit
import SwiftUI
import SidebarModel

/// A capture at full size with Copy, Add to Easel and Delete (the Library's
/// Media page, and the card after Capture Full Page, Capture Visible Area and
/// Capture in Portrait Mode).
///
/// Its controls are Darni's (owner's report, 2026-12-14: the card's buttons
/// looked stock): every button is a Darni sheet button (`buttonStyle`, the
/// `PromptButtonStyle` of `DarniConfirm` and the page sheets), and Add to
/// Easel opens a Darni menu (`DarniMenuList`'s rows on its panel, the look the
/// area capture's menu wears), never a stock `Menu`. The sheet is on the
/// system's background, not on a space's, so the buttons take the default
/// theme's inks in the sheet's own appearance (`chrome`).
struct CapturePreviewSheet: View {
    let record: CaptureRecord
    let model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var easelMenu = DarniMenuOpener()

    /// The one style of every button on the card.
    static let buttonStyle = PromptButtonStyle(large: true)
    static let copyTitle = "Copy"
    static let addToEaselTitle = "Add to Easel"
    static let newEaselTitle = "New Easel"
    static let deleteTitle = "Delete"

    /// The buttons' inks: a space's are fitted to its own backdrop, which the sheet does not have.
    static func chrome(dark: Bool) -> ThemeChromeColors { .outsideSpaces(dark: dark) }

    var body: some View {
        VStack(spacing: 16) {
            if let image = model.captureThumbnail(record.id) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 420)
            }
            Text(record.sourceTitle)
                .font(.headline)

            HStack(spacing: 8) {
                Button(Self.copyTitle) { model.copyCaptureToClipboard(record) }
                    .buttonStyle(Self.buttonStyle)
                Button(action: openEaselMenu) {
                    HStack(spacing: 5) {
                        Text(Self.addToEaselTitle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(Self.buttonStyle)
                .background(DarniMenuHost(opener: easelMenu).accessibilityHidden(true))
                .onKeyPress(.downArrow) { openEaselMenu(); return .handled }
                .accessibilityLabel(Self.addToEaselTitle)
                .accessibilityAction(.showMenu, openEaselMenu)
                Button(Self.deleteTitle, role: .destructive) {
                    model.deleteCapture(record)
                    dismiss()
                }
                .buttonStyle(Self.buttonStyle)
            }
        }
        .padding()
        .frame(minWidth: 480)
        .environment(\.themeChrome, Self.chrome(dark: colorScheme == .dark))
    }

    /// Add to Easel's rows, read as the menu opens: every Easel, then New
    /// Easel. `done` runs after a row's own work (the card closes).
    @MainActor
    static func easelMenuItems(for record: CaptureRecord, model: BrowserViewModel, done: @escaping () -> Void) -> [DarniMenuItem] {
        var items = model.store.allEaselRefs().map { ref in
            DarniMenuItem(model.easelTitle(for: ref)) {
                model.insertCapture(record, intoEasel: ref.easelDocumentID)
                done()
            }
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(DarniMenuItem(newEaselTitle) {
            model.insertCaptureIntoNewEasel(record)
            done()
        })
        return items
    }

    private func openEaselMenu() {
        let dismiss = dismiss
        easelMenu.view?.openBelow(Self.easelMenuItems(for: record, model: model) { dismiss() }, label: Self.addToEaselTitle)
    }
}
