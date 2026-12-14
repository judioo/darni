import SidebarModel
import SwiftUI

/// One tab of a private window: a page with its own engine on the window's
/// session. It is held by its window only: never by the sidebar's store, the
/// archive, history or sync.
@Observable
final class PrivateTab: Identifiable {
    /// The page's id for what the shell keeps by page (its reader, its Task Manager row).
    let id: UUID
    @ObservationIgnored let engine: any WebEngine

    init(id: UUID = UUID(), engine: any WebEngine) {
        self.id = id
        self.engine = engine
    }

    /// A page with nothing loaded has no address to show.
    var isBlank: Bool {
        guard let url = engine.currentURL else { return true }
        return url.absoluteString == "about:blank"
    }

    var title: String {
        if let title = engine.pageTitle, !title.isEmpty, !isBlank { return title }
        return isBlank ? "New Tab" : engine.currentURL?.host() ?? "New Tab"
    }

    /// What the address field shows for this tab.
    var addressText: String { isBlank ? "" : engine.currentURL?.absoluteString ?? "" }
}

/// One private window: a browser window of its own with a sidebar of private
/// tabs (`PrivateBrowserWindowView`), or a popup a private page opened (one
/// page, `PrivateWindowView`). Every tab of the window is on the window's
/// session, so its tabs share cookies and site data. On Chromium that is one
/// off-the-record profile under the persistent profile the window was opened
/// from, erased when the session's last window closes; on WebKit one
/// non-persistent data store, gone with the session's last page. Nothing
/// reaches the sidebar's store, history, the archive or sync.
@Observable
final class PrivateWindowModel: Identifiable {
    let id: UUID
    /// Popups opened from a private window join its session (and storage).
    let session: UUID
    let parentProfileID: Profile.ID
    /// A window with a sidebar of tabs, or a popup with one page.
    let opening: PrivateWindowPlacement.Opening
    /// The window's sidebar in what the shell keeps per window (⌘S: shown or
    /// hidden, `SidebarVisibility`). It is no browser window: the sidebar's
    /// store never hears of it.
    var sidebarID: SidebarWindowID { SidebarWindowID(id) }
    /// A popup shows one page under its own header: it has no sidebar to hide.
    var hasSidebar: Bool { opening == .page }
    /// Never empty: closing the last tab closes the window.
    private(set) var tabs: [PrivateTab]
    private(set) var selectedTabID: PrivateTab.ID
    /// The NSWindow showing this window (set by its view).
    @ObservationIgnored weak var hostWindow: NSWindow?
    /// Where the window opens (`PrivateWindowPlacement`); taken once, by whoever puts it on screen.
    @ObservationIgnored private var placement: PrivateWindowPlacement.Placement?
    var addressText = ""
    var addressError: String?
    /// ⌘L and ⌘T: each change puts the keyboard in the address field, its text selected.
    var addressFocusRequest = 0
    /// The last request the address field answered. A hidden sidebar has no field: it answers when ⌘L brings it back.
    @ObservationIgnored var addressFocusHandled = 0
    /// Counts the addresses Return sent to a page from this window (`submitAddress`). A focus of
    /// the field that was asked for before a Return and comes after it is not given
    /// (`focusAddressAsItAppears`).
    @ObservationIgnored private(set) var addressSubmits = 0
    /// Each change takes the keyboard out of the address field: after Return the page has it,
    /// and the field got it back by nobody's doing (`BrowserViewModel.pageKeepsKeyboardAfterSubmit`).
    var addressBlurRequest = 0
    /// How often that happened in this window, for the self-test's record of a run.
    @ObservationIgnored var keyboardReturnsToPage = 0
    /// The window shows another of its tabs, by a click, a key or a close (`BrowserViewModel.privateWindows`).
    @ObservationIgnored var onShownTabChange: (() -> Void)?

    init(id: UUID = UUID(), session: UUID, parentProfileID: Profile.ID, tab: PrivateTab,
         opening: PrivateWindowPlacement.Opening = .page, placement: PrivateWindowPlacement.Placement? = nil) {
        self.id = id
        self.session = session
        self.parentProfileID = parentProfileID
        self.opening = opening
        self.placement = placement
        tabs = [tab]
        selectedTabID = tab.id
        addressText = tab.addressText
    }

