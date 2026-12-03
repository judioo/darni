import AppKit
import SidebarModel
import SwiftUI

/// Where a private window's sidebar and page are for its sidebar's state
/// (⌘S, `SidebarVisibilityState`), as a browser window lays them out: the
/// sidebar slides out through the window's left edge, the page is laid out
/// wide at the start of a hide and narrow at the end of a show (one resize
/// of the page per ⌘S), and a hidden sidebar floats while the pointer is at
/// the edge. A page in HTML fullscreen has the whole window.
struct PrivateWindowLayout: Equatable {
    /// The sidebar is in the window: shown, or sliding either way.
    var showsSidebar: Bool
    /// The sidebar's x offset: 0 shown, minus its width hidden.
    var sidebarOffset: CGFloat
    /// The hidden sidebar floats over the page's left edge.
    var showsFloatingSidebar: Bool
    /// The page's inset from the window's left edge.
    var pageLeading: CGFloat
    /// The page's other insets.
    var pageInset: CGFloat
    var pageRadius: CGFloat
    /// The page's slide and the strip of it the sidebar still covers.
    var slide: SidebarSlide
    /// The traffic lights go with the sidebar, as in a browser window.
    var showsTrafficLights: Bool
    /// The pointer at the left edge floats the sidebar.
    var watchesEdge: Bool

    init(sidebar: SidebarVisibilityState, sidebarWidth: CGFloat, pageFullscreen: Bool,
         inset: CGFloat = PrivateBrowserWindowView.cardInset, radius: CGFloat = PrivateBrowserWindowView.cardRadius) {
        guard !pageFullscreen else {
            showsSidebar = false
            sidebarOffset = 0
            showsFloatingSidebar = false
            pageLeading = 0
            pageInset = 0
            pageRadius = 0
            slide = SidebarSlide()
            showsTrafficLights = false
            watchesEdge = false
            return
        }
        showsSidebar = sidebar.isVisible || sidebar.isSliding
        sidebarOffset = CGFloat(SidebarPlacement(side: .left).sidebarOffset(reveal: sidebar.reveal, width: Double(sidebarWidth)))
        showsFloatingSidebar = !sidebar.isVisible && sidebar.isPeeking
        pageLeading = sidebar.isLaidOut ? sidebarWidth : inset
        pageInset = inset
        pageRadius = radius
        slide = SidebarSlide(reveal: sidebar.reveal, width: sidebarWidth, inset: inset, showing: sidebar.isVisible, laidOut: sidebar.isLaidOut)
        showsTrafficLights = sidebar.isVisible || sidebar.isPeeking
        watchesEdge = !sidebar.isVisible
    }
}

/// A private window: a browser window of its own, as Arc's incognito window
/// is. A sidebar with back, forward and reload, the address, the pinned
/// extensions that are allowed in private windows and the window's private
/// tabs; the selected tab's page in a card beside it. It has no spaces,
/// pinned tabs, folders or Library, and nothing of it is in the sidebar's
/// store: the tabs are the window model's (`PrivateWindowModel.tabs`).
///
/// ⌘S hides and shows its sidebar as a browser window's (`PrivateWindowLayout`):
/// the window's own state, under its `sidebarID`. The sidebar was fixed, and
/// ⌘S in this window moved the sidebar of the browser window beside it.
struct PrivateBrowserWindowView: View {
    let model: BrowserViewModel
    let window: PrivateWindowModel

    static let minimumSize = CGSize(width: 640, height: 420)
    static let cardInset: CGFloat = 6
    static let cardRadius: CGFloat = 10

