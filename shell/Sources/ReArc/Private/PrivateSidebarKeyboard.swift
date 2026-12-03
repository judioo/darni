import AppKit
import SwiftUI
import SidebarModel

/// The keyboard in a private window's sidebar: the same keys as in a browser window's
/// (`SidebarKeyboardStops`), within this window's own tabs. ↑ and ↓ move the ring from
/// tab to tab, Return shows the tab, Esc gives the keyboard back to the page. The
/// keyboard comes here with View › Reveal Current Tab. Nothing of it is kept: the row
/// lives in the model's place for this window while the sidebar has the keyboard.
final class PrivateSidebarKeyboard {
    let model: BrowserViewModel
    let window: PrivateWindowModel
    let keys = SidebarRowKeyView()
    private(set) var isActive = true

    init(model: BrowserViewModel, window: PrivateWindowModel) {
        self.model = model
        self.window = window
        let sidebar = window.sidebarID
        keys.readRow = { [weak model] in model?.sidebarKeyboardRow(in: sidebar) }
        keys.writeRow = { [weak model] in model?.setSidebarKeyboardRow($0, in: sidebar) }
        keys.onKey = { [weak self] in self?.handleKey($0) }
        keys.onEscape = { [weak model, weak window] in
            guard let model, let window else { return }
            model.restorePageFocus(inPrivateWindow: window)
        }
        keys.rowLabel = { [weak window] in window?.tab(withID: $0)?.title }
        keys.rowFrame = { [weak model] in model?.sidebarRowScreenFrame($0, in: sidebar) }
        model.sidebarRowKeyboardHolders.append { [weak self] id, host in self?.holdKeyboard(onRow: id, in: host) ?? .gone }
    }

    func invalidate() {
        isActive = false
        if keys.holdsKeyboard { keys.rowID = nil }
    }

    /// The window's tabs, top to bottom: no favourites, no folders.
    var stops: SidebarKeyboardStops {
        SidebarKeyboardStops(rows: window.tabs.map { SidebarKeyboardStops.Row(id: $0.id) })
    }

    func holdKeyboard(onRow id: UUID, in host: NSWindow? = nil) -> SidebarRowKeyboard {
        guard isActive else { return .gone }
        guard let own = keys.window, host == nil || host === own, stops.contains(id), keys.hold(on: id) else { return .notMyRow }
        announce()
        return .held
    }

    func handleKey(_ key: SidebarKeyboardKey) {
        guard isActive else { return }
        switch stops.step(key, from: keys.rowID) {
        case .move(let id):
            keys.rowID = id
            announce()
        case .open(let id):
            window.select(id)
        case .expand, .collapse, .none:
            break
        }
    }

    private func announce() {
        guard keys.window != nil else { return }
        NSAccessibility.post(element: keys, notification: .focusedUIElementChanged)
    }
}

/// Puts the private sidebar's key view in its window. It draws nothing and takes no click.
struct PrivateSidebarKeys: NSViewRepresentable {
    let model: BrowserViewModel
    let window: PrivateWindowModel

    func makeCoordinator() -> PrivateSidebarKeyboard { PrivateSidebarKeyboard(model: model, window: window) }
    func makeNSView(context: Context) -> SidebarRowKeyView { context.coordinator.keys }
    func updateNSView(_ view: SidebarRowKeyView, context: Context) {}

    static func dismantleNSView(_ view: SidebarRowKeyView, coordinator: PrivateSidebarKeyboard) {
        coordinator.invalidate()
    }
}