    convenience init(id: UUID = UUID(), session: UUID, parentProfileID: Profile.ID, engine: any WebEngine,
                     opening: PrivateWindowPlacement.Opening = .page) {
        self.init(id: id, session: session, parentProfileID: parentProfileID, tab: PrivateTab(engine: engine), opening: opening)
    }

    var selectedTab: PrivateTab { tabs.first { $0.id == selectedTabID } ?? tabs[0] }

    /// The selected tab's page: what the window's commands act on.
    var engine: any WebEngine { selectedTab.engine }

    var title: String {
        let tab = selectedTab
        return tab.isBlank ? "Private Window" : tab.title
    }

    func tab(withID id: PrivateTab.ID) -> PrivateTab? { tabs.first { $0.id == id } }

    func tab(showing engine: AnyObject?) -> PrivateTab? {
        guard let engine else { return nil }
        return tabs.first { $0.engine === engine }
    }

    /// The placement, once: the Chromium shell takes it before the window is
    /// shown, the WebKit scene's view when it first sits in its window.
    func takePlacement() -> PrivateWindowPlacement.Placement? {
        defer { placement = nil }
        return placement
    }

    // MARK: The tab list (`BrowserViewModel` opens and closes tabs; it forgets what the shell keeps for a closed page)

    /// New tabs go to the end of the list, above "New Tab", unless `index` names another
    /// place (`BrowserViewModel.privateTabIndex`: Settings › General › New tabs open).
    func add(_ tab: PrivateTab, select: Bool, at index: Int? = nil) {
        tabs.insert(tab, at: index.map { max(0, min($0, tabs.count)) } ?? tabs.count)
        if select { self.select(tab.id) }
    }

    /// Takes the tab out. The selection moves to the tab below it, or the last one. Nil for the only tab: the window closes instead.
    func remove(_ id: PrivateTab.ID) -> PrivateTab? {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = tabs.remove(at: index)
        if selectedTabID == id { select(tabs[min(index, tabs.count - 1)].id) }
        return tab
    }

    func select(_ id: PrivateTab.ID) {
        guard let tab = tab(withID: id) else { return }
        let changed = selectedTabID != id
        if changed { selectedTabID = id }
        addressText = tab.addressText
        addressError = nil
        if changed { onShownTabChange?() }
    }

    /// ⌃Tab and ⌃⇧Tab: the next or previous tab in the list, round the ends.
    func selectTab(offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        select(tabs[((index + offset) % tabs.count + tabs.count) % tabs.count].id)
    }

    /// ⌘1…⌘8: that tab; ⌘9: the last one.
    func selectTab(atPosition number: Int) {
        guard number >= 1 else { return }
        if number >= 9 { return select(tabs[tabs.count - 1].id) }
        if tabs.indices.contains(number - 1) { select(tabs[number - 1].id) }
    }

    /// `provider` is the parent profile's default search; nothing typed here is sent for suggestions.
    func submitAddress(schemes: NavigationURLPolicy.EngineSchemes, provider: SearchProvider = .duckDuckGo) {
        guard let url = URLEntry.resolve(addressText, engine: schemes, provider: provider) else {
            addressError = "Enter a valid URL or search"
            return
        }
        addressError = nil
        addressSubmits += 1
        engine.load(url)
    }

    /// The address field takes the keyboard as its sidebar appears: a new window with nothing
    /// loaded is for typing an address, and so is a sidebar that ⌘L or ⌘T brought back (the
    /// request came before the field existed).
    ///
    /// The field is not in its window in the turn it appears, so it is asked a turn of the
    /// main queue later (`later`; a test gives its own). A Return can come before that turn
    /// when the field has the keyboard already (a window that becomes the key one gives it
    /// to a key view of its own choosing) and the address is typed at once, as the self-test
    /// types it. That Return sent the keyboard to the page
    /// (`BrowserViewModel.submitPrivateAddress`), and the late turn then set the field's
    /// focus again: its editor kept the keyboard, which is RC 2299's failure line. A turn
    /// that comes after a Return asks for nothing.
    func focusAddressAsItAppears(later: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
                                 focus: @escaping () -> Void) {
        guard selectedTab.isBlank || addressFocusHandled != addressFocusRequest else { return }
        let submits = addressSubmits
        later { [weak self] in
            guard let self, self.addressSubmits == submits else { return }
            focus()
        }
    }
}