    var body: some View {
        let tab = window.selectedTab
        // A page in HTML fullscreen (a video) has the whole window: no sidebar, no inset.
        let pageFullscreen = (tab.engine as? PageFullscreenControlling)?.isPageFullscreen ?? false
        let sidebar = window.sidebarID
        let layout = PrivateWindowLayout(sidebar: model.sidebarVisibility.state(in: sidebar), sidebarWidth: SidebarMetrics.width,
                                         pageFullscreen: pageFullscreen)
        ZStack(alignment: .topLeading) {
            // The page keeps its place in the tree whatever the sidebar does: another tree would detach it.
            page(tab, layout: layout)
            if layout.showsSidebar {
                PrivateSidebarView(model: model, window: window)
                    .frame(width: SidebarMetrics.width)
                    .offset(x: layout.sidebarOffset)
            }
            if layout.showsFloatingSidebar {
                HStack(spacing: 0) {
                    PrivateSidebarView(model: model, window: window)
                        .frame(width: SidebarMetrics.width)
                        .background(ThemeLayerView(theme: PrivateWindowTheme.theme, dark: true))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.25), radius: 12, x: 2)
                        .padding(.vertical, 6)
                        .padding(.leading, 6)
                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        // The sidebar and card run up under the title bar, as in a browser window.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: Self.minimumSize.width, maxWidth: .infinity, minHeight: Self.minimumSize.height, maxHeight: .infinity)
        // The private theme, the same in light and dark appearance (`PrivateWindowTheme`).
        .background(ThemeLayerView(theme: PrivateWindowTheme.theme, dark: true).ignoresSafeArea())
        .privateWindowLook()
        .background(PrivateWindowReader(window: window))
        .background(WindowKeyObserver(onBecameKey: { model.privateWindowBecameKey(window.id) }, onClose: {}))
        // The traffic lights where a browser window has them, level with back, forward and
        // reload; out of the way with the sidebar, hidden or while a page is in fullscreen.
        .background(TrafficLightPositioner(isHidden: !layout.showsTrafficLights).frame(width: 0, height: 0))
        // The pointer at the left edge floats a hidden sidebar, as in a browser window.
        .background(
            SidebarEdgeHoverMonitor(
                placement: SidebarPlacement(side: .left),
                isEnabled: layout.watchesEdge,
                isPeeking: layout.showsFloatingSidebar,
                dismissWidth: SidebarMetrics.width + 36,
                onChange: { model.setSidebarPeeking($0, in: sidebar) }
            )
            .frame(width: 0, height: 0)
        )
        .navigationTitle(window.title)
        // The address follows the selected tab and where its page goes.
        .onChange(of: tab.addressText, initial: true) { _, text in window.addressText = text }
    }

    private func page(_ tab: PrivateTab, layout: PrivateWindowLayout) -> some View {
        let shape = CardShape(radius: layout.pageRadius, sidebarCut: layout.slide.cut, cutEdge: .left)
        return tab.engine.makeView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // No page yet: the theme's near-black and its line, not a blank page's white.
            .overlay { if tab.isBlank { PrivateEmptyPageView(showsLine: !tab.engine.isLoading) } }
            .findBar(model.findBar, for: tab.engine)
            // The reader here loads no picture: its page is not this window's session.
            .readerOverlay(model, tabID: tab.id, engine: tab.engine)
            // DB-01: the page edge and strip with Stop when an extension debugs this tab.
            .overlay(alignment: .top) { DebuggerMarkerLayer(model: model, tabIDs: [tab.id], cornerRadius: layout.pageRadius) }
            .background(Color(PrivateWindowTheme.page))
            .clipShape(shape)
            .shadow(color: .black.opacity(layout.pageInset == 0 ? 0 : 0.12), radius: 2, y: 0.5)
            .padding(.vertical, layout.pageInset)
            .padding(.trailing, layout.pageInset)
            .padding(.leading, layout.pageLeading)
            .offset(x: layout.slide.offset)
            // Each tab has its own page view, find bar and reader.
            .id(tab.id)
    }
}

/// The private window's sidebar.
struct PrivateSidebarView: View {
    let model: BrowserViewModel
    let window: PrivateWindowModel
    @Environment(\.themeChrome) private var chrome
    @FocusState private var addressFocused: Bool
    @State private var showsSiteControls = false
    @State private var siteControlsAnchor: NSView?

