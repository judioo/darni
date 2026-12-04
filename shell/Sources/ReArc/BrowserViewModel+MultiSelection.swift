import AppKit
import Observation
import SidebarModel

/// ⇧/⌘-click selection of sidebar rows (Arc, 2026-11-11 recording) and the
/// commands that act on it: the row menu, ⌘W, ⇧⌘C, ⌘D and the Tabs menu.
/// The selection itself lives in the store, per window (`SidebarMultiSelection`).
extension BrowserViewModel {

    // MARK: - Clicks

    /// A click on a sidebar row: ⇧ extends the window's selection to it, ⌘
    /// toggles it, and neither shows the row's page. Returns false for a
    /// plain click, which drops the selection and does what it always did.
    func handleSelectionClick(on id: UUID, in window: SidebarWindowID?,
                              modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        let keys = modifiers.intersection([.shift, .command, .option, .control])
        // ⌃⇧: Finder's deselect. Never a plain click: it shows no page and clears nothing.
        if keys == [.control, .shift] {
            handleControlShiftClick(on: id, in: window)
            return true
        }
        let spaceID = store.focusedSpaceID(in: window)
        guard keys == .shift || keys == .command, Self.isSelectableRow(store.entry(withID: id)),
              store.spaceContaining(entryID: id) == spaceID else {
            store.clearMultiSelection(in: window)
            return false
        }
        if keys == .shift {
            store.extendMultiSelection(to: id, inSpace: spaceID, visibleOrder: visibleRowIDs(spaceID: spaceID, in: window), in: window)
        } else {
            store.toggleMultiSelection(id, inSpace: spaceID, in: window)
        }
        return true
    }

    /// ⌃⇧-click on a sidebar row, as the owner does in Finder (2026-12-02):
    /// a selected row leaves the window's selection and the rest stay
    /// selected; no page is shown. A row outside the selection changes
    /// nothing. The active row (the page on show) stays, as with ⌘-click.
    ///
    /// ⌃-click is a right-click on the Mac, so with a selection the click is
    /// taken here and the row's menu does not open (it would act on the
    /// selection, or drop it for a row outside). True: the click is taken.
    /// False: there is no selection, and ⌃⇧-click is the ⌃-click it always was.
    @discardableResult
    func handleControlShiftClick(on id: UUID?, in window: SidebarWindowID?) -> Bool {
        guard !showsPeek(in: window), let selection = store.multiSelection(in: window) else { return false }
        if let id, selection.contains(id) { store.deselectFromMultiSelection(id, in: window) }
        return true
    }

    /// A sidebar row's click, full or mini (⇧⌘S): ⇧ and ⌘ change the
    /// selection instead of `action`; a plain click drops it and runs
    /// `action`. While a Peek is open in the window the click only closes
    /// it, as a click anywhere outside its card does (`PeekDismissal`).
    func rowClick(_ id: UUID, in window: SidebarWindowID?, _ action: @escaping () -> Void) -> () -> Void {
        { [self] in handleRowClick(id, in: window, modifiers: NSEvent.modifierFlags, action) }
    }

    func handleRowClick(_ id: UUID, in window: SidebarWindowID?, modifiers: NSEvent.ModifierFlags, _ action: () -> Void) {
        if showsPeek(in: window) {
            performPeekAction(.close)
            return
        }
        if !handleSelectionClick(on: id, in: window, modifiers: modifiers) {
            plainSidebarClick(on: id, in: window, action)
        }
    }

    /// Tabs, splits and folders take part; easels open as before, and a tab
    /// group's row opens and closes (its tabs take part as tabs do).
    static func isSelectableRow(_ entry: SidebarEntry?) -> Bool {
        switch entry {
        case .tab, .split, .folder: true
        case .easel, .tabGroup, nil: false
        }
    }