/// What an extension's tab request does when it comes from a private session
/// (an extension allowed in Incognito, running for a private tab). Nothing it
/// asks for leaves the session: a new tab is a tab of the private window,
/// and what would open in a browser window or a Little Darni is declined.
enum PrivateTabRequestRule {
    enum Answer: Equatable {
        /// tabs.create: a tab of the session's private window.
        case openPrivateTab
        /// tabs.update({active}): the private tab is selected in its window.
        case activate
        case decline(String)
    }

    /// The same for a whole request: one for an AI page is declined first, whatever its kind.
    static func answer(for request: ExtensionTabRequest) -> Answer {
        if let refusal = request.refusedPageReason { return .decline(refusal) }
        return answer(for: request.kind)
    }

    static func answer(for kind: ExtensionTabRequestKind) -> Answer {
        switch kind {
        case .createTab: return .openPrivateTab
        case .activate: return .activate
        case .createWindow: return .decline("an extension opens no window from a private session")
        case .optionsPage: return .decline("an options page is the profile's own: it does not open in a private window")
        // tabs.move (tab/114): a private window's tabs are the person's to arrange; the host may decline a move.
        case .move: return .decline("a private window's tabs are moved only by the person")
        }
    }
}

/// Which of Darni's windows has the keyboard, as extensions are told.
enum ExtensionWindowFocus: Equatable {
    case privateWindow(UUID)
    case littleArc(LittleArcWindow.ID)
    /// The key browser window's space.
    case space
}

/// How contents the engine made for a private page join the shell, by the
/// created event's disposition (C-ABI.md: 1 foreground tab, 2 background
/// tab, 3 popup).
enum PrivateTabOpening {
    /// A tab of the opener's private window; false for a real popup, which keeps a window of its own.
    static func opensAsTab(disposition: UInt32) -> Bool { disposition != 3 }
    /// A background tab stays unselected.
    static func selects(disposition: UInt32) -> Bool { disposition != 2 }
}

extension BrowserViewModel {
    /// Opens a private window. `session` nil starts a new private session;
    /// `engine` adopts contents the engine already created. A window made for
    /// such contents is a popup (one page, the shell's popup size) unless
    /// `opening` says it is a page of its own. `pageID` is the first tab's id
    /// (an adopted engine's shell id).
    @discardableResult
    func openPrivateWindow(
        session: UUID? = nil,
        parentProfileID: Profile.ID? = nil,
        engine: (any WebEngine)? = nil,
        url: URL? = nil,
        opening: PrivateWindowPlacement.Opening? = nil,
        pageID: UUID? = nil
    ) -> PrivateWindowModel {
        let session = session ?? UUID()
        let parent = parentProfileID ?? store.activeProfileID
        let opening = opening ?? (engine == nil ? .page : .popup)
        let tab = makePrivateTab(session: session, parentProfileID: parent, adopted: engine, pageID: pageID, url: url)
        let app = NSApp
        let placement = MainActor.assumeIsolated {
            privateWindowPlacement(opening: opening, key: keyWindowProvider(), ordered: app?.orderedWindows ?? [],
                                   mainScreen: NSScreen.main?.visibleFrame)
        }
        let window = PrivateWindowModel(session: session, parentProfileID: parent, tab: tab, opening: opening, placement: placement)
        privateWindows[window.id] = window
        // Its sidebar starts shown whatever the window it was opened from has: the address field is in it.
        if window.hasSidebar { sidebarVisibility.open(window.sidebarID) }
        if let windowPresenter {
            windowPresenter.presentPrivateWindow(window)
        } else {
            privateWindowOpenRequests.append(window.id)
        }
        return window
    }

