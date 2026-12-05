import SwiftUI
import UniformTypeIdentifiers
import SidebarModel

/// The grid of favorite tabs: icon-only squares, no close button. They
/// belong to the active profile and show in all its spaces. Drag to reorder,
/// drag a sidebar tab in to favorite it, drag a favorite into a section to
/// unfavorite it.
struct FavoritesRowView: View {
    let model: BrowserViewModel
    @Binding var draggedTabID: UUID?
    @Binding var dropState: SidebarDropState?
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        // The favorites of this window's space's profile.
        let profileID = model.space(in: window).profileID
        let favorites = model.store.favorites(in: profileID)
        let selectedID = model.selectedItemID(in: window)
        let layout = FavoritesGridLayout(itemCount: favorites.count,
                                         availableWidth: Double(model.sidebarListWidth(in: window) - 2 * SidebarMetrics.rowInset))
        VStack(spacing: 0) {
            // Top-aligned: a tile renaming with its field under it doesn't push its neighbours down.
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.tileWidth), spacing: FavoritesGridLayout.spacing, alignment: .top),
                                     count: layout.columns), spacing: FavoritesGridLayout.spacing) {
                ForEach(favorites) { tab in
                    FavoriteIconView(
                        model: model,
                        tab: tab,
                        favicon: model.favicon(for: tab),
                        isSelected: tab.id == selectedID,
                        isKeyboardFocused: model.sidebarKeyboardRow(in: window) == tab.id,
                        window: window,
                        isUnloaded: model.isTabUnloaded(tab.id),
                        isInPictureInPicture: model.isPictureInPicture(tab.id),
                        activity: model.tabActivity(tab.id),
                        insertion: insertion(for: tab.id),
                        width: layout.tileWidth,
                        stacks: layout.stacksVertically
                    )
                    .contextMenu { TabContextMenu(model: model, tab: tab) }
                    .modifier(ItemIconPopover(model: model, itemID: tab.id))
                    .onDrag {
                        draggedTabID = tab.id
                        SidebarDropHaptics.dragBegan()
                        return SidebarDragPayload.itemProvider(for: tab.id)
                    }
                    .onDrop(
                        of: [.plainText, SidebarDragPayload.contentType],
                        delegate: FavoriteDropDelegate(
                            targetTab: tab,
                            tileWidth: layout.tileWidth,
                            stacks: layout.stacksVertically,
                            model: model,
                            window: window,
                            draggedTabID: $draggedTabID,
                            dropState: $dropState
                        )
                    )
                }
            }
            // Not while a pane chip is dragged along its own row (`SidebarDragLayout`).
            if model.sidebarOpensDropAreas(dragging: draggedTabID) {
                SectionEndDropZone(
                    destination: .favorites(profileID),
                    placeholder: favorites.isEmpty && draggedTabID.flatMap({ model.store.entry(withID: $0) }).map(isPlainTab) == true
                        ? "Drop here to add to Favorites" : nil,
                    model: model,
                    draggedItemID: $draggedTabID,
                    dropState: $dropState,
                    miniSymbol: "star"
                )
                .frame(minHeight: favorites.isEmpty ? 34 : 18)
            }
        }
        .onDrop(of: SidebarURLDropLoader.acceptedTypes, delegate: FavoriteAreaDropDelegate(
            model: model, profileID: profileID, window: window, draggedTabID: $draggedTabID, dropState: $dropState
        ))
    }

    private func isPlainTab(_ entry: SidebarEntry) -> Bool {
        if case .tab = entry { return true }
        return false
    }

    private func insertion(for id: Tab.ID) -> SidebarDropPosition? {
        guard let dropState, dropState.targetID == id else { return nil }
        return dropState.position
    }
}

private struct FavoriteAreaDropDelegate: DropDelegate {
    let model: BrowserViewModel
    let profileID: Profile.ID
    /// The window this strip is in.
    var window: SidebarWindowID? = nil
    @Binding var draggedTabID: UUID?
    @Binding var dropState: SidebarDropState?

