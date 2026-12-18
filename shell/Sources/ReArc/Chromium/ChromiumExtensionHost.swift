#if REARC_CHROMIUM
import AppKit
import Observation
import SidebarModel
import SwiftUI

/// The shell's side of Chromium extensions (ABI 1.32–1.33, 1.36, 1.47): the
/// toolbar backend, action popups, side panels, install/uninstall sheets, the
/// logical window report and extension tab requests. Installed by `ChromiumShell`.
final class ChromiumExtensionHost: ExtensionToolbarBackend {
    private let runtime: ChromiumRuntime
    private weak var model: BrowserViewModel?
    let popups: ExtensionPopupPresenter
    let sidePanels: ChromiumSidePanelHost
    /// Replaced by the self-test.
    var prompts: ExtensionPromptPresenting = AlertExtensionPromptPresenter()
    private var openPrompts: [UInt64: ExtensionPromptHandle] = [:]
    private var reporter = ExtensionWindowReporter()
    private var reconcileScheduled = false
    private var safetyTimer: Timer?
    /// Engines whose actions the toolbar shows (refreshed on action events).
    private var shownEngines: [ObjectIdentifier: WeakEngine] = [:]
    private var lastScale: CGFloat = 2
    /// Shown engines without a tab yet, asked again once they have one.
    private var waitingForTab: [ObjectIdentifier: WeakEngine] = [:]

    private struct WeakEngine { weak var engine: ChromiumEngine? }

    /// The engine tab is an extension's popup or side panel shown now (the Task Manager's In use).
    func showsExtensionPage(tab: UInt64) -> Bool {
        (popups.engine != nil && popups.popupTabID == tab) || sidePanels.showsPanel(tab: tab)
    }

    init(runtime: ChromiumRuntime, model: BrowserViewModel) {
        self.runtime = runtime
        self.model = model
        popups = ExtensionPopupPresenter(runtime: runtime)
        sidePanels = ChromiumSidePanelHost(runtime: runtime, model: model)
    }