    private func makePrivateTab(session: UUID, parentProfileID parent: Profile.ID, adopted: (any WebEngine)?,
                                pageID: UUID?, url: URL?) -> PrivateTab {
        let id = pageID ?? UUID()
        let engine = adopted ?? engineHost.privateEngine(session: session, parentProfileID: parent, shellID: id)
        if let adopted { engineHost.configurePrompts(of: adopted, role: .privateWindow, profileID: parent, privateSession: session) }
        engine.linkPeekHandler = nil
        if let url { engine.load(url) }
        return PrivateTab(id: id, engine: engine)
    }

    /// A new tab in `window`, on its session. `engine` adopts contents the
    /// engine made for a page of the session (a link that opens a new tab).
    /// `select` false leaves it in the background (⌘-click). Its row goes where new tabs open
    /// (`privateTabIndex`), by `opener`: the tab whose page opened it, when one of this window's did.
    @discardableResult
    func openPrivateTab(in window: PrivateWindowModel, engine: (any WebEngine)? = nil, pageID: UUID? = nil,
                        url: URL? = nil, select: Bool = true, opener: AnyObject? = nil) -> PrivateTab {
        let tab = makePrivateTab(session: window.session, parentProfileID: window.parentProfileID, adopted: engine, pageID: pageID, url: url)
        window.add(tab, select: select, at: privateTabIndex(in: window, opener: opener))
        return tab
    }

    /// Where a new tab goes in a private window's list, by Settings › General › New tabs open.
    /// The list has no sections and keeps "New Tab" under its last tab, where its new tabs have
    /// always gone: "At the top", the default, and "At the bottom" both leave them there.
    /// "Below" and "Above the current tab" put it next to the tab whose page opened it, else
    /// the tab on show.
    func privateTabIndex(in window: PrivateWindowModel, opener: AnyObject? = nil) -> Int {
        let current = window.tab(showing: opener)?.id ?? window.selectedTabID
        return newTabPosition.index(inFlatListOf: window.tabs.count, current: window.tabs.firstIndex { $0.id == current })
    }

    /// ⌘T in a private window: a blank tab, the keyboard in the address field.
    /// A popup shows one page, so from one it is a new window on the popup's session.
    func newPrivateTab(in window: PrivateWindowModel) {
        guard window.opening == .page else {
            let opened = openPrivateWindow(session: window.session, parentProfileID: window.parentProfileID)
            opened.addressFocusRequest += 1
            return
        }
        openPrivateTab(in: window)
        focusPrivateAddress(in: window)
    }

    /// ⌘L and ⌘T in a private window: the keyboard in its address field. The
    /// field is in the sidebar, so a hidden sidebar comes back for it (as a
    /// browser window's does for the Library).
    func focusPrivateAddress(in window: PrivateWindowModel) {
        window.addressFocusRequest += 1
        if window.hasSidebar, !isSidebarVisible(in: window.sidebarID) { toggleSidebar(in: window.sidebarID) }
    }

    /// Closes a private tab. The last one takes its window with it, and the
    /// session with the session's last window (`privateWindowClosed`).
    /// `because` is for the log: who closes it (the person, unless said).
    func closePrivateTab(_ id: PrivateTab.ID, in window: PrivateWindowModel, because: String = "the person closed it") {
        guard window.tab(withID: id) != nil else { return }
        guard let tab = window.remove(id) else {
            CloseLog.info("private tab \(CloseLog.short(id)) is the last of window \(CloseLog.short(window.id)) (\(because)): the window closes")
            return closePrivateWindow(window)
        }
        CloseLog.info("private tab \(CloseLog.short(id)) closed in window \(CloseLog.short(window.id)) (\(because)); "
            + "\(window.tabs.count) left, \(CloseLog.short(window.selectedTabID)) selected")
        forgetPrivatePage(tab)
    }

    /// Closes the window as its close button does. With no NSWindow yet (or
    /// in a test) the model forgets it directly.
    func closePrivateWindow(_ window: PrivateWindowModel) {
        if let host = window.hostWindow {
            host.performClose(nil)
        } else {
            privateWindowClosed(window.id)
        }
    }