    /// The dragged tab: this window's own, or another window's drag over this strip.
    private func draggedItem(_ info: DropInfo) -> UUID? {
        SidebarDragPayload.draggedItem(info, local: draggedTabID, model: model)
    }

    func validateDrop(info: DropInfo) -> Bool {
        SidebarDragPayload.noteOffered(info, in: window, model: model)
        if let dragged = draggedItem(info) { return model.canDropOnFavorites(dragged, of: profileID) }
        return SidebarURLDropLoader.hasLinks(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? (draggedItem(info) == nil ? .copy : .move) : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        // Read before the drag is cleared below.
        let draggedTabID = draggedItem(info)
        defer { self.draggedTabID = nil; dropState = nil }
        if let draggedTabID {
            // Several rows: their plain tabs, in order, after the last favorite.
            if let rows = model.draggedSelection(draggedTabID) {
                model.moveDraggedSelection(model.favoritesRows(rows, of: profileID), appendingTo: .favorites(profileID))
                return true
            }
            let count = model.store.favorites(in: profileID).filter { $0.id != draggedTabID }.count
            model.moveItem(draggedTabID, to: .favorites(profileID), index: count)
            return true
        }
        return SidebarURLDropLoader.load(info) { urls in
            model.openDroppedURLs(urls, appendingTo: .favorites(profileID))
        }
    }
}

private struct FavoriteDropDelegate: DropDelegate {
    let targetTab: Tab
    let tileWidth: CGFloat
    /// One tile per row (the mini sidebar): above or below, not beside.
    var stacks = false
    let model: BrowserViewModel
    /// The window this tile is in.
    var window: SidebarWindowID? = nil
    @Binding var draggedTabID: UUID?
    @Binding var dropState: SidebarDropState?

    /// The dragged tab: this window's own, or another window's drag over this tile.
    private func draggedItem(_ info: DropInfo) -> UUID? {
        SidebarDragPayload.draggedItem(info, local: draggedTabID, model: model)
    }

    /// Only plain tabs can become favorites (SidebarStore.moveItem rules),
    /// and only of the strip's own profile (`canDropOnFavorites`).
    private func accepts(_ info: DropInfo) -> Bool {
        guard let dragged = draggedItem(info), dragged != targetTab.id else { return false }
        if let rows = model.draggedSelection(dragged) { return !rowsForTile(rows).isEmpty }
        guard let profileID = model.store.favoriteOwner(of: targetTab.id) else {
            if case .tab = model.store.entry(withID: dragged) { return true }
            return false
        }
        return model.canDropOnFavorites(dragged, of: profileID)
    }

    func validateDrop(info: DropInfo) -> Bool {
        SidebarDragPayload.noteOffered(info, in: window, model: model)
        return true
    }

    /// Of several dragged rows, those that land beside this tile: the plain
    /// tabs of the strip's profile (the tile itself among them stays put and
    /// the others gather around it).
    private func rowsForTile(_ rows: [UUID]) -> [UUID] {
        guard let profileID = model.store.favoriteOwner(of: targetTab.id) else { return [] }
        let tabs = model.favoritesRows(rows, of: profileID)
        return model.store.canDropEntries(tabs, beside: targetTab.id) ? tabs : []
    }