    @MainActor
    func install() {
        guard let model else { return }
        let capabilities = runtime.capabilities
        model.extensions.backend = self
        model.extensions.isAvailable = capabilities.extensionToolbar
        popups.onChange = { [weak self, weak model, weak popups] in
            // With the page the popup is for: its button lights up in that page's toolbar only.
            let owner = popups?.ownerTabID.flatMap { self?.runtime.engine(forTab: $0) }
            model?.extensions.setOpenPopup(popups?.extensionID, for: owner)
        }
        if capabilities.extensionActions {
            runtime.onExtensionActionEvent = { [weak self] in self?.handleActionEvent($0) }
            runtime.onExtensionPopupCreated = { [weak self] in
                guard let self else { return false }
                return self.popups.adopt($0) || self.sidePanels.adopt($0)
            }
        }
        sidePanels.spaceForLogicalWindow = { [weak self] in self?.reporter.key(forWindowID: $0) }
        sidePanels.install()
        if capabilities.extensionInstallPrompts {
            runtime.onExtensionPrompt = { [weak self] event in MainActor.assumeIsolated { self?.handlePrompt(event) } }
        }
        runtime.onTabClosed = { [weak self] event, _ in
            self?.popups.tabClosed(event.tabID)
            self?.sidePanels.tabClosed(event.tabID)
            self?.reporter.forget(tab: event.tabID)
            // A Little Darni window whose page went without the shell closes with every other
            // such page, in the model (`BrowserViewModel.pageClosed`).
        }
        if capabilities.linkOpenRequests {
            runtime.onLinkOpen = { [weak self] event in MainActor.assumeIsolated { self?.handleLinkOpen(event) } }
        }
        if capabilities.extensionWindows {
            runtime.onExtensionTabRequest = { [weak self] request in MainActor.assumeIsolated { self?.handleTabRequest(request) } }
            observeWindows()
            // Engines made without a store change (an adopted popup tab) are caught here.
            safetyTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcileWindows() }
            }
        }
    }

    // MARK: Toolbar (ABI 1.33)

    func refreshActions(for engine: any WebEngine, scale: CGFloat) {
        guard let chromium = engine as? ChromiumEngine else { return }
        lastScale = scale
        shownEngines = shownEngines.filter { $0.value.engine != nil }
        shownEngines[ObjectIdentifier(chromium)] = WeakEngine(engine: chromium)
        guard chromium.tabID != 0 else { return refreshWhenTabExists(chromium) }
        let tab = chromium.tabID
        runtime.extensionActions(tab: tab, scale: Double(scale)) { [weak self, weak chromium] status, actions in
            guard let self, let chromium, status == .rearcOK, let actions, actions.tabID == chromium.tabID else { return }
            self.model?.extensions.setActions(actions.items, for: chromium)
        }
    }

    /// A restored tab's toolbar asks before its engine has a tab (the profile
    /// is still opening). It was never asked again, so an extension loaded
    /// meanwhile stayed out of its site controls (QA 2026-11-08 #20).
    private func refreshWhenTabExists(_ chromium: ChromiumEngine) {
        let key = ObjectIdentifier(chromium)
        waitingForTab = waitingForTab.filter { $0.value.engine != nil }
        guard waitingForTab[key] == nil else { return }
        waitingForTab[key] = WeakEngine(engine: chromium)
        withObservationTracking { _ = chromium.tabID } onChange: { [weak self, weak chromium] in
            DispatchQueue.main.async {
                self?.waitingForTab[key] = nil
                guard let self, let chromium else { return }
                self.refreshActions(for: chromium, scale: self.lastScale)
            }
        }
    }

    func runAction(_ extensionID: String, for engine: any WebEngine, anchor: NSView?) {
        guard let chromium = engine as? ChromiumEngine, chromium.tabID != 0 else { return }
        if popups.extensionID == extensionID, popups.ownerTabID == chromium.tabID {
            // A second click on the open popup's button closes it, as in Chrome.
            return popups.dismiss()
        }
        popups.dismiss()
        let (status, result, popup) = runtime.runExtensionAction(tab: chromium.tabID, extensionID: extensionID)
        switch result {
        case .popup:
            popups.expect(popupTab: popup, owner: chromium, extensionID: extensionID, anchor: anchor)
        case .sidePanel where model?.privateWindow(showing: chromium) != nil:
            // A private window has no side panel pane. Said, not silent.
            ChromiumLog.info("extension action \(extensionID): side panels are not shown in a private window")
            NSSound.beep()
        case .sidePanel where runtime.capabilities.extensionSidePanels:
            sidePanels.toggle(extensionID, owner: chromium)
        case .sidePanel:
            model?.showToast("Side panel extensions need a newer engine", systemImage: "sidebar.right")
        case .handled:
            break
        case nil:
            ChromiumLog.info("extension action \(extensionID) refused: \(status.rearcName)")
            NSSound.beep()
        }
        refreshActions(for: chromium, scale: lastScale)
    }

    func selectedEngineChanged(_ engine: (any WebEngine)?) {
        // Chromium's ExtensionPopup closes on tab switch; so does this one.
        if let owner = popups.ownerTabID, (engine as? ChromiumEngine)?.tabID != owner { popups.dismiss() }
    }

    private func handleActionEvent(_ event: ChromiumExtensionActionEvent) {
        if event.kind == .popupResized {
            return popups.resize(popupTab: event.popupTabID, width: event.width, height: event.height)
        }
        // Events carry no state: ask again for the tabs on screen.
        for entry in shownEngines.values {
            guard let engine = entry.engine, engine.tabID != 0, event.tabID == 0 || event.tabID == engine.tabID || event.kind != .changed else { continue }
            refreshActions(for: engine, scale: lastScale)
        }
    }

    // MARK: Prompts (ABI 1.32)

    @MainActor
    private func handlePrompt(_ event: ChromiumExtensionPromptEvent) {
        let request = event.request
        switch event.phase {
        case .request:
            let window = runtime.engine(forTab: event.tabID)?.leaseHolder?.window ?? keyBrowserWindow
            let handle = prompts.present(request, in: window) { [weak self] action in
                self?.openPrompts[request.id] = nil
                self?.runtime.respondExtensionPrompt(request.id, action)
            }
            if let handle { openPrompts[request.id] = handle } else { runtime.respondExtensionPrompt(request.id, .cancel) }
        case .cancelled:
            // Withdrawn by the engine: close without a reply.
            openPrompts.removeValue(forKey: request.id)?.close()
        case .installed, .failed:
            let notice = event.notice
            model?.showToast(notice.message, systemImage: notice.succeeded ? "puzzlepiece.extension.fill" : "exclamationmark.triangle")
            for entry in shownEngines.values { if let engine = entry.engine { refreshActions(for: engine, scale: lastScale) } }
        }
    }

    private var keyBrowserWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    // MARK: Logical windows (ABI 1.36)

    /// Spaces are windows to extensions; so is each Little Arc window and each
    /// private window (whose tabs the engine shows only to extensions allowed
    /// in Incognito). The key window's space is focused, unless a Little Arc
    /// or a private window has the keyboard (`extensionWindowFocus`).
    @MainActor
    func logicalWindows() -> [ExtensionLogicalWindow] {
        guard let model else { return [] }
        let store = model.store
        let active = store.activeSpaceID
        let focus = model.extensionWindowFocus
        // Only tabs with an engine can be in a window. Imported spaces hold
        // thousands of tabs without one; looking each up every 2 s cost a
        // frame. Reading every engine also observes one being made.
        let withEngines = Set(model.engineHost.allTabEngines().map(\.0))
        func bridgeTab(_ tab: Tab) -> UInt64? {
            guard withEngines.contains(tab.id),
                  let engine = model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab)) as? ChromiumEngine,
                  engine.tabID != 0 else { return nil }
            return engine.tabID
        }
        var windows: [ExtensionLogicalWindow] = []
        for space in [active] + store.visibleSpaces.map(\.id).filter({ $0 != active }) {
            let tabs = store.displayTabs(in: space)
            let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // The space's own window, then the windows extensions made as its tabs (Open New Windows as Tabs).
            windows += model.extensionSpaceWindows.logicalWindows(
                space: space, tabs: tabs.map(\.id), selected: store.selectedTab(inSpace: space)?.id,
                focused: space == active && focus == .space
            ) { id in withEngines.contains(id) ? byID[id].flatMap(bridgeTab) : nil }
        }
        for record in store.littleArcLiveWindows {
            guard let engine = model.engineHost.existingLittleArcEngine(record.id, profileID: record.profileID) as? ChromiumEngine,
                  engine.tabID != 0 else { continue }
            windows.append(ExtensionLogicalWindow(key: record.id, tabs: [engine.tabID], activeTab: engine.tabID,
                                                  focused: focus == .littleArc(record.id)))
        }
        windows += model.privateLogicalWindows { engine in
            (engine as? ChromiumEngine).flatMap { $0.tabID != 0 ? $0.tabID : nil }
        }
        return windows
    }

    /// Reports what changed; a refused call is retried next time.
    @MainActor
    func reconcileWindows() {
        guard runtime.capabilities.extensionWindows, runtime.isReady, !runtime.isStopping else { return }
        model?.pruneExtensionSpaceWindows()
        for call in reporter.plan(logicalWindows()) where runtime.setExtensionWindow(tab: call.tab, call.state) != .rearcOK {
            reporter.forget(tab: call.tab)
        }
    }

    var reportedWindows: [UInt64: ExtensionWindowState] { reporter.reported }

    func windowID(forSpace space: UUID) -> Int32 { reporter.windowID(for: space) }

    @MainActor
    private func observeWindows() {
        withObservationTracking { _ = logicalWindows() } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reconcileWindows()
                    self.observeWindows()
                }
            }
        }
        reconcileWindows()
    }

    // MARK: Tab requests (ABI 1.36)

    /// tabs.move (tab/114, security PRE §3): the shell's call. Only a plain Today tab moves, inside its
    /// section or into another space of its profile; never pinned, a favorite or split by it; nothing
    /// is selected, shown or focused; 30 moves in 10 s per extension, one toast per burst.
    @MainActor
    private func handleMove(_ request: ExtensionTabRequest) {
        guard let model else { return decline(request, "no browser model") }
        let store = model.store
        let admitted = model.extensionMoveRate.admit(request.extensionID, at: Date())
        guard admitted.allowed else {
            if admitted.firstRefusal {
                model.showToast("\(model.extensionToastName(request.extensionID)) moved many tabs; Darni stopped it",
                                systemImage: "hand.raised")
            }
            return decline(request, "move rate")
        }
        reconcileWindows()
        guard let engine = runtime.engine(forTab: request.tabID), engine.role == .tab else { return decline(request, "not a sidebar tab") }
        // A pane of a split never moves by an extension's request: tabs.move to another window, or
        // windows.create with its tabId, would take it out of its split and of its group
        // (security, tab/122 addition A). The request fails as any declined move does.
        if let refusal = ExtensionTabMove.refusal(forTab: engine.shellID, in: store) { return decline(request, refusal) }
        guard case .tab(let tab)? = store.entry(withID: engine.shellID) else { return decline(request, "not a sidebar tab") }
        let sourceSpace = store.spaceContaining(tabID: tab.id)
        let targetKey = reporter.key(forWindowID: request.windowID)
        // A space's own window (not an extension's window inside one).
        let targetSpace = targetKey.flatMap { model.extensionSpaceWindows.window(withID: $0) == nil ? store.listedSpace(withID: $0)?.id : nil }
        let parent = store.parent(of: tab.id)
        let inSection: Bool = { if case .section(_, .unpinned)? = parent { return true } else { return false } }()
        let currentWindow = reporter.reported[request.tabID]?.windowID
        let siblings: [UUID] = {
            guard case .section(let space, let section)? = parent else { return [] }
            return store.entries(in: .section(spaceID: space, section: section)).compactMap { entry -> UUID? in
                guard case .tab(let other) = entry, let id = runtime.engineTabIDs[other.id],
                      reporter.reported[id]?.windowID == currentWindow else { return nil }
                return other.id
            }
        }()
        let sameProfile = targetSpace.flatMap { store.space(withID: $0)?.profileID } == sourceSpace.flatMap { store.space(withID: $0)?.profileID }
        let shown = store.spaces.contains { store.isSelected(tab.id, inSpace: $0.id) }
        switch ExtensionTabMove.decide(tabID: tab.id, kind: tab.kind, inSplitOrGroup: !inSection || store.splitContaining(tabID: tab.id) != nil,
                                       isShown: shown, sourceSpace: sourceSpace, targetSpace: targetSpace, sameProfile: sameProfile,
                                       index: Int(request.index), siblings: siblings) {
        case .decline(let reason):
            return decline(request, reason)
        case .reorder(let neighbour):
            if let neighbour {
                _ = store.moveItem(tab.id, relativeTo: neighbour, after: false)
            } else if let last = siblings.last(where: { $0 != tab.id }) {
                _ = store.moveItem(tab.id, relativeTo: last, after: true)
            }
        case .toSpace(let space):
            guard store.moveItem(tab.id, to: .section(spaceID: space, section: .unpinned), index: 0) else {
                return decline(request, "could not move")
            }
        }
        reconcileWindows()
        _ = runtime.respondExtensionTabRequest(request.id, tab: request.tabID)
    }

    @MainActor
    private func handleTabRequest(_ request: ExtensionTabRequest) {
        if request.kind == .move { return handleMove(request) }
        guard let model else { return decline(request, "no browser model") }
        let store = model.store
        reconcileWindows()
        // A request made for a private session stays in it (`PrivateTabRequestRule`): its new tab is a
        // tab of the private window, never a sidebar tab or a Little Darni of the off-the-record profile.
        if case .offTheRecord(let session, let parent)? = runtime.profileKey(forEngineProfile: request.profileID) {
            switch PrivateTabRequestRule.answer(for: request) {
            case .decline(let reason):
                return decline(request, reason)
            case .activate:
                break
            case .openPrivateTab:
                // The same cap as the extension's tabs and windows in the profile (FX-01).
                if let refusal = model.extensionWindowRefusal(for: request, profile: parent) { return decline(request, refusal) }
                guard let tabID = runtime.createBlankTab(profile: request.profileID, role: .privateWindow) else {
                    return decline(request, "tab creation failed")
                }
                let pageID = UUID()
                let engine = ChromiumEngine(runtime: runtime, adopting: ChromiumTabEvent.created(profileID: request.profileID, tabID: tabID, url: "about:blank"),
                                            initialURL: URL(string: "about:blank")!, context: EngineProfileContext(profileID: parent, isEphemeral: true),
                                            profileKey: .offTheRecord(session: session, parent: parent), shellID: pageID)
                model.openPrivateTabFromPage(session: session, parentProfileID: parent, opener: runtime.engine(forTab: request.openerTabID),
                                             engine: engine, pageID: pageID, select: request.active)
                reconcileWindows()
                if request.active {
                    answerActive(request, tab: tabID)
                } else {
                    runtime.respondExtensionTabRequest(request.id, tab: tabID)
                }
                return
            }
        }
        // A positive window ID names a space, or a window an extension made as tabs of one.
        let windowKey = request.windowID > 0 ? reporter.key(forWindowID: request.windowID) : nil
        let windowSpace = windowKey.flatMap { store.listedSpace(withID: model.extensionSpaceWindows.window(withID: $0)?.space ?? $0)?.id }
        let active = store.activeSpaceID
        let order = [active] + store.visibleSpaces.map(\.id).filter { $0 != active }
        // An import's new extension: its welcome page waits in the background.
        let quiet = runtime.capabilities.extensionBackgroundTabs && model.quietExtensionInstalls.isQuiet(request.extensionID)
        let placement = ExtensionTabPlacement.resolve(
            request, currentSpace: active, windowSpace: windowSpace, spaces: order, quiet: quiet,
            windowTabSpace: request.kind == .createWindow ? model.extensionWindowTabSpace(for: request.extensionID) : nil
        ) { [runtime] space in
            guard let profile = store.space(withID: space)?.profileID else { return false }
            return runtime.engineProfileID(for: .persistent(profile)) == request.profileID
        }
        switch placement {
        case .decline(let reason):
            decline(request, reason)
        case .activate(let tab) where quiet:
            // It may not bring its page forward either; the tab stays where it is.
            guard runtime.engine(forTab: tab) != nil else { return decline(request, "tab \(tab) is not open") }
            runtime.respondExtensionTabRequestInBackground(request.id, tab: tab)
        case .activate(let tab):
            guard let engine = runtime.engine(forTab: tab) else { return decline(request, "tab \(tab) is not open") }
            if engine.role == .littleArc, let record = model.littleArcWindow(showing: engine) {
                // Its one tab is its active tab already; the window comes forward only for the user.
                if case .follow = model.programMayShow(littleArc: record, source: .extensionRequest) {
                    model.requestLittleArcWindow(record.id)
                }
            } else if let privateWindow = model.privateWindow(showing: engine), let privateTab = privateWindow.tab(showing: engine) {
                // A private tab is its window's active tab once selected there; the window stays where it is.
                privateWindow.select(privateTab.id)
            } else {
                guard let id = model.engineHost.tabID(showing: engine) else {
                    return decline(request, "tab \(tab) is not a sidebar tab")
                }
                let showing = model.extensionActivatedTab(id)
                if showing != .onScreen { ChromiumLog.info("extension tab request \(request.id): tab \(tab) not brought forward (\(showing))") }
            }
            answerActive(request, tab: tab)
        case .newTab(let space):
            if let refusal = model.extensionTabRefusal(for: request, in: space) { return decline(request, refusal) }
            guard let (tabID, tab) = adoptBlankTab(profile: request.profileID, in: space, model: model) else {
                return decline(request, "tab creation failed")
            }
            model.noteExtensionOpenedTab(tab.id, for: request, in: space)
            model.fileExtensionTab(tab.id, for: request, in: space, window: windowKey)
            guard request.active else {
                reconcileWindows()
                runtime.respondExtensionTabRequest(request.id, tab: tabID)
                return
            }
            // A window made as a tab is selected only as the window would have come forward (FX-02).
            let showing = request.kind == .createWindow ? model.extensionWindowTabShown(tab.id)
                : model.extensionActivatedTab(tab.id, newlyOpened: true)
            if showing != .onScreen { ChromiumLog.info("extension tab request \(request.id): new tab \(tabID) not brought forward (\(showing))") }
            answerActive(request, tab: tabID)
        case .backgroundTab(let space):
            if let refusal = model.extensionTabRefusal(for: request, in: space) { return decline(request, refusal) }
            guard let (tabID, tab) = adoptBlankTab(profile: request.profileID, in: space, model: model, atBottom: true) else {
                return decline(request, "tab creation failed")
            }
            model.noteExtensionOpenedTab(tab.id, for: request, in: space)
            model.fileExtensionTab(tab.id, for: request, in: space, window: windowKey)
            reconcileWindows()
            ChromiumLog.info("extension \(request.extensionID) tab request \(request.id) opened in the background (import install)")
            if runtime.respondExtensionTabRequestInBackground(request.id, tab: tabID) != .rearcOK {
                // Refused: answer as before, with the tab active in its space if it asked.
                if request.active {
                    model.extensionActivatedTab(tab.id, newlyOpened: true)
                    answerActive(request, tab: tabID)
                } else {
                    runtime.respondExtensionTabRequest(request.id, tab: tabID)
                }
            }
        case .littleArc:
            // windows.create counts towards the extension's tab rate cap, and its window comes to
            // the front only when the user started it (FX-02): the engine asks for every window as
            // an active one, whatever `focused` the extension gave.
            let profileKey = runtime.profileKey(forEngineProfile: request.profileID)
            if let refusal = model.extensionWindowRefusal(for: request, profile: model.littleArcProfile(for: profileKey)) {
                return decline(request, refusal)
            }
            guard let tabID = runtime.createBlankTab(profile: request.profileID, role: .littleArc) else { return decline(request, "tab creation failed") }
            let event = ChromiumTabEvent.created(profileID: request.profileID, tabID: tabID, url: "about:blank")
            _ = model.adoptChromiumLittleArc(event, profileKey: profileKey, url: URL(string: "about:blank")!,
                                             madeByExtension: request.extensionID)
            reconcileWindows()
            runtime.respondExtensionTabRequest(request.id, tab: tabID)
        }
    }

    /// A blank registry tab in `profile`, adopted as a today tab of `space`
    /// (about:blank in the sidebar too, so selecting it loads nothing over
    /// the navigation the engine starts when the request is answered).
    /// `link`: the tab is for a link opened in a new tab, so its row goes where new tabs open
    /// (`addPageOpenedTab`). An extension's tab, and a pane for a split, is not: the top of
    /// Today, or its end with `atBottom`.
    @MainActor
    private func adoptBlankTab(profile: UInt64, in space: UUID, model: BrowserViewModel, title: String = "New Tab",
                               atBottom: Bool = false, link: LinkTabOpener = .none) -> (UInt64, Tab)? {
        guard let tabID = runtime.createBlankTab(profile: profile, role: .tab) else { return nil }
        let event = ChromiumTabEvent.created(profileID: profile, tabID: tabID, url: "about:blank")
        let blank = URL(string: "about:blank")!
        let tab: Tab
        if case .link(let opener) = link {
            tab = model.addPageOpenedTab(title: title, url: blank, in: space, opener: opener)
        } else {
            tab = atBottom ? model.store.appendTodayTab(title: title, url: blank, in: space)
                : model.store.addTab(kind: .today, title: title, url: blank, in: space)
        }
        let profileID = model.profileID(for: tab)
        let engine = ChromiumEngine(runtime: runtime, adopting: event, initialURL: blank,
                                    context: EngineProfileContext(profileID: profileID),
                                    profileKey: runtime.profileKey(forEngineProfile: profile) ?? .persistent(profileID),
                                    shellID: tab.id)
        engine.onNavigationCommit = { [weak model] url, title in model?.handleTabNavigationCommit(tabID: tab.id, url: url, title: title) }
        model.engineHost.adopt(engine, for: tab, profileID: profileID)
        model.observeFavicon(of: engine, tabID: tab.id)
        return (tabID, tab)
    }

    /// Whether `adoptBlankTab` makes the tab for a link, and the link's own tab when the shell knows it.
    private enum LinkTabOpener {
        case none
        case link(from: Tab.ID?)
    }

    // MARK: Modified link opens (ABI 1.39)

    /// ⌘-click and middle-click: a background tab; ⇧⌘-click: a new tab;
    /// ⇧-click: Little Arc; a split disposition: a pane next to the source.
    /// ⌥⌘ held at the click stays Little Arc (wave 26). The engine navigates
    /// the new tab with the original request once it is answered.
    @MainActor
    private func handleLinkOpen(_ event: ChromiumLinkOpenEvent) {
        guard let model else { return declineLink(event, "no browser model") }
        let store = model.store
        let source = runtime.engine(forTab: event.openerTabID)
        let sourceTab = model.engineHost.tabID(showing: source)
        let placement = LinkOpenPlacement.resolve(disposition: event.disposition, littleArcKeysHeld: model.takeLittleArcClick(),
                                                  sourceTab: sourceTab)
        func inProfile(_ space: UUID) -> Bool {
            guard let profile = store.space(withID: space)?.profileID else { return false }
            return runtime.engineProfileID(for: .persistent(profile)) == event.profileID
        }
        let active = store.activeSpaceID
        let space = sourceTab.flatMap(store.spaceContaining(tabID:)).flatMap { inProfile($0) ? $0 : nil }
            ?? ([active] + store.visibleSpaces.map(\.id)).first(where: inProfile)
        ChromiumLog.info("link open \(event.requestID): disposition \(event.disposition) -> \(placement)")
        // A private window's link opens as a tab of that window, on its session; the engine
        // then navigates it with the page as initiator (F-06). ⌘-click leaves it in the background.
        if case .offTheRecord(let session, let parent)? = runtime.profileKey(forEngineProfile: event.profileID) {
            if case .decline(let reason) = placement { return declineLink(event, reason) }
            guard let tabID = runtime.createBlankTab(profile: event.profileID, role: .privateWindow) else {
                return declineLink(event, "tab creation failed")
            }
            let blank = URL(string: "about:blank")!
            let pageID = UUID()
            let engine = ChromiumEngine(runtime: runtime, adopting: ChromiumTabEvent.created(profileID: event.profileID, tabID: tabID, url: "about:blank"),
                                        initialURL: blank, context: EngineProfileContext(profileID: parent, isEphemeral: true),
                                        profileKey: .offTheRecord(session: session, parent: parent), shellID: pageID)
            model.openPrivateTabFromPage(session: session, parentProfileID: parent, opener: source, engine: engine, pageID: pageID,
                                         select: placement.isActive)
            reconcileWindows()
            runtime.respondLinkOpen(event.requestID, tab: tabID)
            return
        }
        // A link in a Little Darni's page opened in a new tab (⌘-click, ⇧⌘-click, the page
        // menu's new tab): the window expands into the browser window and the link opens
        // there, selected (owner 12-15). A Little Darni placement (⇧-click, ⌥⌘-click, the
        // menu's Open Link in Little Darni) is the person's ask for another one: it stays so.
        if placement.opensTab, let little = source.flatMap(model.littleArcWindow(showing:)) {
            var linkTab: UInt64?
            let expansion = model.expandLittleArc(little.id) { space, opener in
                guard let (tabID, tab) = adoptBlankTab(profile: event.profileID, in: space, model: model,
                                                       title: URL(string: event.url)?.host() ?? "New Tab", link: .link(from: opener)) else {
                    return nil
                }
                linkTab = tabID
                return tab
            }
            if expansion != nil {
                ChromiumLog.info("link open \(event.requestID) from Little Darni \(little.id.uuidString.prefix(8)): the window expanded")
                reconcileWindows()
                guard let linkTab else { return declineLink(event, "tab creation failed") }
                runtime.respondLinkOpen(event.requestID, tab: linkTab)
                return
            }
        }
        switch placement {
        case .decline(let reason):
            declineLink(event, reason)
        case .littleArc:
            guard let tabID = runtime.createBlankTab(profile: event.profileID, role: .littleArc) else { return declineLink(event, "tab creation failed") }
            _ = model.adoptChromiumLittleArc(ChromiumTabEvent.created(profileID: event.profileID, tabID: tabID, url: "about:blank"),
                                             profileKey: runtime.profileKey(forEngineProfile: event.profileID), url: URL(string: "about:blank")!)
            reconcileWindows()
            runtime.respondLinkOpen(event.requestID, tab: tabID)
        case .backgroundTab, .foregroundTab, .split:
            guard let space else { return declineLink(event, "no space in the link's profile") }
            // A link's tab goes where new tabs open, by the link's tab (never into a tab group).
            // A pane for a split is made at the top of Today, as before, and joins the split.
            var linkOpener: LinkTabOpener = .none
            if case .split = placement {} else { linkOpener = .link(from: sourceTab) }
            guard let (tabID, tab) = adoptBlankTab(profile: event.profileID, in: space, model: model,
                                                   title: URL(string: event.url)?.host() ?? "New Tab", link: linkOpener) else {
                return declineLink(event, "tab creation failed")
            }
            // Back with nothing behind it returns to the link's tab (`TabOpeners`).
            if let sourceTab { model.tabOpeners.record(tab.id, openedBy: sourceTab) }
            let show = {
                if placement.isActive, space != store.activeSpaceID { store.selectSpace(space) }
                if case .split(let anchor) = placement, let split = store.splitTab(tab.id, with: anchor) {
                    store.selectSplit(split.id, focusTabID: tab.id)
                    model.loadSelectedIfNeeded()
                } else if placement.isActive {
                    model.selectTab(tab.id)
                }
            }
            // A link the person clicked is their act; a page opening a tab by itself is the page's,
            // and the tab it takes the screen from keeps its video in its strip.
            if event.userGesture { show() } else { model.asProgram(show) }
            reconcileWindows()
            runtime.respondLinkOpen(event.requestID, tab: tabID)
        }
    }

    private func declineLink(_ event: ChromiumLinkOpenEvent, _ reason: String) {
        ChromiumLog.info("link open \(event.requestID) declined: \(reason)")
        runtime.respondLinkOpen(event.requestID, tab: 0)
    }

    /// Answers a request for an active tab. The engine takes the answer only
    /// when it was told the tab is its window's active one: on screen, or the
    /// selected tab of a space that is not (`ExtensionFocusGate`). A tab that
    /// could be neither is declined, so the extension's call fails at once
    /// instead of waiting out the engine's 30 s.
    @MainActor
    private func answerActive(_ request: ExtensionTabRequest, tab: UInt64) {
        reconcileWindows()
        guard !request.active || reporter.reported[tab]?.active == true else {
            return decline(request, "tab \(tab) is not its window's active tab")
        }
        if runtime.respondExtensionTabRequest(request.id, tab: tab) != .rearcOK { decline(request, "the engine refused tab \(tab)") }
    }

    private func decline(_ request: ExtensionTabRequest, _ reason: String) {
        ChromiumLog.info("extension tab request \(request.id) declined: \(reason)")
        runtime.respondExtensionTabRequest(request.id, tab: 0)
    }
}

