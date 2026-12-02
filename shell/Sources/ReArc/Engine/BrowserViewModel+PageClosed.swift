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
        /// A sidebar tab stays, unloaded; a window that showed it is blank.
        case tabUnloaded
        case littleArcClosed
        case peekClosed
        /// A blank page kept ready (`EngineHost.spares`) is not kept.
        case spareDropped
        /// The shell shows nothing for this engine (any more).
        case nothingShown
    }

    @discardableResult
    func pageClosed(_ engine: AnyObject, _ close: PageClose) -> ClosedPageOutcome {
        let outcome = settleClosedPage(engine, close)
        CloseLog.info("a page closed by \(close.who): \(outcome)")
        return outcome
    }

    private func settleClosedPage(_ engine: AnyObject, _ close: PageClose) -> ClosedPageOutcome {
        guard close.isTheModelsToSettle else { return .shellsOwn }
        if let window = privateWindow(showing: engine), let tab = window.tab(showing: engine) {
            closePrivateTab(tab.id, in: window, because: "its page closed")
            return .privateRowRemoved
        }
        if let id = engineHost.tabID(showing: engine) {
            tabPageClosed(id)
            return .tabUnloaded
        }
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

    /// A sidebar tab's page is gone: the tab stays where it is, unloaded, as
    /// after Unload Tab, and loads again when the person chooses it. A window
    /// that showed it goes blank and nothing is selected in its place
    /// (`SidebarStore.showBlank`): Darni never loads a tab by itself, and a
    /// page that closes itself as it loads would otherwise be loaded again
    /// each time. Its engine goes; the next page is a new engine's.
    func tabPageClosed(_ id: Tab.ID) {
        guard store.tab(withID: id) != nil else { return }
        if !store.showBlank(inWindowsShowing: id).isEmpty {
            // What follows a change of selection; with nothing selected it loads nothing.
            loadSelectedIfNeeded()
        }
        releaseEngine(for: id)
        unloadedTabIDs.insert(id)
        tabsSleptByHand.remove(id)
        taskManager.noteTabControl(.unloaded, sidebarID: id.uuidString, cause: .engine)
    }

    /// Every page whose engine reports it closed, settled as a close the
    /// shell did not ask for. After a quit or a profile close that a page's
    /// "Leave site?" stopped: the tabs closed before the answer were the
    /// shell's own closes, and the quit that would have taken their rows did
    /// not happen.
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
            pageClosed(engine, PageClose(reason: close.reason, requestedByShell: false))
        }
    }
}
