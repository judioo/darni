import Foundation
import SidebarModel

/// What a Little Darni's expansion for a new page did: the tab its page became
/// and the space both pages are in, and the new page's tab (nil when the
/// caller could not make it).
struct LittleArcExpansion {
    let pageTab: Tab.ID
    let space: Space.ID
    let newTab: Tab?
}

/// A link in Little Darni that opens a new page or tab: target=_blank,
/// window.open, a popup, ⌘-click, ⇧⌘-click, the page menu's new tab (owner bug
/// 12-15: WhatsApp's button did nothing in Little Darni and put a tab, one per
/// click, in the browser window behind it). The window expands into the last
/// focused browser window as Open in does, and the new page opens there, in
/// front. A link that navigates the window's own page is not this: it stays,
/// and a link the person sends to another Little Darni (⇧-click, ⌥⌘-click, Open
/// Link in Little Darni) opens one, as before.
extension BrowserViewModel {
    /// The live Little Darni window whose page asks through `prompts`, if any.
    func littleArcWindow(prompting prompts: PagePromptCenter) -> LittleArcWindow? {
        guard prompts.role == .littleArc else { return nil }
        return store.littleArcLiveWindows.first {
            engineHost.existingLittleArcEngine($0.id, profileID: $0.profileID)?.pagePrompts === prompts
        }
    }

    /// The Little Darni window whose page made new contents of `profileID`.
    /// When the engine names the opener (`namesOpener`), that page's window, if
    /// it is a Little Darni's. A target=_blank link is noopener and names
    /// none: the engine adopts contents only on a user gesture, and the
    /// gesture was in the key window, so it is the key Little Darni's when that
    /// window is of the contents' profile. Nil: not a Little Darni's page.
    func littleArcWindowOpening(opener: AnyObject?, namesOpener: Bool, profileID: Profile.ID) -> LittleArcWindow.ID? {
        if namesOpener { return opener.flatMap(littleArcWindow(showing:))?.id }
        guard let id = keyLittleArcID, store.littleArcWindow(withID: id)?.profileID == profileID else { return nil }
        return id
    }

    /// Little Darni window `id`'s page opened a new page. The window expands:
    /// its page becomes a Today tab in a space of its own profile, the active
    /// space when it is one (where Open in puts it), and keeps its engine, so
    /// its history, its form and a popup's opener stay as they were (as a
    /// Peek's page does when it expands). `makePage` then makes the new page's
    /// tab in that space with the page's tab as its opener; it is selected,
    /// and the last focused browser window comes to the front with both (a
    /// new browser window opens when none is open). No other window gains a
    /// tab. Nil, and nothing changes, when the window is gone or its profile
    /// has no space: the caller then goes on as before.
    @discardableResult
    func expandLittleArc(_ id: LittleArcWindow.ID,
                         forNewPage makePage: (_ space: Space.ID, _ opener: Tab.ID) -> Tab?) -> LittleArcExpansion? {
        guard let record = store.littleArcWindow(withID: id),
              let space = store.space(forNewTabIn: record.profileID, preferring: store.activeSpaceID) else { return nil }
        // The last focused browser window: Little Darni never becomes it.
        let target = store.keyWindowID
        let engine = engineHost.existingLittleArcEngine(id, profileID: record.profileID)
        if let engine, let url = liveLittleArcURL(id, profileID: record.profileID) {
            store.updateLittleArcWindow(id: id, title: engine.pageTitle.flatMap { $0.isEmpty ? nil : $0 }, url: url)
        }
        // The tab takes the window's id, its page's shell identity, so the page moves as it is.
        guard let pageTab = store.promoteLittleArcToTab(id: id, into: space, tabID: id) else { return nil }
        engineHost.removeLittleArc(id, profileID: record.profileID)
        if let engine, profileID(for: pageTab) == record.profileID {
            (engine as? EngineRoleRetagging)?.retag(as: .tab)
            engineHost.adopt(engine, for: pageTab, profileID: record.profileID)
            configureLinkPeek(on: engine, tab: pageTab)
            // Its commits, title and icon are the tab's from here.
            syncBoosts(for: pageTab)
        }
        let newTab = makePage(space, pageTab.id)
        if let newTab {
            // Back with nothing behind the new page returns to the Little Darni page.
            tabOpeners.record(newTab.id, openedBy: pageTab.id)
            store.selectTab(newTab.id)
        }
        cancelLittleArcOpenIn(for: id)
        littleDarniKeyboardAsks[id] = nil
        littleDarniLinkArrivals[id] = nil
        littleArcWindowHandedOver(id, profileID: record.profileID, to: target)
        if target == nil { windowPresenter?.presentBrowserWindow() }
        return LittleArcExpansion(pageTab: pageTab.id, space: space, newTab: newTab)
    }
}