// MARK: - Action popups

/// The popup of an extension action: its registry tab (view type popup)
/// attached in a borderless panel under the button, sized by the renderer's
/// resize events. It closes on focus loss, Escape, tab switch, a second click
/// and the page's own `window.close()`, as Chromium's ExtensionPopup does.
/// The panel is never closed (only ordered out), so its engine window
/// registration stays valid for the next popup.
final class ExtensionPopupPresenter {
    private struct Pending {
        var popupTab: UInt64
        weak var owner: ChromiumEngine?
        var extensionID: String
        weak var anchor: NSView?
    }

    private let runtime: ChromiumRuntime
    private var pending: Pending?
    private(set) var engine: ChromiumEngine?
    private(set) var popupTabID: UInt64?
    private(set) var ownerTabID: UInt64?
    private(set) var extensionID: String?
    private(set) var size = ExtensionPopupGeometry.initial
    private(set) var resizes = 0
    private weak var anchor: NSView?
    private weak var parent: NSWindow?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    var onChange: (() -> Void)?
    private lazy var panel = ExtensionPopupPanel()

    init(runtime: ChromiumRuntime) {
        self.runtime = runtime
    }

    var window: NSWindow? { engine == nil ? nil : panel }

    func expect(popupTab: UInt64, owner: ChromiumEngine, extensionID: String, anchor: NSView?) {
        pending = Pending(popupTab: popupTab, owner: owner, extensionID: extensionID, anchor: anchor)
    }

