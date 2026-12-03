import AppKit
import SidebarModel

/// The keyboard in the sidebar (owner, 2026-12-03): after a rename ended with Return the
/// keyboard stayed on the row and nothing showed it, and the arrow keys did not move it.
/// The row the keyboard is on draws a ring; ↑ and ↓ move it through the favourites and
/// the list, → and ← open and close a folder or a tab group, Return does what a click
/// does, and Esc gives the keyboard back to the page (`SidebarKeyboardStops`).
extension BrowserViewModel {
    /// The row the keyboard is on in `window`'s sidebar; nil while that sidebar does
    /// not have the keyboard.
    func sidebarKeyboardRow(in window: SidebarWindowID?) -> UUID? { sidebarKeyboardRows[window] }

    func setSidebarKeyboardRow(_ id: UUID?, in window: SidebarWindowID?) {
        guard sidebarKeyboardRows[window] != id else { return }
        sidebarKeyboardRows[window] = id
    }

    /// A plain click on a row while the sidebar has the keyboard: the keyboard is on the
    /// clicked row from then on, as in Finder, so the ring and the next arrow key start
    /// from what was clicked. A sidebar without the keyboard does not take it for a click.
    func sidebarKeyboardFollowsClick(on id: UUID, in window: SidebarWindowID?) {
        guard sidebarKeyboardRows[window] != nil else { return }
        setSidebarKeyboardRow(id, in: window)
    }

    /// The frame on screen of the tile or row drawn for `id` in `window`'s sidebar, for a
    /// stop that is no row of the list's table. Read from the view when asked, so it is
    /// where the tile is now. Nil when none is drawn.
    func sidebarRowScreenFrame(_ id: UUID, in window: SidebarWindowID?) -> NSRect? {
        guard let view = sidebarRowAnchors[SidebarRowAnchorKey(window: window, id: id)]?.view, let host = view.window,
              !view.isHiddenOrHasHiddenAncestor else { return nil }
        let frame = host.convertToScreen(view.convert(view.bounds, to: nil))
        return frame.isEmpty ? nil : frame
    }

    /// The keyboard's stops in a browser window's sidebar that shows `rows`: the
    /// favourites of the window's profile as their grid lays them out, then the rows.
    func sidebarKeyboardStops(rows: [SidebarListRow], in window: SidebarWindowID?) -> SidebarKeyboardStops {
        let favorites = store.favorites(in: space(in: window).profileID).map(\.id)
        let grid = FavoritesGridLayout(itemCount: favorites.count,
                                       availableWidth: Double(sidebarListWidth(in: window) - 2 * SidebarMetrics.rowInset))
        return SidebarKeyboardStops(favorites: favorites, favoriteColumns: grid.columns, rows: rows.compactMap { row in
            guard case .item(let item, _) = row else { return nil }
            let expanded: Bool? = switch item.node.kind {
            case .folder: store.isFolderExpanded(item.id)
            case .tabGroup: store.isTabGroupExpanded(item.id)
            default: nil
            }
            return SidebarKeyboardStops.Row(id: item.id, depth: item.depth, isExpanded: expanded)
        })
    }

    /// Return on a row: what a click on it does. A tab, a split or an easel shows; a
    /// folder or a tab group opens or closes.
    func openSidebarRow(_ id: UUID, reduceMotion: Bool = false) {
        switch store.entry(withID: id) {
        case .tab: selectTab(id)
        case .split: selectSplit(id)
        case .easel: selectEasel(id)
        case .folder:
            setSidebarRowExpanded(id, !store.isFolderExpanded(id), reduceMotion: reduceMotion)
        case .tabGroup:
            setSidebarRowExpanded(id, !store.isTabGroupExpanded(id), reduceMotion: reduceMotion)
        case nil:
            // A favourite is a tab of its profile, in no space's outline.
            if store.tab(withID: id) != nil { selectTab(id) }
        }
    }

    /// → and ←: a folder or a tab group open or closed, at the disclosure's pace.
    /// Nothing for a row that is already so, or that does not open.
    func setSidebarRowExpanded(_ id: UUID, _ expanded: Bool, reduceMotion: Bool = false) {
        switch store.entry(withID: id) {
        case .folder:
            guard store.isFolderExpanded(id) != expanded else { return }
            SidebarListController.toggleDisclosure(isExpanded: !expanded, reduceMotion: reduceMotion) {
                store.toggleFolderExpanded(id)
            }
        case .tabGroup:
            guard store.isTabGroupExpanded(id) != expanded else { return }
            SidebarListController.toggleDisclosure(isExpanded: !expanded, reduceMotion: reduceMotion) {
                toggleTabGroupExpanded(id)
            }
        default:
            break
        }
    }

    /// What VoiceOver says for the row the keyboard is on.
    func sidebarRowAccessibilityLabel(_ id: UUID) -> String? {
        switch store.entry(withID: id) {
        case .tab(let tab): tab.displayTitle
        case .folder(let folder): folder.title
        case .tabGroup(let reference):
            "Tab group \(reference.group.displayName), \(TabGroup.countText(reference.group.tabs.count))"
        case .easel(let ref): easelTitle(for: ref)
        case .split(let split): "Split View: " + split.tabs.map(\.displayTitle).joined(separator: ", ")
        case nil: store.tab(withID: id)?.displayTitle
        }
    }

    /// "expanded" or "collapsed" for a folder or a tab group, as their rows say it.
    func sidebarRowAccessibilityValue(_ id: UUID) -> String? {
        switch store.entry(withID: id) {
        case .folder: store.isFolderExpanded(id) ? "expanded" : "collapsed"
        case .tabGroup: store.isTabGroupExpanded(id) ? "expanded" : "collapsed"
        default: nil
        }
    }

    /// View › Reveal Current Tab (Arc's `focusSidebar`): the keyboard on the row of the
    /// tab the key window shows, in a browser window or a private one. A hidden sidebar
    /// is shown first; its list takes the keyboard once it is there.
    func revealCurrentTabInSidebar() {
        let host = keyWindowProvider()
        let sidebar: SidebarWindowID?
        let row: UUID
        if let window = keyPrivateWindow {
            guard window.hasSidebar else { return }
            sidebar = window.sidebarID
            row = window.selectedTabID
        } else {
            sidebar = store.keyWindowID
            guard let selected = selectedItemID(in: sidebar) else { return }
            row = selected
        }
        if !isSidebarVisible(in: sidebar) { toggleSidebar() }
        holdKeyboardWhenListed(onSidebarRow: row, in: host, attempts: 10)
    }

    private func holdKeyboardWhenListed(onSidebarRow id: UUID, in window: NSWindow?, attempts: Int) {
        if holdKeyboard(onSidebarRow: id, in: window) || attempts <= 1 { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.holdKeyboardWhenListed(onSidebarRow: id, in: window, attempts: attempts - 1)
        }
    }

    /// Esc on a private window's row: the keyboard back in that window's page.
    func restorePageFocus(inPrivateWindow window: PrivateWindowModel) {
        DispatchQueue.main.async {
            _ = (window.selectedTab.engine as? PageFocusing)?.focusPage()
        }
    }
}
