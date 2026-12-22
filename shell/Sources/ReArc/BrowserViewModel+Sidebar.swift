import AppKit
import SidebarModel
import SwiftUI

/// What a rename is renaming: in its row (`beginInlineRename`) or in the
/// shared alert.
enum SidebarRenameRequest: Equatable {
    case tab(Tab.ID)
    case folder(UUID)
    case space(Space.ID)

    var alertTitle: String {
        switch self {
        case .tab: return "Rename Tab"
        case .folder: return "Rename Folder"
        case .space: return "Rename Space"
        }
    }
}

/// What ✕ and ⌘W do to a tab, as `closeTabNow` decides it, and how the
/// button and the menu name that.
enum TabCloseKind: Equatable {
    /// A Today tab (or a split pane) goes to the archive.
    case archive
    /// A pinned tab goes back to its saved URL, unloaded; the row stays.
    case unloadPinned
    /// A pinned tab with no page open: Arc's ✕ takes it out of the sidebar
    /// (to the archive), as a Today tab's does.
    case removePinned
    /// A favorite is unloaded and stays in the strip.
    case unloadFavorite

    /// The row button's tooltip, in Arc's words for Today and pinned rows.
    var buttonLabel: String {
        switch self {
        case .archive: "Archive this tab"
        case .unloadPinned: "Close and Keep Pinned"
        case .removePinned: "Remove from Sidebar"
        case .unloadFavorite: "Close tab"
        }
    }

    /// Arc draws "—" on a pinned row (the row stays) and ✕ elsewhere.
    var buttonSymbol: String {
        self == .unloadPinned ? "minus" : "xmark"
    }

    /// The ⌘W item: Arc's Shortcuts list names it "Archive Tab".
    var menuTitle: String {
        self == .archive ? "Archive Tab" : "Close Tab"
    }
}

/// Destructive sidebar actions that ask first (Arc `SpaceDeletionConfiguration`,
/// `DeleteProfileDialog`).
/// Rows (one or a selection) moving to a space of another profile, waiting
/// for confirmation like a space's Change Profile.
struct SidebarProfileMove: Equatable {
    var ids: [UUID]
    var spaceID: Space.ID
    /// A drop's place in that space; nil for Move to Space, which keeps each
    /// row's section (the end of Pinned, the top of Today).
    var placement: SidebarDropPlacement?
}

/// Change Profile of a space, waiting for confirmation (Arc ConfirmInterProfileMove).
struct SpaceProfileChange: Equatable {
    var spaceID: Space.ID
    var profileID: Profile.ID
}

enum SidebarDeletionRequest: Equatable {
    case space(Space.ID)
    case folderAndContents(UUID)
    /// A profile together with the spaces it owns.
    case profile(Profile.ID)
    /// Remove Container…: the space stays, the container and its data go.
    case container(Profile.ID)
}

/// Wave 17 sidebar actions: navigation controls, favorites, folders, archive,
/// space management and the floating sidebar. Views and both menu bars
/// (SwiftUI commands on WebKit, NSMenu on Chromium) call these.
extension BrowserViewModel {

    // MARK: - Navigation (Arc's toolbar lives in the sidebar)

    /// The page navigation commands act on: the key private window's page,
    /// else the selected tab (the focused pane of a split).
    var navigationEngine: (any WebEngine)? {
        keyPrivateWindow?.engine ?? keyLittleArcEngine ?? focusedEngine
    }

    /// Back on a tab a link opened, with nothing behind it, closes the tab and
    /// returns to the tab that opened it, as in Arc (`TabOpeners`).
    func goBack() {
        if keyPrivateWindow == nil, keyLittleArcEngine == nil, store.selectedEaselRef == nil,
           let tab = store.selectedTab, returnToOpener(from: tab.id) { return }
        navigationEngine?.goBack()
    }

    /// The tab Back returns to from `tab`, closing it; nil when Back stays in the tab.
    func openerToReturnTo(from tab: Tab.ID) -> Tab.ID? {
        guard let shown = store.tab(withID: tab) else { return nil }
        let canGoBack = engineHost.engine(forTabID: tab, profileID: profileID(for: shown))?.canGoBack == true
        return tabOpeners.returnTarget(for: tab, canGoBack: canGoBack, in: store)
    }

    /// Selects the tab that opened `tab` and closes `tab`; false when Back stays in the tab.
    @discardableResult
    func returnToOpener(from tab: Tab.ID) -> Bool {
        guard let opener = openerToReturnTo(from: tab) else { return false }
        if let space = store.spaceContaining(tabID: opener), space != store.activeSpaceID { store.selectSpace(space) }
        selectTab(opener)
        closeTab(tab)
        return true
    }

    /// Back is enabled for a toolbar's page: its own history, or a tab to return to.
    func canGoBack(_ engine: (any WebEngine)?) -> Bool {
        guard let engine else { return false }
        if engine.canGoBack { return true }
        guard let tab = engineHost.tabID(showing: engine as AnyObject) else { return false }
        return openerToReturnTo(from: tab) != nil
    }
    func goForward() { navigationEngine?.goForward() }

    func reload(ignoringCache: Bool = false) {
        navigationEngine?.reload(ignoringCache: ignoringCache)
    }

    func stopLoading() { navigationEngine?.stopLoading() }