    var body: some View {
        let tab = window.selectedTab
        let engine = tab.engine
        VStack(spacing: 0) {
            toolbar(engine)
            addressField(tab)
            if let error = window.addressError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(PrivateWindowTheme.error))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
            }
            pinnedExtensions(engine)
            privateHeader
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(window.tabs) { tab in
                        PrivateTabRow(model: model, window: window, tab: tab)
                    }
                    NewTabRowView { model.newPrivateTab(in: window) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("New Tab")
                        .accessibilityAction { model.newPrivateTab(in: window) }
                }
                .padding(.horizontal, SidebarMetrics.rowInset)
            }
            // The sidebar's place for the keyboard while it is on a tab's row.
            .background(PrivateSidebarKeys(model: model, window: window))
            Text("Nothing from this window is kept. Its cookies and site data are erased when it closes.")
                .font(.system(size: 11))
                .foregroundStyle(chrome.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
        }
        .onChange(of: window.addressFocusRequest) { _, _ in focusAddress() }
        .onAppear {
            // A new window with nothing loaded is for typing an address. So is a sidebar
            // that ⌘L or ⌘T brought back: the request came before this field existed.
            if tab.isBlank || window.addressFocusHandled != window.addressFocusRequest { DispatchQueue.main.async { focusAddress() } }
        }
    }

    private func focusAddress() {
        window.addressFocusHandled = window.addressFocusRequest
        addressFocused = true
    }

    // MARK: Back, forward, reload

    private func toolbar(_ engine: any WebEngine) -> some View {
        HStack(spacing: 2) {
            // The traffic lights, up to 12 pt past the zoom button.
            Spacer().frame(width: 84)
            Spacer(minLength: 4)
            navButton("arrow.left", help: "Back (⌘[)", enabled: engine.canGoBack) { engine.goBack() }
            navButton("arrow.right", help: "Forward (⌘])", enabled: engine.canGoForward) { engine.goForward() }
            if engine.isLoading {
                navButton("xmark", help: "Stop Loading (⌘.)", enabled: true) { engine.stopLoading() }
            } else {
                navButton("arrow.clockwise", help: "Reload (⌘R, ⇧⌘R ignores the cache)", enabled: true) {
                    engine.reload(ignoringCache: NSEvent.modifierFlags.contains(.shift))
                }
            }
        }
        .padding(.trailing, 8)
        .frame(height: SidebarToolbarView.rowHeight)
    }

    private func navButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        SidebarNavButton(symbol: symbol, help: help, enabled: enabled, action: action)
    }

    // MARK: The address

    /// A plain field: what is typed here is resolved to an address or a
    /// search when Return is pressed, and goes nowhere before that. The
    /// command bar, with the profile's history and open tabs, never opens here.
    /// Nothing opens under it: no suggestions of Darni's, and none of the
    /// system's (`AddressFieldAutoFill`).
    private func addressField(_ tab: PrivateTab) -> some View {
        let engine = tab.engine
        let site = SiteControlCenter.site(for: engine.currentURL)
        return HStack(spacing: 4) {
            if let site {
                // What the site may do in this private session (its rules end with the session).
                SiteInfoButton(model: model, engine: engine, site: site, ink: chrome.secondaryText, showsPanelLinks: false)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(chrome.secondaryText)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
            }
            TextField(AddressFieldCopy.privateSidebarPlaceholder, text: Bindable(window).addressText,
                      prompt: Text(AddressFieldCopy.privateSidebarPlaceholder).foregroundStyle(chrome.secondaryText))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(chrome.title)
                // A new window puts the keyboard here as it opens: macOS must not answer
                // that with its own AutoFill panel (1615: an empty one, once per run).
                .addressFieldInput()
                .focused($addressFocused)
                .accessibilityLabel("Address")
                .onSubmit {
                    window.submitAddress(
                        schemes: model.engineHost.navigationSchemes,
                        provider: model.commandBarServices.searchProvider(for: model.settingsProfileID(for: window.parentProfileID))
                    )
                    if window.addressError == nil { addressFocused = false }
                }
            ReaderAddressButton(model: model, pageID: tab.id, engine: engine, ink: chrome.secondaryText, size: 11)
            if !PageZoom.isDefault(engine.zoomFactor) {
                Button("\(PageZoom.percent(engine.zoomFactor))%") { engine.setZoomFactor(1.0) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(chrome.secondaryText)
                    .help("Page zoom. Click to reset to 100% (⌘0)")
            }
            // The main window's site controls button: here it opens the extensions
            // allowed in private windows and the site's settings, with or without a site.
            Button { showsSiteControls.toggle() } label: {
                Image(systemName: "slider.horizontal.2.square")
                    .font(.system(size: 14))
                    .foregroundStyle(chrome.glyph)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(AnchorReader { siteControlsAnchor = $0 })
            .help(site.map { "Site controls for \($0.host)" } ?? "Site controls and extensions")
            .accessibilityLabel("Site controls")
            .popover(isPresented: $showsSiteControls, arrowEdge: .bottom) {
                PrivateSiteControlsView(model: model, window: window, engine: engine, site: site, anchor: siteControlsAnchor) {
                    showsSiteControls = false
                }
            }
            // The eyes at the field's end: this window is private. The word is in the header under it.
            PrivateAddressMark()
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 28)
        .background(PrivateWindowTheme.field(focused: addressFocused), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    // MARK: Extensions

    /// The extensions pinned to the toolbar, as in a browser window. The
    /// engine lists only those allowed in private windows for this tab, so a
    /// pinned one that is not allowed has no button here.
    @ViewBuilder
    private func pinnedExtensions(_ engine: any WebEngine) -> some View {
        let controller = model.extensions
        if controller.isAvailable {
            let hasPins = !controller.pinnedActions(for: engine).isEmpty
            ScrollView(.horizontal, showsIndicators: false) {
                ExtensionToolbarView(model: model, engine: engine)
                    .foregroundStyle(chrome.glyph)
                    .padding(.horizontal, 12)
            }
            .frame(height: hasPins ? 26 : 0)
            .padding(.bottom, hasPins ? 6 : 0)
        }
    }

    // MARK: The tabs

    private var privateHeader: some View {
        HStack(spacing: 7) {
            PrivateMarkView(width: 18)
            Text("Private")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(chrome.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(height: SidebarMetrics.headerHeight)
        .help("Private window: cookies and site data are discarded when it closes")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Private window")
        .accessibilityAddTraits(.isHeader)
    }
}

/// One private tab's row, drawn as a browser window's tab row is. The `Tab`
/// it hands the row exists for the drawing only: it is in no store.
private struct PrivateTabRow: View {
    let model: BrowserViewModel
    let window: PrivateWindowModel
    let tab: PrivateTab

    private static let blank = URL(string: "about:blank")!

    var body: some View {
        let engine = tab.engine
        let shown = Tab(id: tab.id, kind: .today, title: tab.title, url: engine.currentURL ?? Self.blank)
        TabRowView(
            tab: shown,
            favicon: tab.isBlank ? nil : engine.faviconData.flatMap(NSImage.init(data:)),
            isSelected: window.selectedTabID == tab.id,
            showsAudibleIndicator: false,
            // DB-01: an extension allowed in Incognito debugging this page marks its row, as in the sidebar
            // (a private tab's id is its engine's shell id, which the debugger session names).
            debuggerHelp: DebuggerSessionText.rowHelp(model.controllingSessions(onTab: tab.id)),
            activity: engine.activity,
            onSelect: {
                model.sidebarKeyboardFollowsClick(on: tab.id, in: window.sidebarID)
                window.select(tab.id)
            },
            onClose: { model.closePrivateTab(tab.id, in: window) },
            closeKind: .unloadFavorite
        ) {
            Button("Close Tab") { model.closePrivateTab(tab.id, in: window) }
            Button("Reload") { engine.reload() }
            if !tab.isBlank, let url = engine.currentURL {
                Divider()
                Button("Copy URL") { model.copyPrivateTabURL(url) }
            }
        }
        // Where the row is on screen, for the keyboard's accessibility focus.
        .background(SidebarRowFrameAnchor(model: model, id: tab.id, window: window.sidebarID))
        .overlay {
            // The keyboard is on this tab's row.
            if model.sidebarKeyboardRow(in: window.sidebarID) == tab.id {
                SidebarKeyboardRing().padding(.vertical, (SidebarMetrics.rowPitch - SidebarMetrics.rowHeight) / 2)
            }
        }
        .accessibilityLabel(tab.title)
        .accessibilityAction { window.select(tab.id) }
        .accessibilityAction(named: "Close Tab") { model.closePrivateTab(tab.id, in: window) }
    }
}

extension BrowserViewModel {
    /// Copy URL on a private tab's row: the link as Copy URL gives it, without trackers.
    func copyPrivateTabURL(_ url: URL) {
        writeCopiedLinks(linkForCopying(url).url.absoluteString)
    }

    /// Manage Extensions from a private window. chrome://extensions is the
    /// profile's own page (it is where Allow in Incognito is), so it opens as
    /// a tab of a browser window on that profile, and that window comes forward.
    func manageExtensions(fromPrivateWindow window: PrivateWindowModel) {
        openBrowserPage(.extensions, fromPrivateWindow: window)
    }

    /// One of Chromium's own pages (History, Downloads, Passwords, the
    /// extensions page, Clear Browsing Data) asked for from a private window.
    /// It is the profile's page: it opens as a tab of a browser window on that
    /// profile, and that window comes forward.
    func openBrowserPage(_ page: BrowserInternalPage, fromPrivateWindow window: PrivateWindowModel) {
        openBrowserPage(page, inStorageOf: window.parentProfileID)
        bringBrowserWindowForward()
    }

    /// The key browser window in front, or a new one when none is open.
    func bringBrowserWindowForward() {
        if let browser = store.keyWindowID, browserWindowRefs.contains(where: { $0.id == browser && $0.window != nil }) {
            windowPresenter?.focusBrowserWindow(browser)
        } else {
            windowPresenter?.presentBrowserWindow()
        }
    }

    /// A browser page from the menu bar or its key: from a private window the
    /// tab used to open in the browser window behind it, out of sight.
    func openBrowserPageFromMenu(_ page: BrowserInternalPage) {
        guard let window = keyPrivateWindow else { return openBrowserPage(page) }
        openBrowserPage(page, fromPrivateWindow: window)
    }

    /// The Chrome Web Store from the menu bar: a tab of a browser window, which comes forward from a private window.
    func openChromeWebStoreFromMenu() {
        let fromPrivateWindow = keyPrivateWindow != nil
        openChromeWebStore()
        if fromPrivateWindow { bringBrowserWindowForward() }
    }
}

/// The private window's site controls: the extensions that may run in
/// private windows, each a click away with or without a site in the tab,
/// then the site's settings when the tab is on one. A browser window's panel
/// has Share, Boost and Capture as well; those belong to the sidebar's tabs.
struct PrivateSiteControlsView: View {
    let model: BrowserViewModel
    let window: PrivateWindowModel
    let engine: any WebEngine
    let site: SiteControlCenter.Site?
    /// The toolbar button: extension popups open under it once the panel closes.
    var anchor: NSView?
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsBlockedList = false

    static let noExtensionsNote = "No extension is allowed in private windows yet. Choose Manage, open an extension's Details and turn on Allow in Incognito."
    static let allowedNote = "Only extensions with Allow in Incognito turned on are here."
    static let noSiteNote = "Open a site in this tab to see its settings."

    private var controller: ExtensionsController { model.extensions }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.isAvailable {
                HStack(alignment: .firstTextBaseline) {
                    header("Extensions", top: 0, bottom: 9)
                    Spacer()
                    Button("Manage", action: manageExtensions)
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help("Manage Extensions")
                        .accessibilityLabel("Manage Extensions")
                }
                // Always here, tiles or none: opening it asks the engine for this tab's list again.
                SiteControlsExtensionGrid(model: model, engine: engine, showsAdd: false, manage: manageExtensions) { id in
                    dismiss()
                    // The popup opens once the panel has closed.
                    DispatchQueue.main.async { controller.run(id, for: engine, anchor: anchor) }
                } add: {}
                Text(controller.actions(for: engine).isEmpty ? Self.noExtensionsNote : Self.allowedNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    // One element that says the whole note.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(controller.actions(for: engine).isEmpty ? Self.noExtensionsNote : Self.allowedNote)
            }
            if let site {
                header("Settings", top: controller.isAvailable ? 16 : 0, bottom: 8)
                settingRows(site)
            } else if !controller.isAvailable {
                Text(Self.noSiteNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(width: SiteControlCenterView.width + 20, alignment: .leading)
        .background(PopoverContentSizeKeeper())
    }

    private func settingRows(_ site: SiteControlCenter.Site) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.siteControlSettingRows(for: engine, site: site)) { row in
                SiteControlsSettingRowView(row: row, isDark: colorScheme == .dark,
                                           disclosure: row.hasBlockedList ? $showsBlockedList : nil) { action in
                    if action == .openSiteSettings || action == .openBlockingSettings || action == .reloadPage { dismiss() }
                    model.performSiteSetting(action, on: row, engine: engine, site: site)
                }
                if row.kind == .contentBlocking {
                    SiteControlsBlockedListView(model: model, engine: engine, site: site, isOpen: row.hasBlockedList && showsBlockedList)
                }
            }
        }
        .task { model.siteAccessModel(for: engine)?.refresh() }
    }

    private func manageExtensions() {
        dismiss()
        model.manageExtensions(fromPrivateWindow: window)
    }

    /// The section titles of a browser window's site controls.
    private func header(_ title: String, top: CGFloat, bottom: CGFloat) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.8))
            .padding(.top, top)
            .padding(.bottom, bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}