    private func position(_ info: DropInfo) -> SidebarDropPosition {
        if stacks { return info.location.y < FavoritesGridLayout.tileHeight / 2 ? .before : .after }
        return info.location.x < tileWidth / 2 ? .before : .after
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard accepts(info) else { return DropProposal(operation: .forbidden) }
        let state = SidebarDropState(targetID: targetTab.id, position: position(info))
        if dropState != state { dropState = state }
        SidebarDropHaptics.positionChanged(to: state)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropState?.targetID == targetTab.id { dropState = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        // Read before the drag is cleared below.
        let draggedTabID = draggedItem(info)
        defer {
            self.draggedTabID = nil
            dropState = nil
        }
        guard accepts(info), let draggedTabID else { return false }
        withAnimation(.easeInOut(duration: 0.15)) {
            if let rows = model.draggedSelection(draggedTabID) {
                model.moveDraggedSelection(rowsForTile(rows), relativeTo: targetTab.id, after: position(info) == .after)
            } else {
                model.moveItem(draggedTabID, relativeTo: targetTab.id, after: position(info) == .after)
            }
        }
        SidebarDropHaptics.dropped(moved: true)
        return true
    }
}

private struct FavoriteIconView: View {
    let model: BrowserViewModel
    let tab: Tab
    let favicon: NSImage?
    let isSelected: Bool
    /// The keyboard is on this tile: it draws the ring.
    var isKeyboardFocused = false
    var window: SidebarWindowID? = nil
    var isUnloaded = false
    var isInPictureInPicture = false
    var activity: TabActivity = .idle
    let insertion: SidebarDropPosition?
    var width: CGFloat = 34
    var stacks = false
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 3) {
            tile
                .onTapGesture {
                    model.plainSidebarClick(on: tab.id, in: window) { model.selectTab(tab.id) }
                }
                // Where the tile is on screen, for the keyboard's accessibility focus.
                .background(SidebarRowFrameAnchor(model: model, id: tab.id, window: window))
                // A double-tap gesture never fired on a favorite that wasn't
                // selected: the first click loads its page, and SwiftUI drops
                // the second while the tile redraws. The click count still says 2.
                .background(DoubleClickMonitor { model.beginRename(.tab(tab.id)) })
            if let rename = SidebarRowRename(row: tab.id, model: model) {
                rename.field().frame(width: width, height: 22)
            }
        }
    }

    private var tile: some View {
        TabActivityIcon(activity: activity) {
            SiteIconView(image: favicon, token: tab.faviconToken, size: favicon == nil ? 22 : 18, customIcon: tab.customIcon)
                .saturation(isUnloaded ? 0 : 1)
                .opacity(isUnloaded ? 0.4 : 1)
        }
            .frame(width: width, height: FavoritesGridLayout.tileHeight)
            .background(
                isSelected
                    ? Color.primary.opacity(0.16)
                    : Color.primary.opacity(isHovering ? 0.10 : 0.05),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay { if isKeyboardFocused { SidebarKeyboardRing(cornerRadius: 9) } }
            .overlay(alignment: .topTrailing) {
                if tab.isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isInPictureInPicture {
                    Image(systemName: "pip.fill")
                        .font(.system(size: 8, weight: .bold))
                        .padding(2)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 3))
                        .offset(x: 2, y: 2)
                        .darniHelp("Playing in Picture in Picture")
                        .accessibilityLabel("Picture in Picture")
                }
            }
            .overlay(alignment: insertionAlignment) {
                if insertion != nil {
                    if stacks {
                        Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 4)
                            .offset(y: insertion == .before ? -4 : 4)
                    } else {
                        Capsule().fill(Color.accentColor).frame(width: 2).padding(.vertical, 4)
                            .offset(x: insertion == .before ? -4 : 4)
                    }
                }
            }
            .darniHelp(stacks ? MiniSidebarTooltip.text(title: tab.displayTitle, url: tab.url, isUnloaded: isUnloaded) : tab.displayTitle)
            .onHover { isHovering = $0 }
    }
}

extension FavoriteIconView {
    private var insertionAlignment: Alignment {
        switch (stacks, insertion == .before) {
        case (true, true): .top
        case (true, false): .bottom
        case (false, true): .leading
        case (false, false): .trailing
        }
    }
}

/// Reports a double-click in its frame from the window's events, which
/// pass on untouched, so the tile's tap, drag and menu keep working.
private struct DoubleClickMonitor: NSViewRepresentable {
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView(frame: .zero)
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onDoubleClick: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            guard event.clickCount == 2, let window, event.window === window, !isHiddenOrHasHiddenAncestor,
                  bounds.contains(convert(event.locationInWindow, from: nil)),
                  !DarniQuestions.shared.takesClick(at: event.locationInWindow, in: window) else { return }
            // After the event, so the rename field comes up once the click is done with.
            DispatchQueue.main.async { [weak self] in self?.onDoubleClick?() }
        }
    }
}