    /// The selectable rows on screen in a window, top to bottom (open
    /// folders' contents, a collapsed folder's or Pinned's shown selection).
    func visibleRowIDs(spaceID: Space.ID, in window: SidebarWindowID?) -> [UUID] {
        SidebarListRow.rows(
            outline: store.outline(for: spaceID),
            expanded: store.expandedFolderIDs,
            pinnedCollapsed: isPinnedSectionCollapsed(spaceID: spaceID, in: window),
            isDragging: false,
            selection: { store.selection(among: $0, inSpace: spaceID, in: window) }
        ).compactMap { row in
            guard case .item(let item, _) = row, item.node.kind != .easel else { return nil }
            return item.id
        }
    }

    /// `window`'s selected rows, in sidebar order, while there are several
    /// and nothing is in front of them. An open Peek sets the selection
    /// aside: it stays drawn, and ⌘C, ⌘W, ⇧⌘C and the rest act as they do
    /// without one until the Peek closes (Esc closes the Peek first).
    func activeSelectionIDs(in window: SidebarWindowID?) -> [UUID]? {
        guard !showsPeek(in: window) else { return nil }
        return store.multiSelectedIDs(in: window)
    }

    /// The key window's selected rows, in sidebar order, while there are several.
    var keySelectionIDs: [UUID]? {
        guard keyPrivateWindow == nil, keyLittleArcEngine == nil else { return nil }
        return activeSelectionIDs(in: store.keyWindowID)
    }

    func clearSelection(in window: SidebarWindowID?) {
        store.clearMultiSelection(in: window)
    }

    // MARK: - Copy Links