    /// What the shell keeps for a page goes with it: its reader, its Task
    /// Manager history, its extension actions.
    private func forgetPrivatePage(_ tab: PrivateTab) {
        CloseLog.info("private page \(CloseLog.short(tab.id)) forgotten: its engine is released, its tab closes with it")
        // The site its video belonged to, kept while the video was out of the page.
        videoOrigins[tab.id] = nil
        reader.forget(tabID: tab.id)
        taskManager.forgetTab(sidebarID: tab.id.uuidString)
        extensions.forgetEngine(tab.engine)
    }

    /// Forgets a closed private window and every tab of it. When it was the
    /// last window of its session, `onPrivateSessionEnded` receives it to
    /// release the session's storage (WebKit's non-persistent store goes with
    /// the session's last engine).
    func privateWindowClosed(_ id: UUID) {
        guard let window = privateWindows.removeValue(forKey: id) else { return }
        if keyPrivateWindowID == id { keyPrivateWindowID = nil }
        // A page's claim on the keyboard after Return ends with its window, and watches nothing more.
        submittedPageKeyboards.removeValue(forKey: id)?.end()
        forgetSidebarVisibility(for: window.sidebarID)
        window.tabs.forEach(forgetPrivatePage)
        if !privateWindows.values.contains(where: { $0.session == window.session }) {
            sitePermissions.dropScope(SitePermissionStore.ephemeralPrefix + window.session.uuidString)
            // The session's downloads: what still runs is cancelled and the rows are forgotten (PD-01).
            // Before the session's storage goes, so that the engines can still be told.
            downloads.endPrivateSession(window.session)
            // WebKit: the session's data store. Chromium's off-the-record profile is the shell's to close.
            WebKitProfileStores.endPrivateSession(window.session)
            onPrivateSessionEnded?(window)
        }
    }

    /// The private window that has the keyboard, if one has: the key window,
    /// or the window a key popover or sheet belongs to. Commands (⌘T, ⌘S, ⌘W
    /// and the rest) go to it and never to the browser window behind it.
    /// With a popover of a private window key, the key window alone said "no
    /// private window", and every command went to the browser window.
    var keyPrivateWindow: PrivateWindowModel? {
        guard !privateWindows.isEmpty, let key = keyWindowProvider() else { return nil }
        for owner in key.ownerChain {
            if let window = privateWindows.values.first(where: { $0.hostWindow === owner }) { return window }
        }
        return nil
    }

    /// Commands of a browser window (its spaces, pins, folders, splits,
    /// Library, Peek and captures) have nothing to act on while a private
    /// window has the keyboard: their menu items are off there
    /// (`ShellMenuItem.inBrowserWindowOnly`). They used to act on the browser
    /// window behind it.
    var browserWindowHasCommands: Bool { keyPrivateWindow == nil }

    /// Shows a private tab in its own window (its video's back to tab): the
    /// tab is selected and its window comes forward, the person's own doing.
    func showPrivateTab(_ id: PrivateTab.ID, in window: PrivateWindowModel) {
        guard privateWindows[window.id] != nil, window.tab(withID: id) != nil else { return }
        window.select(id)
        window.hostWindow?.makeKeyAndOrderFront(nil)
    }

    /// A private window took the keyboard (its view tells).
    func privateWindowBecameKey(_ id: UUID) {
        guard privateWindows[id] != nil else { return }
        if keyLittleArcID != nil { keyLittleArcID = nil }
        if keyPrivateWindowID != id { keyPrivateWindowID = id }
    }