    func reloadOrStop() {
        guard let engine = navigationEngine else { return }
        if engine.isLoading {
            engine.stopLoading()
        } else {
            engine.reload(ignoringCache: false)
        }
    }

    /// Shift+Cmd+C, and Copy Link in context menus.
    func copyURL(of tabID: Tab.ID? = nil) {
        copyURL(of: tabID, format: .plain)
    }

    // MARK: - Favicons

    /// The icon a tab's rows draw: its live page's own, else its site's (nil
    /// draws the letter token). Every sidebar reader comes here (rows, splits,
    /// the mini sidebar, Favorites, hover preview, tab switcher, media strip,
    /// Task Manager), so they agree.
    func favicon(for tab: Tab) -> NSImage? {
        faviconStore.image(forTab: tab.id, url: tab.url)
    }

    /// Hands an engine's icon to the store whenever it changes, with whether
    /// an extension controls the tab (`FaviconStore.recordTabIcon`).
    func observeFavicon(of engine: any WebEngine, tabID: Tab.ID) {
        let identity = ObjectIdentifier(engine)
        guard faviconObservedEngines[tabID] != identity else { return }
        faviconObservedEngines[tabID] = identity
        recordFavicon(from: engine, tabID: tabID)
        trackFavicon(of: engine, tabID: tabID, identity: identity)
    }

    private func trackFavicon(of engine: any WebEngine, tabID: Tab.ID, identity: ObjectIdentifier) {
        withObservationTracking {
            _ = engine.faviconData
            _ = (engine as? TabDiscarding)?.isDiscarded
        } onChange: { [weak self, weak engine] in
            DispatchQueue.main.async {
                guard let self, let engine, self.faviconObservedEngines[tabID] == identity else { return }
                self.recordFavicon(from: engine, tabID: tabID)
                self.trackFavicon(of: engine, tabID: tabID, identity: identity)
            }
        }
    }

    /// Sidebar tab engines are never ephemeral, so their site icons persist.
    /// A discarded page keeps its last icon in the engine; the tab draws the
    /// one it loaded with instead.
    private func recordFavicon(from engine: any WebEngine, tabID: Tab.ID) {
        if (engine as? TabDiscarding)?.isDiscarded == true { return faviconStore.tabPageStopped(tabID) }
        faviconStore.recordTabIcon(engine.faviconData, tab: tabID, pageURL: engine.currentURL,
                                   tabURL: store.tab(withID: tabID)?.url, controlled: debuggerSessions.isDebugged(tabID))
    }

    // MARK: - Close wording

    func closeKind(of id: Tab.ID) -> TabCloseKind {
        switch store.kind(of: id) {
        case .favorite: return .unloadFavorite
        case .pinned where store.splitContaining(tabID: id) == nil: return .unloadPinned
        default: return .archive
        }
    }

    /// The row's button: as `closeKind`, except that a pinned tab with no page
    /// open shows ✕ and leaves the sidebar (Arc). ⌘W keeps `closeKind`.
    func rowCloseKind(of id: Tab.ID) -> TabCloseKind {
        let kind = closeKind(of: id)
        guard kind == .unloadPinned, store.selectedTabID != id, !canUnloadTab(id) else { return kind }
        return .removePinned
    }

    /// The row button's action (`rowCloseKind`).
    func closeTabFromRow(_ id: Tab.ID) {
        if rowCloseKind(of: id) == .removePinned { return deleteTab(id) }
        closeTab(id)
    }

    /// Whether a tab inside the folder (nested folders included) has a live
    /// page: Arc then draws dots in the folder glyph and offers Close This Folder.
    func folderHoldsOpenTab(_ id: SidebarFolder.ID) -> Bool {
        guard case .folder(let folder) = store.entry(withID: id) else { return false }
        return SidebarTree.tabs(folder.children).contains { canUnloadTab($0.id) }
    }

    /// Arc's Close This Folder: each open tab inside goes back to its saved
    /// URL, unloaded, as its own "—" would; the folder and its rows stay. A
    /// split in the folder stays too, with its panes' pages unloaded.
    func closeFolderTabs(_ id: SidebarFolder.ID) {
        guard case .folder(let folder) = store.entry(withID: id) else { return }
        for tab in SidebarTree.tabs(folder.children) where canUnloadTab(tab.id) {
            if closeKind(of: tab.id) == .unloadPinned {
                unloadPinnedTab(tab.id)
            } else if store.splitContaining(tabID: tab.id) != nil {
                // A pane has no saved URL to go back to: its page goes, its row stays (Unload Tab).
                unloadTab(tab.id)
            }
        }
    }

    /// The ⌘W item's title for the selected tab; in a key private window it
    /// closes the private tab, which is not archived: "Close Tab".
    var closeTabMenuTitle: String {
        guard keyPrivateWindow == nil else { return "Close Tab" }
        if let ids = keySelectionIDs { return closeMenuTitle(for: ids) }
        // Nothing in the window to close: ⌘W closes the window (`closeSelectedTab`).
        guard let id = store.selectedTabID else { return closeShortcutClosesWindow(in: store.keyWindowID) ? "Close Window" : "Close Tab" }
        return closeKind(of: id).menuTitle
    }

    // MARK: - Pinning and favorites