    /// The popup tab's created event (registered by `runExtensionAction`).
    func adopt(_ event: ChromiumTabEvent) -> Bool {
        guard let wanted = pending, wanted.popupTab == event.tabID, let owner = wanted.owner else { return false }
        pending = nil
        let url = event.url.flatMap(URL.init(string:)) ?? URL(string: "about:blank")!
        let engine = ChromiumEngine(runtime: runtime, adopting: event, initialURL: url, context: owner.profileContext,
                                    profileKey: runtime.profileKey(forEngineProfile: event.profileID) ?? owner.profileKey,
                                    shellID: UUID(), role: .peek)
        self.engine = engine
        popupTabID = event.tabID
        ownerTabID = owner.tabID
        extensionID = wanted.extensionID
        anchor = wanted.anchor
        size = ExtensionPopupGeometry.initial
        resizes = 0
        present(engine, near: wanted.anchor ?? owner.leaseHolder)
        onChange?()
        return true
    }

    func resize(popupTab: UInt64, width: Int32, height: Int32) {
        guard popupTab == popupTabID else { return }
        size = ExtensionPopupGeometry.clamped(width: width, height: height)
        resizes += 1
        position()
    }

    func tabClosed(_ tab: UInt64) {
        if pending?.popupTab == tab { pending = nil }
        // window.close() in the popup (reason 1), or the engine closed it.
        if tab == popupTabID { dismiss() }
    }

