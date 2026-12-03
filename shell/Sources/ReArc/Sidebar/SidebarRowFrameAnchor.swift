import AppKit
import SwiftUI
import SidebarModel

/// A stop of the sidebar's keyboard that is drawn in SwiftUI outside the list's table:
/// a favourite's tile, a private window's tab row.
struct SidebarRowAnchorKey: Hashable {
    let window: SidebarWindowID?
    let id: UUID
}

/// Says where such a stop is on screen. The keyboard's place in the sidebar is one key
/// view per sidebar (`SidebarRowKeyView`), which stands for the row it is on in
/// accessibility and has no frame of its own; a row of the list's table is found through
/// the table, and a tile or a private row through this view behind it
/// (`BrowserViewModel.sidebarRowScreenFrame`). It draws nothing and takes no click.
struct SidebarRowFrameAnchor: NSViewRepresentable {
    let model: BrowserViewModel
    let id: UUID
    let window: SidebarWindowID?

    func makeNSView(context: Context) -> SidebarRowAnchorView {
        let view = SidebarRowAnchorView(frame: .zero)
        view.stand(for: SidebarRowAnchorKey(window: window, id: id), in: model)
        return view
    }

    func updateNSView(_ view: SidebarRowAnchorView, context: Context) {
        view.stand(for: SidebarRowAnchorKey(window: window, id: id), in: model)
    }

    static func dismantleNSView(_ view: SidebarRowAnchorView, coordinator: ()) {
        view.standDown()
    }
}

final class SidebarRowAnchorView: NSView {
    struct Weak {
        weak var view: SidebarRowAnchorView?
    }

    private weak var model: BrowserViewModel?
    private var key: SidebarRowAnchorKey?

    func stand(for key: SidebarRowAnchorKey, in model: BrowserViewModel) {
        guard self.key != key || self.model !== model else { return }
        standDown()
        self.key = key
        self.model = model
        model.sidebarRowAnchors[key] = Weak(view: self)
    }

    /// Leaves the model's list, unless a newer view already stands for the same stop.
    func standDown() {
        if let key, let model, model.sidebarRowAnchors[key]?.view === self { model.sidebarRowAnchors[key] = nil }
        key = nil
        model = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
