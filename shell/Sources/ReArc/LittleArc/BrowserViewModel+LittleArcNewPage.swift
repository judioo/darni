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
    /// A private session's page is never one's.
    func littleArcWindow(prompting prompts: PagePromptCenter) -> LittleArcWindow? {
        guard prompts.role == .littleArc, prompts.privateSession == nil else { return nil }
        return store.littleArcLiveWindows.first {
            engineHost.existingLittleArcEngine($0.id, profileID: $0.profileID)?.pagePrompts === prompts
        }
    }

    /// The Little Darni window whose page made new contents of `profileKey`
    /// (nil: the engine has no profiles, the active profile's). When the
    /// engine names the opener (`namesOpener`), that page's window, if it is a
    /// Little Darni's. A target=_blank link is noopener and names none: the
    /// engine adopts contents only on a user gesture, and the gesture was in
    /// the key window, so it is the key Little Darni's when that window is of
    /// the contents' profile. Contents of a private session (off the record)
    /// are never a Little Darni's, whatever window is key: a Little Darni is
    /// never private, and its profile's id is the private session's parent
    /// (security, MERGE-561c4c611..4ce9bbbed). Nil: not a Little Darni's page.
    func littleArcWindowOpening(opener: AnyObject?, namesOpener: Bool, profileKey: ChromiumProfileKey?) -> LittleArcWindow.ID? {
        if profileKey?.isOffTheRecord == true { return nil }
        let profileID = profileKey?.parentProfileID ?? store.activeProfileID
        let window = namesOpener ? opener.flatMap(littleArcWindow(showing:))
            : keyLittleArcID.flatMap(store.littleArcWindow(withID:))
        return window.flatMap { $0.profileID == profileID ? $0.id : nil }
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
        if let url = liveLittleArcURL(id, profileID: record.profileID) {
            let title = engineHost.existingLittleArcEngine(id, profileID: record.profileID)?.pageTitle
            store.updateLittleArcWindow(id: id, title: title.flatMap { $0.isEmpty ? nil : $0 }, url: url)
        }
        // The tab takes the window's id, its page's shell identity, so the page moves as it is.
        guard let pageTab = store.promoteLittleArcToTab(id: id, into: space, tabID: id) else { return nil }
        if profileID(for: pageTab) == record.profileID,
           let engine = engineHost.promoteLittleArc(id: id, profileID: record.profileID, to: pageTab) {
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
        // An engine that did not move (another profile's tab, none made yet) is dropped here.
        littleArcLeftForTab(id, profileID: record.profileID, to: target)
        if target == nil { windowPresenter?.presentBrowserWindow() }
        return LittleArcExpansion(pageTab: pageTab.id, space: space, newTab: newTab)
    }
}
