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

    /// A plain click on a row or a tile, in a browser window's sidebar or a private one's:
    /// `show` is what the click does. The ring follows the click while the sidebar has the
    /// keyboard; without it, the page the click shows gets the keyboard.
    func plainSidebarClick(on id: UUID, in window: SidebarWindowID?, _ show: () -> Void) {
        sidebarKeyboardFollowsClick(on: id, in: window)
        show()
        shownPageTakesKeyboardNobodyHas(in: window)
    }

    /// A click on a tab's row in a private window's sidebar.
    func clickPrivateTabRow(_ id: PrivateTab.ID, in window: PrivateWindowModel) {
        plainSidebarClick(on: id, in: window.sidebarID) { window.select(id) }
    }

    /// How long the shown page still takes a keyboard nobody has: as long as a page's next
    /// host is owed its focus (`OwedPageFocus.lifetime`), asked this often.
    static let pageKeyboardAttempts = 40
    static let pageKeyboardInterval: TimeInterval = 0.05

    /// The keyboard is never left with nobody while a window shows a page.
    ///
    /// Another tab shows, the page that had the keyboard leaves the window, and the window
    /// itself is then first responder: an arrow key reaches neither a page nor the sidebar
    /// (QA, 2026-12-03). As in Arc and Chrome, the tab a window shows has the keyboard. So
    /// for a short while after the change, whenever nobody has the keyboard in that window,
    /// the page it shows takes it; that page's view is in the window a turn or more later,
    /// so this asks a bounded number of times and looks at who has the keyboard each time
    /// (PATTERNS.md, "Who keeps the keyboard").
    ///
    /// Asked after a plain click on a sidebar row (`plainSidebarClick`), whenever a window
    /// shows another tab by any other way (`shownPageFollowsSelection`: ⌥⌘↑ and ⌥⌘↓, ⌃Tab,
    /// ⌘1 to ⌘9, ⌘W, a switch of space), and after Return in a private window's address field.
    ///
    /// Whoever has the keyboard keeps it: the sidebar's rows while the ring shows (a click
    /// moved the ring to the clicked row), a selection, a field, the command bar. A page
    /// keeps it too, and a dialog over the shown page keeps it from that page. Nobody has it
    /// when the window itself does, and when a sidebar key view does that shows nothing
    /// (`keyboardIsNobodys`).
    func shownPageTakesKeyboardNobodyHas(in sidebar: SidebarWindowID?) {
        guard let host = hostWindow(ofSidebar: sidebar) else { return }
        let ask = (pageKeyboardAsks[sidebar] ?? 0) + 1
        pageKeyboardAsks[sidebar] = ask
        shownPageTakesKeyboardNobodyHas(in: host, sidebar: sidebar, ask: ask, attempts: Self.pageKeyboardAttempts)
    }

    private func shownPageTakesKeyboardNobodyHas(in host: NSWindow, sidebar: SidebarWindowID?, ask: Int, attempts: Int) {
        let delay = attempts == Self.pageKeyboardAttempts ? 0 : Self.pageKeyboardInterval
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak host] in
            // A later change in the same window asks for itself.
            guard let self, let host, ask == self.pageKeyboardAsks[sidebar],
                  !self.isCommandBarPresented, !self.sidebarFieldKeepsFocus else { return }
            // A question of Darni's over the window is somebody: it has the keyboard, or
            // takes it back, and the page under its dimming takes none.
            if DarniQuestions.shared.keepKeyboard(in: host) { return }
            if Self.keyboardIsNobodys(in: host) {
                // A Peek over the window has the page in front: the page under it takes nothing.
                if !self.peekCovers(sidebar), let engine = self.shownEngine(inSidebar: sidebar) {
                    // Its dialog took the keyboard from the page so that Return and Esc reach its buttons.
                    if engine.pagePrompts.permissionCovered { return }
                    if (engine as? PageFocusing)?.focusPage() == true { return }
                }
            } else if !ShortcutRouter.isWebContent(host.firstResponder) {
                return
            }
            // Nobody has it and the shown page is not in the window yet, or the page that is
            // about to leave still has it.
            guard attempts > 1 else { return }
            self.shownPageTakesKeyboardNobodyHas(in: host, sidebar: sidebar, ask: ask, attempts: attempts - 1)
        }
    }

    /// Nobody has the keyboard in `host`: the window itself is first responder, or a
    /// sidebar key view that shows nothing is.
    ///
    /// Tab from a page's last field lands on the sidebar's key views (`SidebarRowKeyView`,
    /// `SidebarSelectionKeyView`). With no row and no selection they draw nothing, and a key
    /// reaches no page (QA, 2026-12-03: Tab, then a click on a row, left the keyboard on a
    /// sidebar that showed no ring). ↓ still starts the ring from there; anything that shows
    /// a page gives that page the keyboard.
    static func keyboardIsNobodys(in host: NSWindow) -> Bool {
        guard let responder = host.firstResponder, responder !== host else { return true }
        if let rows = responder as? SidebarRowKeyView { return rows.rowID == nil }
        if let selection = responder as? SidebarSelectionKeyView { return !selection.holdsSelection() }
        return false
    }

    /// A window shows another tab, split or easel than when this was last asked for it,
    /// by whatever way (`loadSelectedIfNeeded` follows every one): its page takes a
    /// keyboard nobody has. Before, only a click on a row did that, and a tab shown by
    /// ⌥⌘↑ or ⌥⌘↓, ⌃Tab, ⌘1 to ⌘9, ⌘W or a switch of space left the keyboard with the
    /// bare window (QA, 2026-12-03; the same on main before the click fix).
    func shownPageFollowsSelection() {
        let window = store.keyWindowID
        let shown = selectedItemID(in: window)
        if let known = keyboardShownItems[window], known == shown { return }
        keyboardShownItems[window] = .some(shown)
        shownPageTakesKeyboardNobodyHas(in: window)
    }

    /// A private window shows another of its tabs (`PrivateWindowModel.select`): the same.
    func privateWindowShowsAnotherTab(_ window: PrivateWindowModel) {
        shownPageTakesKeyboardNobodyHas(in: window.sidebarID)
    }

    /// Return in a private window's address field (its sidebar's, or a popup's header).
    /// The address loads, and the page has the keyboard after, as after Return in the
    /// command bar of a browser window (`restorePageFocus`). Before, the field let go and
    /// the keyboard was the bare window's (QA, 2026-12-03). An address that cannot be
    /// read keeps the keyboard in the field, under its error.
    func submitPrivateAddress(in window: PrivateWindowModel) {
        window.submitAddress(schemes: engineHost.navigationSchemes,
                             provider: commandBarServices.searchProvider(for: settingsProfileID(for: window.parentProfileID)))
        guard window.addressError == nil else { return }
        // The field lets go now, so that who has the keyboard is known when the page is asked.
        if let host = window.hostWindow, host.firstResponder is NSText { host.makeFirstResponder(nil) }
        shownPageTakesKeyboardNobodyHas(in: window.sidebarID)
    }

    /// A Peek is open over the browser window `sidebar` names; never over a private window.
    private func peekCovers(_ sidebar: SidebarWindowID?) -> Bool {
        guard peekSession != nil else { return false }
        if let sidebar, privateWindows.values.contains(where: { $0.sidebarID == sidebar }) { return false }
        return showsPeek(in: sidebar)
    }

    /// The window a sidebar is in: a private window's own, a browser window's, and for the
    /// one window that has no id the key window. A closed browser window's sidebar has no
    /// window (nil), never the key one: what asks about a closed window gets nothing back.
    /// So this is not `openBrowserWindow(_:)`, which has no key-window fallback at all.
    func hostWindow(ofSidebar sidebar: SidebarWindowID?) -> NSWindow? {
        if let sidebar {
            if let window = privateWindows.values.first(where: { $0.sidebarID == sidebar }) { return window.hostWindow }
            if let ref = browserWindowRefs.first(where: { $0.id == sidebar }) { return ref.window }
        }
        return keyWindowProvider()
    }

    /// The engine of the page a sidebar's window shows; nil until it was loaded, and for an easel.
    private func shownEngine(inSidebar sidebar: SidebarWindowID?) -> (any WebEngine)? {
        if let sidebar, let window = privateWindows.values.first(where: { $0.sidebarID == sidebar }) {
            return window.selectedTab.engine
        }
        return focusedEngine(in: sidebar)
    }

    /// The frame on screen of the tile or row drawn for `id` in `window`'s sidebar, for a
    /// stop that is no row of the list's table. Read from the view when asked, so it is
    /// where the tile is now. Nil when none is drawn.
    func sidebarRowScreenFrame(_ id: UUID, in window: SidebarWindowID?) -> NSRect? {
        guard let view = sidebarRowAnchors[SidebarRowAnchorKey(window: window, id: id)]?.value, let host = view.window,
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
