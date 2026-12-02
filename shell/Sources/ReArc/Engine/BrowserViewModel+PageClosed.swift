import Foundation
import SidebarModel

/// What the shell shows for a page that closed without the shell asking
/// (`PageClose.isTheModelsToSettle`): an extension's `tabs.remove`, the
/// page's own `window.close()`, the engine.
///
/// The engine keeps a closed page closed (`EngineTabLifetime`), so every such
/// close is settled here, once: until 1741 only a private page's own
/// `window.close()` was, and every other close left a row whose engine made
/// itself a new, blank tab in the same profile the next time its view was
/// laid out (PK-01).
extension BrowserViewModel {
    enum ClosedPageOutcome: Equatable {
        /// The shell's own close: whoever asked settles it.
        case shellsOwn
        /// A private window's row went, as with ⌘W; the last one takes the window and its session.
        case privateRowRemoved
        /// An unpinned sidebar tab's row went, as with an ordinary close of the tab.
        case tabClosed
        /// A kept sidebar tab (pinned, a Favourite, a tab group's) stays, unloaded; a window that showed it is blank.
        case tabUnloaded
        case littleArcClosed
        case peekClosed
        /// A blank page kept ready (`EngineHost.spares`) is not kept.
        case spareDropped
        /// The shell shows nothing for this engine (any more).
        case nothingShown
    }

    /// `keepingTabRows`: every sidebar tab keeps its row, unloaded (`settleClosedPages`).
    @discardableResult
    func pageClosed(_ engine: AnyObject, _ close: PageClose, keepingTabRows: Bool = false) -> ClosedPageOutcome {
        let outcome = settleClosedPage(engine, close, keepingTabRows: keepingTabRows)
        CloseLog.info("a page closed by \(close.who): \(outcome)")
        return outcome
    }

    private func settleClosedPage(_ engine: AnyObject, _ close: PageClose, keepingTabRows: Bool) -> ClosedPageOutcome {
        guard close.isTheModelsToSettle else { return .shellsOwn }
        if let window = privateWindow(showing: engine), let tab = window.tab(showing: engine) {
            closePrivateTab(tab.id, in: window, because: "its page closed")
            return .privateRowRemoved
        }
        if let id = engineHost.tabID(showing: engine) { return tabPageClosed(id, keepingRow: keepingTabRows) }
        if let window = littleArcWindow(showing: engine) {
            littleArcPageClosed(window.id)
            return .littleArcClosed
        }
        if let peek = peekEngine, peek === engine {
            dismissPeek()
            return .peekClosed
        }
        return engineHost.dropSpare(engine) ? .spareDropped : .nothingShown
    }

    /// A sidebar tab's page is gone without the shell: what Chrome and Arc do with the tab.
    ///
    /// An unpinned tab loses its row (`rowGoesWithItsPage`), as with an ordinary close of it:
    /// a sign-in tab that calls `window.close()` when it is done, a tab an extension removed.
    /// A tab the person keeps (pinned, a Favourite, a tab group's) keeps its row, unloaded.
    /// Either way the closed page is not loaded again, and its engine goes: the tab's next
    /// page, if it has one, is a new engine's.
    @discardableResult
    func tabPageClosed(_ id: Tab.ID, keepingRow: Bool = false) -> ClosedPageOutcome {
        guard store.tab(withID: id) != nil else { return .nothingShown }
        guard !keepingRow, rowGoesWithItsPage(id) else {
            unloadTabWhosePageClosed(id)
            return .tabUnloaded
        }
        closeTabWhosePageClosed(id)
        return .tabClosed
    }

    /// Whether a tab's row goes with a page that closed by itself: a Today tab, or a pane of
    /// a Today split. Not a pinned tab or a pane of a pinned split, nor a Favourite: those are
    /// kept, as ⌘W keeps them. Nor a tab of a tab group: a group is kept too (it may be
    /// pinned, and shows in other spaces), and the last tab of one goes only when the person
    /// has said the group may go.
    func rowGoesWithItsPage(_ id: Tab.ID) -> Bool {
        guard store.tabGroupID(holding: id) == nil else { return false }
        if let split = store.splitContaining(tabID: id)?.split { return store.locateSplit(split.id)?.section == .unpinned }
        return store.kind(of: id) == .today
    }

    /// The row goes as with an ordinary close of the tab (`deleteTabNow`: to the archive and
    /// ⇧⌘T, the usual next tab selected and shown). When the tab is the one the key window
    /// shows and the tab that opened it is still there, the window shows that one instead,
    /// as Back from a link-opened tab does (`returnToOpener`), and as Chrome does when a
    /// popup tab closes itself.
    private func closeTabWhosePageClosed(_ id: Tab.ID) {
        if store.selectedTabID == id, store.splitContaining(tabID: id) == nil,
           let opener = tabOpeners.opener(of: id), store.tab(withID: opener) != nil {
            if let space = store.spaceContaining(tabID: opener), space != store.activeSpaceID { store.selectSpace(space) }
            selectTab(opener)
        }
        deleteTabNow(id)
    }

    /// The tab stays where it is, unloaded, as after Unload Tab, and loads again when the
    /// person chooses it. A window that showed it goes blank and nothing is selected in its
    /// place (`SidebarStore.showBlank`): Darni never loads a tab by itself.
    private func unloadTabWhosePageClosed(_ id: Tab.ID) {
        if !store.showBlank(inWindowsShowing: id).isEmpty {
            // What follows a change of selection; with nothing selected it loads nothing.
            loadSelectedIfNeeded()
        }
        releaseEngine(for: id)
        unloadedTabIDs.insert(id)
        tabsSleptByHand.remove(id)
        taskManager.noteTabControl(.unloaded, sidebarID: id.uuidString, cause: .engine)
    }

    /// Every page whose engine reports it closed, settled. After a quit or a
    /// profile close that a page's "Leave site?" stopped: the tabs closed
    /// before the answer were the shell's own closes, and the quit that would
    /// have ended with them did not happen. A private row whose page is gone
    /// goes. A sidebar tab keeps its row, unloaded, an unpinned one too: its
    /// page did not close itself, and nobody asked for the tab to go.
    func settleClosedPages() {
        var closed: [(AnyObject, PageClose)] = []
        func collect(_ engine: any WebEngine) {
            if let close = (engine as? PageCloseReporting)?.closedPage { closed.append((engine, close)) }
        }
        privateWindows.values.flatMap(\.tabs).forEach { collect($0.engine) }
        engineHost.allTabEngines().forEach { collect($0.2) }
        store.littleArcLiveWindows.compactMap { engineHost.existingLittleArcEngine($0.id, profileID: $0.profileID) }.forEach(collect)
        if let peek = peekEngine { collect(peek) }
        engineHost.spareEngines.forEach { collect($0.engine) }
        for (engine, close) in closed {
            pageClosed(engine, PageClose(reason: close.reason, requestedByShell: false), keepingTabRows: true)
        }
    }
}