    /// How long a just-pinned row says "Double-click to rename" (Arc's drop, about 3 s).
    static let renameHintDuration: TimeInterval = 3

    /// The row's subtitle while its rename hint shows.
    func renameHintSubtitle(for id: Tab.ID, now: Date = Date()) -> String? {
        guard let hint = renameHint, hint.tabID == id,
              now.timeIntervalSince(hint.shownAt) < Self.renameHintDuration else { return nil }
        return "Double-click to rename"
    }

    func showRenameHint(for id: Tab.ID, now: Date = Date()) {
        renameHint = (id, now)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.renameHintDuration) { [weak self] in
            self?.expireRenameHint()
        }
    }

    /// Clears the hint once its time is up; a newer hint keeps its own time.
    func expireRenameHint(now: Date = Date()) {
        guard let hint = renameHint, now.timeIntervalSince(hint.shownAt) >= Self.renameHintDuration else { return }
        renameHint = nil
    }

    /// After a move or command: a tab that was not pinned and now is shows
    /// the hint. One that became pinned or a favorite has its title tidied
    /// (Max › Tidy Tab Titles); the result puts it back.
    @discardableResult
    private func noteMove(of id: UUID, was kind: Tab.Kind?) -> (() -> Void)? {
        let now = store.kind(of: id)
        if kind != .pinned, now == .pinned, store.splitContaining(tabID: id) == nil {
            showRenameHint(for: id)
        }
        let kept = (kind == .today && (now == .pinned || now == .favorite)) || (kind == .pinned && now == .favorite)
        guard kept, store.splitContaining(tabID: id) == nil else { return nil }
        return tidyTitleIfNeeded(id)
    }

    /// A drag that tidied a title says so, with Undo.
    private func noteDrag(of id: UUID, was kind: Tab.Kind?) {
        guard let undo = noteMove(of: id, was: kind) else { return }
        showUndoToast("Title tidied", systemImage: "textformat.size.smaller", undo: undo)
    }

    /// Cmd+D: pin a Today tab, unpin a pinned one.
    func togglePin(_ tabID: Tab.ID? = nil) {
        if tabID == nil, let ids = keySelectionIDs { return togglePinned(ids) }
        guard let id = tabID ?? store.selectedTabID else { return }
        let space = store.spaceContaining(tabID: id).flatMap { store.space(withID: $0) }?.name ?? ""
        switch store.kind(of: id) {
        case .today:
            // A tab group's tab leaves its group to be pinned.
            takingFromTabGroups([id]) { [self] in
                store.pinTab(id)
                let undo = noteMove(of: id, was: .today)
                showKeptToast("Pinned Tab to “\(space)”", systemImage: "pin.fill", titleUndo: undo)
                loadSelectedIfNeeded()
            }
            return
        case .pinned:
            store.unpinTab(id)
            showToast("Un-Pinned Tab from “\(space)”", systemImage: "pin.slash")
        case .favorite, nil: return
        }
        loadSelectedIfNeeded()
    }

    func addToFavorites(_ tabID: Tab.ID? = nil) {
        if tabID == nil, let ids = keySelectionIDs { return addTabsToFavorites(ids) }
        guard let id = tabID ?? store.selectedTabID else { return }
        // The engine follows the favorite's profile, which is the space's profile.
        let kind = store.kind(of: id)
        takingFromTabGroups([id]) { [self] in
            store.addToFavorites(id)
            if kind == .today || kind == .pinned, let undo = tidyTitleIfNeeded(id) {
                showUndoToast("Added to Favorites · Title tidied", systemImage: "star.fill", undo: undo)
            }
            loadSelectedIfNeeded()
        }
    }

    /// Unfavorite into the active space's pinned section.
    func moveFavoriteToPinned(_ id: Tab.ID) {
        let count = store.content(for: store.activeSpaceID).pinned.count
        store.moveItem(id, to: .section(spaceID: store.activeSpaceID, section: .pinned), index: count)
        noteMove(of: id, was: .favorite)
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
    }

    /// Move to Space (menu, command bar, or a drop on a space icon): the item
    /// keeps its section, landing at the end of Pinned or the top of Today.
    func moveTab(_ id: Tab.ID, toSpace spaceID: Space.ID) {
        moveEntry(id, toSpace: spaceID)
    }

    func moveEntry(_ id: UUID, toSpace spaceID: Space.ID) {
        // A container's space in the strip is another session: confirmed first.
        if store.crossesProfile([id], toSpace: spaceID) { return requestProfileMove([id], toSpace: spaceID) }
        takingFromTabGroups([id]) { [self] in
            guard store.moveEntry(id, toSpace: spaceID) else { return }
            // A space in another profile means another engine profile: drop the old engine.
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    // MARK: - Drag to split (wave 21)

    /// The tab a content drop splits with: the focused pane of a split, or
    /// the selected tab. Easels and favorites do not split.
    func splitDropAnchor(in window: SidebarWindowID?) -> Tab.ID? {
        guard selectedEaselRef(in: window) == nil else { return nil }
        if let split = activeSplit(in: window) { return split.focusTabID }
        return selectedTab(in: window)?.id
    }

    /// A drag of several rows offers no split zones: an edge of the page
    /// takes one pane (owner, 2026-12-02: a drop refuses what it cannot take
    /// whole; the rows stay where they were).
    func canDropToSplit(_ itemID: UUID, in window: SidebarWindowID?) -> Bool {
        guard draggedSelection(itemID) == nil, let anchor = splitDropAnchor(in: window) else { return false }
        return store.canSplit(itemID, onto: anchor)
    }

    /// A sidebar tab dropped on an edge of the page becomes a pane there.
    @discardableResult
    func dropToSplit(_ tabID: Tab.ID, edge: SplitDropEdge, in window: SidebarWindowID?) -> Bool {
        guard let anchor = splitDropAnchor(in: window),
              store.personsGroupEdit({ store.splitTab(tabID, onto: anchor, edge: edge) }) != nil else { return false }
        loadSelectedIfNeeded()
        return true
    }

    // MARK: - Split with a chosen tab

    /// Split with Current Tab (row context menu): the row's tab joins the
    /// selected tab, in its split when it has room, at the selected tab's
    /// place (in its folder or its tab group, when it is in one).
    func splitWithSelectedTab(_ tabID: Tab.ID) {
        guard let plan = splitWithSelectedTabPlan(tabID),
              store.personsGroupEdit({ store.splitTab(plan.tab, with: plan.anchor) }) != nil else { return }
        loadSelectedIfNeeded()
    }

    func canSplitWithSelectedTab(_ tabID: Tab.ID) -> Bool {
        splitWithSelectedTabPlan(tabID) != nil
    }

    /// Which tab joins which for Split with Current Tab on `tabID`'s row; nil
    /// when the item is not offered. One rule, inside tab groups and outside
    /// them: the store's own for two tabs sharing a split (`canSplit`, which
    /// a drop on the page's edge asks too): plain tabs of one space and one
    /// profile, no favorites, no pane of another split, room in the split.
    /// - The row's tab joins the selected tab. When the selected tab is in a
    ///   group, the split is made in that group and the row's tab joins the
    ///   group as a pane.
    /// - When only the row's tab is in a group, it is the other way round:
    ///   the selected tab joins the row's tab, where that one is, in its
    ///   group. A group's tab never leaves its group by this command (the
    ///   store refuses a group's tab as a pane of a split outside its group).
    /// Until 2026-12-04 the item was hidden whenever either tab was a group's
    /// (seen on screen, item 2 of the splits-in-groups list).
    func splitWithSelectedTabPlan(_ tabID: Tab.ID) -> (tab: Tab.ID, anchor: Tab.ID)? {
        guard let selected = store.selectedTabID, selected != tabID else { return nil }
        if store.canSplit(tabID, onto: selected) { return (tabID, selected) }
        if store.tabGroupID(holding: tabID) != nil, store.tabGroupID(holding: selected) == nil,
           store.canSplit(selected, onto: tabID) {
            return (selected, tabID)
        }
        return nil
    }

    // MARK: - Pinned tabs (saved URL)

    /// Reset Tab to Original URL; a live engine goes back right away.
    func resetTabToSavedURL(_ tabID: Tab.ID? = nil) {
        guard let id = tabID ?? store.selectedTabID, store.resetTabToSavedURL(id) else { return }
        reloadReset([id])
    }

    /// Reset all tabs in this Space.
    func resetPinnedTabs() {
        reloadReset(store.resetPinnedTabs())
    }

    func updateSavedURLToCurrent(_ tabID: Tab.ID? = nil) {
        guard let id = tabID ?? store.selectedTabID else { return }
        store.updateSavedURLToCurrent(id)
    }

    private func reloadReset(_ ids: [Tab.ID]) {
        for id in ids {
            guard let tab = store.tab(withID: id),
                  let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab)) else { continue }
            engine.load(tab.url)
        }
        loadSelectedIfNeeded()
    }

    // MARK: - Cmd+1…9

    func selectItem(atPosition number: Int) {
        // ⌘1…⌘9 in a private window are its own tabs.
        if let window = keyPrivateWindow { return window.selectTab(atPosition: number) }
        PerfSignposts.interaction(.tabSwitch, "position \(number)")
        guard store.selectItem(atPosition: number) != nil else { return }
        loadSelectedIfNeeded()
    }

    // MARK: - Clear Today

    /// Clear Unpinned Tabs: archives the active space's Today tabs; Undo puts them back.
    func clearTodayTabs() {
        let cleared = store.clearTodayTabs()
        guard !cleared.isEmpty else { return }
        cleared.forEach(releaseEngine(for:))
        lastClearedTabIDs = cleared
        loadSelectedIfNeeded()
    }

    func undoClearTodayTabs() {
        let ids = lastClearedTabIDs
        lastClearedTabIDs = []
        guard !store.restoreClearedTabs(ids).isEmpty else { return }
        loadSelectedIfNeeded()
    }

    // MARK: - Mute

    /// The speaker on a row: mutes an audible tab, unmutes a muted one.
    func toggleMute(_ tabID: Tab.ID) {
        guard let tab = store.tab(withID: tabID) else { return }
        if tabMuteModel.isUserMuted(tabID) {
            engineHost.setMuted(false, forTabID: tabID, profileID: profileID(for: tab))
            tabMuteModel.markUserUnmuted(tabID)
        } else {
            muteTab(tabID)
        }
    }

    func isUserMuted(_ tabID: Tab.ID) -> Bool {
        tabMuteModel.isUserMuted(tabID)
    }

    // MARK: - Drag and drop

    /// A drag that takes a tab group's last tab out asks first
    /// (`takingFromTabGroups`); a move inside the group does not.
    func moveItem(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        if asksBeforeProfileDrop([id], to: .beside(targetID, after: after)) { return }
        let kind = store.kind(of: id)
        takingFromTabGroups([id], to: store.parent(of: targetID)) { [self] in
            guard store.moveItem(id, relativeTo: targetID, after: after) else { return }
            noteDrag(of: id, was: kind)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    func moveItem(_ id: UUID, to destination: SidebarStore.ItemDestination, index: Int) {
        if asksBeforeProfileDrop([id], to: .at(destination, index: index)) { return }
        let kind = store.kind(of: id)
        takingFromTabGroups([id], to: store.resolvedParent(destination)) { [self] in
            guard store.moveItem(id, to: destination, index: index) else { return }
            noteDrag(of: id, was: kind)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    /// Links dropped on a sidebar row from a page or another app: Today tabs
    /// placed before or after that row, in drop order; the first is shown.
    @discardableResult
    func openDroppedURLs(_ urls: [URL], relativeTo targetID: UUID, after: Bool) -> [Tab.ID] {
        let tabs = makeDroppedTabs(urls)
        var anchor = targetID, placeAfter = after
        for tab in tabs {
            _ = store.moveItem(tab.id, relativeTo: anchor, after: placeAfter)
            anchor = tab.id
            placeAfter = true
        }
        return showDroppedTabs(tabs)
    }

    /// Links dropped after a section's last row (or on an empty section).
    @discardableResult
    func openDroppedURLs(_ urls: [URL], appendingTo destination: SidebarStore.ItemDestination) -> [Tab.ID] {
        let tabs = makeDroppedTabs(urls)
        for tab in tabs {
            let count = store.entries(in: store.resolvedParent(destination)).filter { $0.id != tab.id }.count
            _ = store.moveItem(tab.id, to: destination, index: count)
        }
        return showDroppedTabs(tabs)
    }

    /// Links dropped at a container's first place (the list's own drop area:
    /// New Tab, the room above a section's first row).
    @discardableResult
    func openDroppedURLs(_ urls: [URL], toStartOf destination: SidebarStore.ItemDestination) -> [Tab.ID] {
        let tabs = makeDroppedTabs(urls)
        for (index, tab) in tabs.enumerated() { _ = store.moveItem(tab.id, to: destination, index: index) }
        return showDroppedTabs(tabs)
    }

    private func makeDroppedTabs(_ urls: [URL]) -> [Tab] {
        SidebarURLDrop.tabURLs(from: urls, engine: engineHost.navigationSchemes).map {
            store.addTab(kind: .today, title: SidebarURLDrop.placeholderTitle(for: $0), url: $0)
        }
    }

    private func showDroppedTabs(_ tabs: [Tab]) -> [Tab.ID] {
        guard let first = tabs.first else { return [] }
        reconcileEngineOwnership()
        selectTab(first.id)
        return tabs.map(\.id)
    }

    /// Drop onto a folder row: append to the folder and open it.
    func moveItem(_ id: UUID, intoFolder folderID: UUID) {
        if asksBeforeProfileDrop([id], to: .intoFolder(folderID)) { return }
        let count = store.folder(withID: folderID)?.children.count ?? 0
        let kind = store.kind(of: id)
        takingFromTabGroups([id]) { [self] in
            guard store.moveItem(id, to: .folder(folderID), index: count) else { return }
            noteDrag(of: id, was: kind)
            store.setFolderExpanded(folderID, true)
            loadSelectedIfNeeded()
        }
    }

    // MARK: - Folders

    @discardableResult
    func newFolder(containing ids: [UUID] = [], parentFolderID: UUID? = nil) -> SidebarFolder? {
        guard let folder = store.createFolder(parentFolderID: parentFolderID, containing: ids) else { return nil }
        beginRename(.folder(folder.id))
        return folder
    }

    func deleteFolder(_ id: UUID, keepingChildren: Bool) {
        let removed = store.deleteFolder(id, keepingChildren: keepingChildren)
        removed.forEach(releaseEngine(for:))
        loadSelectedIfNeeded()
    }

    // MARK: - Tabs

    func duplicateTab(_ tabID: Tab.ID? = nil) {
        if tabID == nil, let ids = keySelectionIDs { return duplicateTabs(ids) }
        guard let id = tabID ?? store.selectedTabID, let copy = store.duplicateTab(id) else { return }
        store.selectTab(copy.id)
        loadSelectedIfNeeded()
    }

    /// Archive Tab (Arc keywords "Exit Tab; Unload; Close").
    func archiveTab(_ tabID: Tab.ID? = nil) {
        if tabID == nil, let ids = keySelectionIDs { return archiveTabs(ids) }
        guard let id = tabID ?? store.selectedTabID else { return }
        takingFromTabGroups([id], closing: true) { [self] in
            guard store.archiveTab(id) != nil else { return }
            releaseEngine(for: id)
            loadSelectedIfNeeded()
        }
    }

    // MARK: - Rename and delete prompts

    func beginRename(_ request: SidebarRenameRequest) {
        if beginInlineRename(request) { return }
        switch request {
        case .tab(let id):
            guard let tab = store.tab(withID: id) else { return }
            pendingRenameText = tab.displayTitle
        case .folder(let id):
            guard let folder = store.folder(withID: id) else { return }
            pendingRenameText = folder.title
        case .space(let id):
            guard let space = store.space(withID: id) else { return }
            pendingRenameText = space.name
        }
        pendingRename = request
    }

    func commitRename() {
        defer { pendingRename = nil }
        switch pendingRename {
        case .tab(let id): store.renameTab(id, to: pendingRenameText)
        case .folder(let id): store.renameFolder(id, to: pendingRenameText)
        case .space(let id): store.renameSpace(id, to: pendingRenameText)
        case nil: break
        }
    }

    var pendingDeletionMessage: (title: String, message: String, action: String) {
        switch pendingDeletion {
        case .space(let id):
            let space = store.space(withID: id)
            let content = store.content(for: id)
            let count = SidebarTree.tabs(content.pinned + content.today).count
            let container = spaceDeletionContainerNote(id)
            return ("Delete “\(space?.name ?? "Space")”?",
                    "The space and its \(count) pinned and Today tab\(count == 1 ? "" : "s") are deleted.\(container) This cannot be undone.",
                    "Delete Space")
        case .folderAndContents(let id):
            let count = store.folder(withID: id).map { SidebarTree.tabs($0.children).count } ?? 0
            return ("Delete “\(store.folder(withID: id)?.title ?? "Folder")” and its tabs?",
                    "\(count) tab\(count == 1 ? "" : "s") move to the Archive.",
                    "Delete Folder")
        case .profile(let id):
            let profile = store.profile(withID: id)
            let count = store.spaces(listedIn: id).count
            // Archived spaces go too; the dialog counts them.
            let archived = store.archivedSpaces(in: id).count
            let spaces = "\(count) space\(count == 1 ? "" : "s")"
                + (archived == 0 ? "" : ", \(archived) archived space\(archived == 1 ? "" : "s")")
            // Its containers go with it; the dialog names them by their spaces.
            let containers = store.containers(of: id).map { "“\(store.spaces(in: $0.id).first?.name ?? $0.name)”" }
            let alongside = containers.isEmpty ? "" : containers.count == 1
                ? " Its container for \(containers[0]) and the container's sign-ins go too."
                : " Its containers for \(ListFormatter.localizedString(byJoining: containers)) and their sign-ins go too."
            // The dialog says what happens: a container on the startup folder keeps its data (S-07).
            let message = profileKeepsDataOnDelete?(id) == true
                ? "Its \(spaces) and favorites are deleted.\(alongside) Its browsing data stays on this Mac: it is in the first profile's folder, which Darni never removes. This cannot be undone."
                : "Its \(spaces), favorites and browsing data are deleted.\(alongside) This cannot be undone."
            return ("Delete “\(profile?.name ?? "Profile")”?", message, "Delete Profile")
        case .container(let id):
            return containerRemovalMessage(id)
        case nil:
            return ("", "", "")
        }
    }

    func confirmPendingDeletion() {
        defer { pendingDeletion = nil }
        switch pendingDeletion {
        case .space(let id): deleteSpace(id)
        case .folderAndContents(let id): deleteFolder(id, keepingChildren: false)
        case .profile(let id): deleteProfile(id, deletingSpaces: true)
        case .container(let id): removeContainer(id)
        case nil: break
        }
    }

    // MARK: - Space profile (wave 21)

    /// Asks before moving a space to another profile; does nothing when the
    /// move is not allowed.
    func requestSpaceProfileChange(_ spaceID: Space.ID, to profileID: Profile.ID) {
        guard store.profileChangeBlocker(forSpace: spaceID, to: profileID) == nil else { return }
        pendingSpaceProfileChange = SpaceProfileChange(spaceID: spaceID, profileID: profileID)
    }

    func spaceProfileChangeMessage(_ change: SpaceProfileChange) -> (title: String, message: String, action: String) {
        if store.profileChangeKeepsStorage(forSpace: change.spaceID) { return containerMoveMessage(change) }
        let space = store.space(withID: change.spaceID)
        let source = space.flatMap { store.profile(withID: $0.profileID) }
        let destination = store.profile(withID: change.profileID)
        let content = store.content(for: change.spaceID)
        let count = SidebarTree.tabs(content.pinned + content.today).count
        let tabs = "\(count) tab\(count == 1 ? "" : "s")"
        return ("Move “\(space?.name ?? "Space")” to \(destination?.name ?? "Profile")?",
                "Its \(tabs) reload in \(destination?.name ?? "the new profile"). Cookies, sign-ins and site data stay in \(source?.name ?? "the old profile"), so you may need to sign in again. Back and forward history is lost.",
                "Move Space")
    }

    func confirmSpaceProfileChange() {
        defer { pendingSpaceProfileChange = nil }
        guard let change = pendingSpaceProfileChange else { return }
        changeSpaceProfile(change.spaceID, to: change.profileID)
    }

    /// Moves the space, then swaps its tabs' engines for ones on the new
    /// profile's storage: `reconcileEngineOwnership` closes engines keyed to
    /// the old profile, and loading creates fresh ones at each tab's URL.
    @discardableResult
    func changeSpaceProfile(_ spaceID: Space.ID, to profileID: Profile.ID) -> SpaceProfileChangeError? {
        let live = Set(engineHost.allTabEngines().map(\.0))
        let keepsStorage = store.profileChangeKeepsStorage(forSpace: spaceID)
        if let error = store.changeProfile(ofSpace: spaceID, to: profileID) { return error }
        // A container's space took its container along: same storage, same pages.
        if !keepsStorage { reloadSpaceAfterProfileChange(spaceID, live: live) }
        return nil
    }

    /// Explicitly creating a container also reloads this space's pages in its fresh session.
    func createContainerForSpace(_ spaceID: Space.ID) {
        let live = Set(engineHost.allTabEngines().map(\.0))
        guard let container = store.createContainer(forSpace: spaceID) else { return }
        reloadSpaceAfterProfileChange(spaceID, live: live)
        alignContainerSearchEngine(container.id)
    }

    /// `live`: the tabs that had a page before the change. Those reload now
    /// in the new container; the rest load there when first shown.
    func reloadSpaceAfterProfileChange(_ spaceID: Space.ID, live: Set<Tab.ID>) {
        reloadTabsInTheirProfile(SidebarTree.tabs(store.content(for: spaceID).pinned + store.content(for: spaceID).today), live: live)
    }

    /// Tabs whose profile changed (their space's, or a move to another
    /// profile's space): every engine, subscription and boost session of the
    /// old profile goes, and the tabs that had a page load it again in the
    /// new profile's storage.
    func reloadTabsInTheirProfile(_ tabs: [Tab], live: Set<Tab.ID>) {
        for tab in tabs {
            let id = tab.id
            // A boost editing session belonged to the closed engine.
            boostEditorDraftByTab[id] = nil
            boostSessionApplyByTab[id] = nil
            lastPickedSnapshotByTab[id] = nil
            boostSelectorFingerprintByTab[id] = nil
            // Its thumbnail shows the page as the old profile or container saw it.
            TabThumbnails.shared.remove(id)
            // Clear subscriptions and page identity caches as well as the engine:
            // they are keyed by tab UUID, which survives a profile change.
            releaseEngine(for: id)
        }
        reconcileEngineOwnership()
        // Reload every live tab, including background tabs and split panes. No
        // page may keep running against the previous container after reassignment.
        for tab in tabs where live.contains(tab.id) {
            let engine = engineHost.engine(for: tab, profileID: profileID(for: tab))
            configureLinkPeek(on: engine, tab: tab)
            engine.load(tab.url)
            syncBoosts(for: tab)
        }
        loadSelectedIfNeeded()
    }

    // MARK: - Spaces

    /// Moves a space within its profile (switcher drag, Spaces menu).
    func moveSpace(_ id: Space.ID, toIndex index: Int) {
        store.moveSpace(id, toIndex: index)
    }

    /// One place left or right within its profile (a Library card's menu and handle).
    func moveSpace(_ id: Space.ID, by offset: Int) {
        store.moveSpace(id, by: offset)
    }

    /// Move Space Left / Right in the Spaces menu.
    func moveActiveSpace(by offset: Int) {
        moveSpace(store.activeSpaceID, by: offset)
    }

    /// Deletes a space and its tabs, then drops their engines. A container's
    /// only space takes the container and its data with it: nothing would list it.
    func deleteSpace(_ id: Space.ID) {
        let container = containerDeletedWithSpace(id)
        guard store.removeSpace(id) else { return }
        if let container { deleteProfile(container) }
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        // Arc: "Space deleted! Use ⌘Z to undo." ReArc has no undo for it yet.
        showToast("Space deleted", systemImage: "trash")
    }

    var canDeleteSpaces: Bool { store.visibleSpaces.count > 1 }

    /// What a space delete says of its container: a container's only space
    /// takes the container along (`deleteSpace`, `deleteArchivedSpace`).
    func spaceDeletionContainerNote(_ id: Space.ID) -> String {
        containerDeletedWithSpace(id).map { profileKeepsDataOnDelete?($0) == true
            ? " Its container goes too; the container's browsing data stays on this Mac, in the first profile's folder."
            : " Its container's cookies, sign-ins and site data are deleted too." } ?? ""
    }

    // MARK: - Archive Space

    /// Archive Space: the space leaves every list, kept exactly as it was, and
    /// its pages close as a deleted space's do. Undo puts it back and returns to it.
    func archiveSpace(_ id: Space.ID) {
        let wasActive = store.activeSpaceID == id
        guard store.archiveSpace(id) == nil else { return }
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        let toast: () -> Void = { [weak self] in
            self?.showUndoToast("Space archived", systemImage: "archivebox") { [weak self] in
                self?.restoreArchivedSpace(id, switching: wasActive)
            }
        }
        // Set in the same pass as the space switch, the card dropped it
        // (785: no Undo when archiving the space you are on).
        if wasActive { DispatchQueue.main.async { toast() } } else { toast() }
    }

    func canArchiveSpace(_ id: Space.ID) -> Bool {
        store.archiveBlocker(forSpace: id) == nil
    }

    /// Settings › Profiles › Archived Spaces › Restore, and the toast's Undo.
    func restoreArchivedSpace(_ id: Space.ID, switching: Bool = true) {
        guard store.restoreArchivedSpace(id) == nil else { return }
        if switching { selectSpace(id) }
    }

    /// Settings › Profiles › Archived Spaces › Delete…, once confirmed. A
    /// container's space takes its container along, as `deleteSpace` does.
    func deleteArchivedSpace(_ id: Space.ID) {
        guard store.space(withID: id)?.isArchived == true else { return }
        let container = containerDeletedWithSpace(id)
        guard store.removeSpace(id) else { return }
        if let container { deleteProfile(container) }
        showToast("Space deleted", systemImage: "trash")
    }

    /// Why Archive Space is unavailable, in the command bar's words.
    static func archiveRefusal(_ error: SpaceArchiveError) -> String {
        switch error {
        case .lastSpace: return "The last space cannot be archived"
        case .alreadyArchived, .notArchived, .spaceNotFound: return "This space cannot be archived"
        }
    }

    // MARK: - Archive

    func restoreArchivedTab(_ id: Tab.ID) {
        guard let tab = store.restoreArchivedTab(id) else { return }
        engineHost.engine(for: tab, profileID: profileID(for: tab)).load(tab.url)
        loadSelectedIfNeeded()
    }

    func setAutoArchiveThreshold(_ threshold: AutoArchiveThreshold) {
        store.setAutoArchiveThreshold(threshold)
        runAutoArchive()
    }

    /// Keep from Auto-Archive / Allow Auto-Archive for `ids`; with none, for
    /// the key window's selection, else the selected tab (the Tab menu and
    /// the command bar). Nil when no row is a plain Today tab.
    func keepFromAutoArchiveChoice(_ ids: [UUID]? = nil) -> AutoArchiveKeepChoice? {
        store.autoArchiveKeepChoice(for: autoArchiveKeepRows(ids))
    }

    /// Does what `keepFromAutoArchiveChoice` says. A tab let go again waits
    /// for the next check of the clock like any other.
    @discardableResult
    func toggleKeepFromAutoArchive(_ ids: [UUID]? = nil) -> AutoArchiveKeepChoice? {
        store.toggleKeptFromAutoArchive(for: autoArchiveKeepRows(ids))
    }

    /// The rows Keep from Auto-Archive is about: `ids`, else the key window's
    /// selection, else the selected tab. The menu's title and its action read
    /// the same rows.
    private func autoArchiveKeepRows(_ ids: [UUID]?) -> [UUID] {
        ids ?? keySelectionIDs ?? [store.selectedTabID].compactMap { $0 }
    }

    /// Archives idle Today tabs and drops their engines.
    func runAutoArchive() {
        // A tab with a media session or a call is in use, however long ago it was shown.
        // So is a tab whose page shares something, and a tab that is being shared.
        let inUse = Set(mediaStateByTab.filter(\.value.hasSession).keys).union(captureStateByTab.keys)
            .union(screenShares.capturers).union(screenShareMarkedTabs)
        let archived = store.autoArchiveIdleTodayTabs(sparing: inUse)
        guard !archived.isEmpty else { return }
        archived.forEach(releaseEngine(for:))
        loadSelectedIfNeeded()
    }

    /// Checks every five minutes (auto-archive's shortest threshold is 12
    /// hours, the tab unload's 30 minutes, the freeze's 15).
    func startAutoArchiveTimer() {
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            self?.runAutoArchive()
            self?.runLittleArcAutoArchive()
            self?.runAutoUnload()
            self?.runAutoFreeze()
            self?.continueMemoryPressureIfStillLow()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoArchiveTimer?.invalidate()
        autoArchiveTimer = timer
    }

}

extension BrowserViewModel {
    /// Spaces > Appearance: the active space's light or dark look (synced
    /// with its style).
    func setSpaceAppearance(_ appearance: SpaceAppearance, spaceID: Space.ID? = nil) {
        let id = spaceID ?? store.activeSpaceID
        guard var theme = store.space(withID: id)?.theme else { return }
        theme.appearance = appearance
        store.setSpaceTheme(id, theme: theme)
    }
}

extension BrowserViewModel {
    /// File > Import Bookmarks from HTML File…: the file every browser
    /// exports, as a new space of pinned tabs and folders.
    func importBookmarksFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a bookmarks file exported from Safari, Chrome, Firefox or another browser."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let html = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
            let name = url.deletingPathExtension().lastPathComponent
            if let problem = self.importBookmarks(fromHTML: html, spaceName: name) {
                self.showToast(problem, systemImage: "exclamationmark.triangle")
            }
        }
    }

    /// Imports into a new space and shows it; returns why nothing was imported.
    @discardableResult
    func importBookmarks(fromHTML html: String, spaceName: String) -> String? {
        guard BookmarkHTMLImport.isBookmarkFile(html) else { return "That file is not a bookmarks export" }
        guard let result = store.importBookmarks(BookmarkHTMLImport.parse(html), spaceName: spaceName) else {
            return "The file has no web bookmarks"
        }
        selectSpace(result.space.id)
        showToast("Imported \(result.tabs) bookmark\(result.tabs == 1 ? "" : "s") into \(result.space.name)", systemImage: "square.and.arrow.down")
        return nil
    }
}