    /// The window extensions see as focused (`chrome.windows`, `tabs.query({currentWindow})`):
    /// the private window that has the keyboard, else a key Little Darni,
    /// else the key browser window's space. A private window counts whether its
    /// view has told (`keyPrivateWindowID`, which also covers its own extension
    /// popup) or AppKit's key window is its host (`keyPrivateWindow`), so an
    /// agent's window never becomes a tab of the space behind it in between.
    var extensionWindowFocus: ExtensionWindowFocus {
        // AppKit's key window first: moving from private window A to B keeps
        // `keyPrivateWindowID` on A until B's view reports, and an agent's tab must
        // not land in A's session meanwhile. The ID then covers only what AppKit's key
        // window cannot show: the private window's own extension popup has the keyboard.
        if let window = keyPrivateWindow { return .privateWindow(window.id) }
        if let id = keyPrivateWindowID, privateWindows[id] != nil { return .privateWindow(id) }
        if let id = keyLittleArcID { return .littleArc(id) }
        return .space
    }

    /// The private windows as extensions' windows (ABI 1.36): each is a window
    /// of its own with its tabs, the selected one active. The engine shows a
    /// private tab only to an extension that is allowed in Incognito; to the
    /// others these windows do not exist. Unreported, a private tab is in no
    /// window at all and the browser window's space stays the focused one, so
    /// an allowed extension's popup that asks for the current tab would be
    /// given the browser window's. `bridgeTab`: a page's engine tab, nil
    /// while it has none.
    func privateLogicalWindows(bridgeTab: (any WebEngine) -> UInt64?) -> [ExtensionLogicalWindow] {
        let focus = extensionWindowFocus
        return privateWindows.values.sorted { $0.id.uuidString < $1.id.uuidString }.map { window in
            ExtensionLogicalWindow(key: window.id, tabs: window.tabs.compactMap { bridgeTab($0.engine) },
                                   activeTab: bridgeTab(window.engine), focused: focus == .privateWindow(window.id))
        }
    }

    /// The private tab with this page id, and its window.
    func privateTab(withID id: UUID) -> (window: PrivateWindowModel, tab: PrivateTab)? {
        for window in privateWindows.values {
            if let tab = window.tab(withID: id) { return (window, tab) }
        }
        return nil
    }

    /// The private window showing `engine` in one of its tabs.
    func privateWindow(showing engine: AnyObject?) -> PrivateWindowModel? {
        privateWindows.values.first { $0.tab(showing: engine) != nil }
    }

    /// The window a page of `session` opens a new tab in: its opener's, else
    /// the key one of the session, else any window of the session that has a
    /// sidebar. Nil when the session has only popups open.
    func privateWindowForNewTab(session: UUID, opener: AnyObject?) -> PrivateWindowModel? {
        func takesTabs(_ window: PrivateWindowModel) -> Bool { window.session == session && window.opening == .page }
        if let window = privateWindow(showing: opener), takesTabs(window) { return window }
        if let key = keyPrivateWindow, takesTabs(key) { return key }
        return privateWindows.values.first(where: takesTabs)
    }

    /// A page of a private session opened a link as a new tab (target=_blank,
    /// ⌘-click, `window.open()` without features): it joins its opener's
    /// window. With no window of the session to take it, it gets one.
    @discardableResult
    func openPrivateTabFromPage(session: UUID, parentProfileID: Profile.ID, opener: AnyObject?, engine: any WebEngine,
                                pageID: UUID? = nil, select: Bool = true) -> PrivateWindowModel {
        guard let window = privateWindowForNewTab(session: session, opener: opener) else {
            return openPrivateWindow(session: session, parentProfileID: parentProfileID, engine: engine, opening: .page, pageID: pageID)
        }
        openPrivateTab(in: window, engine: engine, pageID: pageID, select: select, opener: opener)
        return window
    }

    /// Cmd+W: in a private window its selected tab (the last one closes the window), a popup's window.
    func closeSelectedTabOrPrivateWindow() {
        if let window = keyPrivateWindow {
            CloseLog.info(PrivateWindowClose.decision(PrivateWindowClose.resolve(window), in: window))
            closePrivateTab(window.selectedTabID, in: window)
        } else {
            closeSelectedTab()
        }
    }

    func clearPrivateWindowOpenRequests() {
        privateWindowOpenRequests = []
    }
}

