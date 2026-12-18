import Foundation
import SidebarModel

/// Engines whose page the shell can end at once, as its own release of the
/// engine ends it (Chromium: `ReArcTabClose`, forced, from the engine's deinit).
protocol LeftoverPageClosing: AnyObject {
    /// The shell id the page was made with (a tab's id for a tab's page).
    var pageShellID: UUID { get }
    /// The engine has a page open now.
    var hasOpenPage: Bool { get }
    /// A visible window shows the page now.
    var isShownInAWindow: Bool { get }
    /// Ends the page now, with no "Leave site?". False when there was none.
    @discardableResult func closeLeftoverPage() -> Bool
}

/// A page the leftover check tells apart: the engine object, and the shell id
/// it was made with (an address freed and taken again by another engine is
/// not the same page).
struct LeftoverPageKey: Hashable, Sendable {
    let object: ObjectIdentifier
    let shellID: UUID
}

/// Pages nothing of Darni's holds any more (owner, 12-18: ten mail pages kept
/// about 3 GB for up to 36 hours, listed as "Leftover page" in Darni's row).
/// See `LeftoverPageSweep` and docs/releases/next/leftover-pages.md.
extension BrowserViewModel {
    /// The last part of the automatic unload's check (`runAutoUnload`, every
    /// five minutes): first the tab engines no tab can show, then the leftover pages.
    func runLeftoverPageCheck(now: Date = Date()) {
        dropStaleTabEngines()
        closeLeftoverPages(now: now)
    }

    /// Tab engines the engine host keeps that no sidebar tab can show: its tab
    /// left the sidebar, or the engine is of another profile than its tab's now
    /// (a tab moved, a favourite's owner changed). Nothing looks them up, so tab
    /// sleep never froze or unloaded them, and the Task Manager listed their
    /// pages as leftovers. A reconcile drops them too; this check does not wait
    /// for one. A tab no space shows keeps its engine, as before.
    @discardableResult
    func dropStaleTabEngines() -> [Tab.ID] {
        let dropped = engineHost.dropStaleTabEngines { key in
            guard let tab = store.tab(withID: key.tabID) else { return true }
            return profileID(for: tab) != key.profileID
        }
        for key in dropped {
            let inSidebar = store.tab(withID: key.tabID) != nil
            tabSleepLog.write(LeftoverPageJournal.staleTabEngineDropped(key.tabID, tabIsInSidebar: inSidebar))
            // A tab that left the sidebar goes as `releaseEngine` would have let it go.
            if !inSidebar { forgetTabSleepState(key.tabID) }
        }
        return dropped.map(\.tabID)
    }

    /// The engines Darni holds on purpose: every engine of the engine host
    /// (tabs, Peeks, Little Darni windows, spares), the private windows' pages
    /// and the Developer Tools' own pages. Extension pages and the engine's
    /// own tools are left out of `livePages` by the engine's side.
    func pagesHeldByDarni() -> Set<ObjectIdentifier> {
        var held = Set(engineHost.heldEngines.map(ObjectIdentifier.init))
        for window in privateWindows.values {
            for tab in window.tabs { held.insert(ObjectIdentifier(tab.engine as AnyObject)) }
        }
        for engine in devToolsEngines.values { held.insert(ObjectIdentifier(engine as AnyObject)) }
        for toolbox in devToolsToolboxes.values { held.insert(ObjectIdentifier(toolbox.engine as AnyObject)) }
        return held
    }

    /// The pages open now that nothing of Darni's holds, by key. A page a
    /// visible window shows is not one: nobody is to lose what they look at.
    func leftoverPagesNow() -> [LeftoverPageKey: any LeftoverPageClosing] {
        guard let livePages else { return [:] }
        let held = pagesHeldByDarni()
        var leftovers: [LeftoverPageKey: any LeftoverPageClosing] = [:]
        for engine in livePages() {
            guard let page = engine as? LeftoverPageClosing, page.hasOpenPage,
                  !held.contains(ObjectIdentifier(engine as AnyObject)) else { continue }
            if page.isShownInAWindow {
                if leftoverPagesLoggedOnScreen.insert(page.pageShellID).inserted {
                    tabSleepLog.write(LeftoverPageJournal.keptOnScreen(page.pageShellID, facts(of: engine, leftoverFor: 0)))
                }
                continue
            }
            leftovers[LeftoverPageKey(object: ObjectIdentifier(engine as AnyObject), shellID: page.pageShellID)] = page
        }
        return leftovers
    }

    /// Closes the pages left over at two checks in a row, at least `grace`
    /// apart (`LeftoverPageSweep`), and returns their shell ids. Each close is
    /// the one the shell's release of the page's engine would have made: at
    /// once, with no "Leave site?" (no tab shows the page, so nobody can answer
    /// or come back to what it holds). Its renderer then ends as a closed
    /// tab's does: at once, or after the site's service worker goes idle
    /// (about 30 s, as in Chrome).
    @discardableResult
    func closeLeftoverPages(now: Date = Date(), grace: TimeInterval = LeftoverPageSweep<LeftoverPageKey>.grace) -> [UUID] {
        let leftovers = leftoverPagesNow()
        let first = leftoverPages.firstSeen
        let due = leftoverPages.due(Set(leftovers.keys), now: now, grace: grace)
        var closed: [UUID] = []
        for key in due.sorted(by: { $0.shellID.uuidString < $1.shellID.uuidString }) {
            guard let page = leftovers[key] else { continue }
            let since = first[key] ?? now
            guard page.closeLeftoverPage() else { continue }
            tabSleepLog.write(LeftoverPageJournal.closed(key.shellID, facts(of: page, leftoverFor: now.timeIntervalSince(since))))
            closed.append(key.shellID)
        }
        return closed
    }

    /// What the log says of a page: what it was, and what became of its tab.
    private func facts(of page: AnyObject, leftoverFor: TimeInterval) -> LeftoverPageJournal.Facts {
        let engine = page as? any WebEngine
        let shellID = (page as? LeftoverPageClosing)?.pageShellID
        let role: String
        switch engine?.pagePrompts.role {
        case .tab?: role = "tab"
        case .peek?: role = "peek"
        case .littleArc?: role = "little-darni"
        case .privateWindow?: role = "private"
        case nil: role = "unknown"
        }
        let tab = shellID.flatMap { store.tab(withID: $0) }
        let other = tab.flatMap { liveEngine(for: $0.id) }.map { ($0 as AnyObject) !== page } ?? false
        return LeftoverPageJournal.Facts(role: role, isSidebarTab: tab != nil, tabHasAnotherPage: other, leftoverFor: leftoverFor)
    }
}