    func dismiss() {
        pending = nil
        guard engine != nil else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        // Detach first: the host leaves the panel and ends its lease.
        ChromiumHostView.dismantleAll(in: panel)
        panel.contentView = NSView()
        parent?.removeChildWindow(panel)
        parent = nil
        panel.orderOut(nil)
        // Releasing the engine force-closes the popup tab (a no-op once the page closed it).
        engine = nil
        popupTabID = nil
        ownerTabID = nil
        extensionID = nil
        onChange?()
    }

    private func present(_ engine: ChromiumEngine, near anchorView: NSView?) {
        let host = NSHostingView(rootView: engine.makeView())
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.masksToBounds = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        if let window = anchorView?.window {
            if parent !== window {
                parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
                parent = window
            }
        }
        position()
        panel.makeKeyAndOrderFront(nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel, event.keyCode == 53 else { return event }
            self.dismiss()
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) {
            [weak self] _ in self?.dismiss()
        }
    }

    /// Below the anchor's leading edge, kept on its screen.
    private func position() {
        let screen = (anchor?.window?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = CGPoint(x: screen.midX - size.width / 2, y: screen.midY)
        if let anchor, let window = anchor.window {
            let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            origin = CGPoint(x: rect.minX, y: rect.minY - 6 - size.height)
        }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        origin.y = max(origin.y, screen.minY)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }
}

final class ExtensionPopupPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: ExtensionPopupGeometry.initial), styleMask: [.borderless],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        title = "Extension popup"
    }

    // The popup's page takes typing (search boxes, forms).
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

#endif