/// A popup a private page opened: navigation controls, an address field and its one page.
struct PrivateWindowView: View {
    @Bindable var model: BrowserViewModel
    let window: PrivateWindowModel
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            window.engine.makeView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .findBar(model.findBar, for: window.engine)
                // The reader here loads no picture: its page is not this window's session.
                .readerOverlay(model, tabID: window.selectedTabID, engine: window.engine)
        }
        .frame(minWidth: 480, minHeight: 360)
        // DB-01: an extension allowed in Incognito debugs this window's page (its engine's shell ID is its tab's).
        .overlay(alignment: .top) {
            DebuggerMarkerLayer(model: model, tabIDs: [window.selectedTabID], toolbarHeight: 36, cornerRadius: 0)
        }
        // The private theme, as the window with a sidebar has it: the page's cards take it too.
        .background(Color(PrivateWindowTheme.charcoal))
        .privateWindowLook()
        .background(PrivateWindowReader(window: window))
        .background(WindowKeyObserver(onBecameKey: { model.privateWindowBecameKey(window.id) }, onClose: {}))
        .navigationTitle(window.title)
        .onAppear { window.addressText = window.engine.currentURL?.absoluteString ?? "" }
        .onChange(of: window.engine.currentURL) { _, url in
            window.addressText = url?.absoluteString ?? ""
        }
        // ⌘L.
        .onChange(of: window.addressFocusRequest) { _, _ in addressFocused = true }
        // After Return the page has the keyboard (`pageKeepsKeyboardAfterSubmit`).
        .onChange(of: window.addressBlurRequest) { _, _ in addressFocused = false }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { window.engine.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!window.engine.canGoBack)
            Button { window.engine.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!window.engine.canGoForward)
            Button { window.engine.reload() } label: { Image(systemName: "arrow.clockwise") }
            // Site information, as at the start of the address in the main window: what the
            // site may do in this private session (its rules end with the session).
            if let site = SiteControlCenter.site(for: window.engine.currentURL) {
                SiteInfoButton(model: model, engine: window.engine, site: site, ink: chrome.secondaryText, showsPanelLinks: false)
            }
            // The address in the theme's field, the word and the eyes at its end.
            HStack(spacing: 4) {
                TextField(AddressFieldCopy.privateWindowPlaceholder, text: Bindable(window).addressText,
                          prompt: Text(AddressFieldCopy.privateWindowPlaceholder).foregroundStyle(chrome.secondaryText))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(chrome.title)
                    .addressFieldInput()
                    .focused($addressFocused)
                    .accessibilityLabel("Address")
                    .onSubmit { model.submitPrivateAddress(in: window) }
                PrivateAddressMark(showsLabel: true)
            }
            .padding(.leading, 9)
            .padding(.trailing, 5)
            .frame(height: 28)
            .background(PrivateWindowTheme.field(focused: addressFocused), in: RoundedRectangle(cornerRadius: 8))
            ReaderAddressButton(model: model, pageID: window.selectedTabID, engine: window.engine, ink: chrome.secondaryText,
                                size: AddressBarGlyph.toolbar)
            if let error = window.addressError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color(PrivateWindowTheme.error))
            }
            PageZoomAddressButton(model: model, engine: window.engine, ink: chrome.secondaryText, size: AddressBarGlyph.toolbar)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(chrome.glyph)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(PrivateWindowTheme.charcoal))
    }

    /// This view sets the theme for what is under it, so it reads the theme itself.
    private var chrome: ThemeChromeColors { PrivateWindowTheme.chrome }
}

/// Records the NSWindow hosting a private window, for key-window commands
/// (zoom, ⌘W, ⌘T) on both the WebKit scene and the Chromium shell window. A
/// window whose placement nobody has taken yet (the WebKit scene's) is put
/// where it belongs here; the Chromium shell places its window itself,
/// before it is shown.
struct PrivateWindowReader: NSViewRepresentable {
    let window: PrivateWindowModel

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.onWindow = { [weak window] host in
            guard let window else { return }
            window.hostWindow = host
            PrivateWindowPlacement.place(host, for: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// A restored private-window scene whose session is gone: close it.
struct ClosedPrivateWindowView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear { dismiss() }
    }
}