    /// Copy Links (⇧⌘C and ⌘C on a selection): each tab's link on its own
    /// line, cleaned of trackers, as a single tab's copy does.
    func copyLinks(of ids: [UUID], format: PageLinkCopyFormat = .plain) {
        var anyCleaned = false
        let links = store.linkTabIDs(for: ids).compactMap { id -> (url: URL, title: String)? in
            guard let tab = store.tab(withID: id) else { return nil }
            let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab))
            let (url, cleaned) = linkForCopying(engine?.currentURL ?? tab.url)
            anyCleaned = anyCleaned || cleaned
            return (url, tab.customTitle ?? engine?.pageTitle ?? tab.title)
        }
        guard !links.isEmpty else { return }
        let text = (format == .markdown ? PageLinkCopyFormat.markdown : .plain).text(links: links)
        writeCopiedLinks(text)
        showToast(PageLinkCopyFormat.multipleConfirmation(cleaned: anyCleaned),
                  systemImage: anyCleaned ? "checkmark.shield.fill" : "link")
    }

    // MARK: - Close and archive

    /// ⌘W on a selection: each tab as its own ✕ would (a Today tab to the
    /// archive, a pinned one back to its saved URL, unloaded), splits closed.
    /// ⇧⌘T brings back everything this closed at once.
    /// A selection that holds every tab of a tab group asks once, before any
    /// of them closes ("Close tabs and delete group?").
    func closeItems(_ ids: [UUID]) {
        confirmEmptyingTabGroups(byTaking: ids, closing: true) { [self] emptied in
            store.clearMultiSelection(in: store.keyWindowID)
            store.closingAsOneBatch {
                for id in ids {
                    switch store.entry(withID: id) {
                    case .tab: closeTabWithoutAsking(id, leaving: emptied)
                    case .split(let split): closeSplit(split.id)
                    default: break
                    }
                }
            }
            loadSelectedIfNeeded()
        }
    }

    /// Archive Tabs (row menu): the pinned and Today tabs, as Archive Tab does to one.
    func archiveTabs(_ ids: [UUID]) {
        let tabs = store.plainTabIDs(ids).filter { store.splitContaining(tabID: $0) == nil }
        takingFromTabGroups(tabs, closing: true) { [self] in
            for id in tabs where store.archiveTab(id) != nil { releaseEngine(for: id) }
            loadSelectedIfNeeded()
        }
    }

    /// The ⌘W item's title on a selection.
    func closeMenuTitle(for ids: [UUID]) -> String {
        let kinds = Set(store.plainTabIDs(ids).map(closeKind(of:)))
        return kinds == [.archive] ? "Archive Tabs" : "Close Tabs"
    }

    // MARK: - Pin, favorites, duplicate

    /// ⌘D on a selection: pins the Today tabs; when all are pinned, unpins them.
    func togglePinned(_ ids: [UUID]) {
        let tabs = store.plainTabIDs(ids)
        if tabs.contains(where: { store.kind(of: $0) == .today }) {
            pinTabs(tabs)
        } else {
            unpinTabs(tabs)
        }
    }

    func pinTabs(_ ids: [UUID]) {
        takingFromTabGroups(ids) { [self] in
            let pinned = store.pinTabs(ids)
            guard !pinned.isEmpty else { return }
            let space = store.spaceContaining(tabID: pinned[0]).flatMap { store.space(withID: $0) }?.name ?? ""
            showKeptToast(pinned.count == 1 ? "Pinned Tab to “\(space)”" : "Pinned \(pinned.count) Tabs to “\(space)”", systemImage: "pin.fill",
                          count: pinned.count, titleUndo: tidyTitlesIfNeeded(pinned))
            loadSelectedIfNeeded()
        }
    }

    func unpinTabs(_ ids: [UUID]) {
        let unpinned = store.unpinTabs(ids)
        guard !unpinned.isEmpty else { return }
        let space = store.spaceContaining(tabID: unpinned[0]).flatMap { store.space(withID: $0) }?.name ?? ""
        showToast(unpinned.count == 1 ? "Un-Pinned Tab from “\(space)”" : "Un-Pinned \(unpinned.count) Tabs from “\(space)”",
                  systemImage: "pin.slash")
        loadSelectedIfNeeded()
    }

    func addTabsToFavorites(_ ids: [UUID]) {
        takingFromTabGroups(ids) { [self] in
            let added = store.addTabsToFavorites(ids)
            guard !added.isEmpty else { return }
            if let undo = tidyTitlesIfNeeded(added) {
                showUndoToast(added.count == 1 ? "Added to Favorites · Title tidied" : "Added to Favorites · Titles tidied",
                              systemImage: "star.fill", undo: undo)
            }
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    func duplicateTabs(_ ids: [UUID]) {
        guard !store.duplicateTabs(ids).isEmpty else { return }
        loadSelectedIfNeeded()
    }

    // MARK: - Move

    /// Move to Space: each row keeps its section and its page, as one row's
    /// move does. A space of another session (another profile, or a container's
    /// space in the same strip) changes the rows' session, so it asks first.
    func moveItems(_ ids: [UUID], toSpace spaceID: Space.ID) {
        if store.crossesProfile(ids, toSpace: spaceID) { return requestProfileMove(ids, toSpace: spaceID) }
        takingFromTabGroups(ids) { [self] in
            guard !store.moveEntries(ids, toSpace: spaceID).isEmpty else { return }
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    // MARK: - Move to another profile

    /// Move to Profile (row menu, one row or a selection): asks once, like a
    /// space's Change Profile, for however many tabs go.
    func requestProfileMove(_ ids: [UUID], toSpace spaceID: Space.ID) {
        guard store.crossesProfile(ids, toSpace: spaceID) else { return moveItems(ids, toSpace: spaceID) }
        pendingProfileMove = SidebarProfileMove(ids: ids, spaceID: spaceID)
    }

    /// Rows moving to a space of another profile, waiting for confirmation: the rows named
    /// when it was asked that are still in the sidebar. A row closed since (a page that
    /// closed itself, another Mac, ⌘W before the window's commands went off) is no longer
    /// asked about or moved, and with no row left, or the space gone, nothing is asked:
    /// the question names what is left or goes (security, RC run condition 2, 2026-12-04).
    ///
    /// Setting it asks: the question is the key browser window's from then, and goes when
    /// that window closes (`questionAsked`).
    var pendingProfileMove: SidebarProfileMove? {
        get { askedProfileMove.flatMap(standing) }
        set {
            storeProfileMove(newValue)
            if newValue != nil { questionAsked(.profileMove) }
        }
    }

    /// The question as it is now: asked, narrowed to the rows that are left, or gone.
    private func storeProfileMove(_ move: SidebarProfileMove?) {
        if askedProfileMove != move { askedProfileMove = move }
        if move == nil { questionGone(.profileMove) }
        watchProfileMoveRows()
    }

    /// `move` as it stands now: its rows that are still in the sidebar, in the order
    /// asked; nil when none is, or when the space they were going to has gone.
    func standing(_ move: SidebarProfileMove) -> SidebarProfileMove? {
        guard store.space(withID: move.spaceID) != nil else { return nil }
        // A split's pane is a tab with no entry of its own.
        let ids = move.ids.filter { store.entry(withID: $0) != nil || store.tab(withID: $0) != nil }
        guard !ids.isEmpty else { return nil }
        var standing = move
        standing.ids = ids
        return standing
    }

    /// Stores the question as it stands each time one of its rows changes, so a row that
    /// went and comes back as itself (restored from the archive, or by another Mac) is not
    /// asked about again by itself.
    private func watchProfileMoveRows() {
        profileMoveWatch += 1
        guard let asked = askedProfileMove else { return }
        let watch = profileMoveWatch
        withObservationTracking {
            _ = standing(asked)
        } onChange: { [weak self] in
            // The change has not happened yet here.
            DispatchQueue.main.async {
                guard let self, self.profileMoveWatch == watch else { return }
                self.storeProfileMove(self.pendingProfileMove)
            }
        }
    }

    func confirmProfileMove() {
        defer { pendingProfileMove = nil }
        guard let move = pendingProfileMove else { return }
        moveItemsToProfile(move.ids, toSpace: move.spaceID, placement: move.placement)
    }

    func profileMoveMessage(_ move: SidebarProfileMove) -> (title: String, message: String, action: String) {
        let target = store.space(withID: move.spaceID)
        let destination = target.map { sessionName(of: $0.profileID) } ?? "the other profile"
        let source = move.ids.first.flatMap { store.spaceContaining(entryID: $0) }.flatMap { store.space(withID: $0) }
            .map { sessionName(of: $0.profileID) } ?? "this profile"
        let count = store.carriedTabIDs(move.ids).count
        let these = count == 1 ? "This tab" : "These \(count) tabs"
        // A container's space is named as itself: it is not a profile to the person.
        let title = target.flatMap { store.isContainer($0.profileID) ? $0.name : store.profile(withID: $0.profileID)?.name } ?? destination
        return ("Move to \(title)?",
                "\(these) will reload in \(destination). Cookies, sign-ins and site data stay in \(source), so you may need to sign in again. Back and forward history is lost.",
                "Move")
    }

    /// The rows move as Move to Space moves them (section, order, folder
    /// contents, split panes); then their pages change session as a space's
    /// do on Change Profile. The tab records carry nothing of the old profile.
    /// A drop that was asked about lands at its `placement` instead.
    func moveItemsToProfile(_ ids: [UUID], toSpace spaceID: Space.ID, placement: SidebarDropPlacement? = nil) {
        let carried = store.carriedTabIDs(ids)
        let live = Set(engineHost.allTabEngines().map(\.0))
        takingFromTabGroups(ids, to: placement.flatMap { store.parent(for: $0) }) { [self] in
            let moved = placement.map { store.moveEntries(ids, to: $0) } ?? store.moveEntries(ids, toSpace: spaceID)
            guard !moved.isEmpty else { return }
            if case .intoFolder(let folderID) = placement { store.setFolderExpanded(folderID, true) }
            reloadTabsInTheirProfile(carried.compactMap { store.tab(withID: $0) }, live: live)
        }
    }

    /// A drop that would take rows to another session (another profile, or a
    /// container's space) is Move to Space with a place: it asks first, with
    /// the same question, and the rows then land where they were dropped.
    /// Another profile's favorites take no such drop, as Move to Space has
    /// none. True: asked or refused, and nothing has moved.
    func asksBeforeProfileDrop(_ ids: [UUID], to placement: SidebarDropPlacement) -> Bool {
        guard let parent = store.parent(for: placement), store.crossesProfile(ids, to: parent) else { return false }
        guard let spaceID = store.spaceID(of: parent) else { return true }
        pendingProfileMove = SidebarProfileMove(ids: ids, spaceID: spaceID, placement: placement)
        return true
    }

    func moveItems(_ ids: [UUID], intoFolder folderID: UUID) {
        if asksBeforeProfileDrop(ids, to: .intoFolder(folderID)) { return }
        takingFromTabGroups(ids) { [self] in
            guard !store.moveEntries(ids, intoFolder: folderID).isEmpty else { return }
            store.setFolderExpanded(folderID, true)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    /// New Folder with Selection: the rows go into a new folder, named in place.
    func newFolder(withSelection ids: [UUID]) {
        guard let first = ids.first, let spaceID = store.spaceContaining(entryID: first) else { return }
        takingFromTabGroups(ids) { [self] in
            guard let folder = store.createFolder(withSelection: ids, in: spaceID) else { return }
            store.clearMultiSelection(in: store.keyWindowID)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
            beginRename(.folder(folder.id))
        }
    }

    // MARK: - Drag

    /// The rows a drop of `id` takes: every row the drag carries, in sidebar
    /// order, when it began on a selected row (`rowsForDrag`); nil for a drag
    /// of one row (the row alone, as before). The rows were fixed when the
    /// drag began, so a drop in another window, or after the selection
    /// ended, takes them all the same.
    func draggedSelection(_ id: UUID) -> [UUID]? {
        sidebarDrag?.carriedRows(draggedFrom: id)
    }

    /// Reorder: the dragged rows land before or after `targetID`, together
    /// and in order; when the target is one of them the others gather
    /// around it (`SidebarStore.moveEntries(_:relativeTo:after:)`). False:
    /// nothing moved and nothing was asked. A drag that takes a tab group's
    /// last tabs out asks first; the move then follows the answer, and this
    /// returns true.
    @discardableResult
    func moveDraggedSelection(_ ids: [UUID], relativeTo targetID: UUID, after: Bool) -> Bool {
        guard store.canDropEntries(ids, beside: targetID) else { return false }
        if asksBeforeProfileDrop(ids, to: .beside(targetID, after: after)) { return true }
        var moved = false
        let ran = takingFromTabGroups(ids, to: store.parent(of: targetID)) { [self] in
            guard let rows = store.moveEntries(ids, relativeTo: targetID, after: after), !rows.isEmpty else { return }
            moved = true
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
        return moved || !ran
    }

    /// Several dragged tabs dropped on the middle of a tab or split row
    /// (`SidebarStore.canStackEntries`): they make a split with the tab, or
    /// join the split, in order.
    func stackDraggedRows(_ ids: [UUID], onto targetID: UUID) {
        // The person's own act (see `combineIntoSplit`).
        guard store.personsGroupEdit({ store.stackEntries(ids, onto: targetID) }) != nil else { return }
        loadSelectedIfNeeded()
    }

    /// After a section's last row (pins into Pinned, unpins into Today).
    func moveDraggedSelection(_ ids: [UUID], appendingTo destination: SidebarStore.ItemDestination) {
        if asksBeforeProfileDrop(ids, to: .end(destination)) { return }
        takingFromTabGroups(ids, to: store.resolvedParent(destination)) { [self] in
            guard !store.moveEntries(ids, appendingTo: destination).isEmpty else { return }
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    // MARK: - Split View

    func canOpenInSplitView(_ ids: [UUID]) -> Bool { store.canSplit(selection: ids) }

    /// Open in Split View: two to four selected tabs become one split.
    func openInSplitView(_ ids: [UUID]) {
        guard let split = store.personsGroupEdit({ store.split(selection: ids) }) else { return }
        store.selectSplit(split.id)
        loadSelectedIfNeeded()
    }
}
