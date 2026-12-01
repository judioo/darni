import AppKit
import SwiftUI
import SidebarModel

/// Root window layout: sidebar on the left (or the right, P3.14), web content filling the rest,
/// command bar floating centered on top. The window background is the
/// focused space's theme (Arc `WindowTheme`), with the page inset on it as a
/// rounded card; it follows a space swipe and crossfades on other switches. With the sidebar hidden (Cmd+S), pointing
/// at the window's leading edge floats it over the page until the pointer
/// leaves (Arc `SidebarHovering`).
struct BrowserView: View {
    /// The browser window's smallest content size (the Chromium shell sets it on the window).
    static let minimumSize = CGSize(width: 760, height: 520)

    @Bindable var model: BrowserViewModel
    @Environment(\.openWindow) private var openWindow
    /// This window's identity for its own focused space (Arc `focusedSpaceID`).
    @State private var windowID: SidebarWindowID
    /// The space a restored window opens on (nil: the key window's).
    private let initialSpaceID: Space.ID?
    /// This window's space paging (swipe and animated switches).
    @State private var pager = SpacePagerController()
    /// The sidebar item being dragged, as this window sees it: its own
    /// drag, or one from another window that has come over it. The drag is
    /// the model's (`sidebarDrag`), so a drop in any window finds its row.
    private var draggedItemID: UUID? { model.sidebarDragItem(in: windowID) }
    private var draggedItem: Binding<UUID?> { model.sidebarDragBinding(in: windowID) }
    @State private var isNativeFullscreen = false
    @AppStorage(ToolbarURLPreference.key) private var urlInToolbar = ToolbarURLPreference.defaultValue
    @AppStorage(AutoHideAddressBarPreference.key) private var autoHideAddressBar = AutoHideAddressBarPreference.defaultValue
    @Environment(\.colorScheme) private var colorScheme

    init(model: BrowserViewModel, windowID: SidebarWindowID = SidebarWindowID(), initialSpaceID: Space.ID? = nil) {
        self.model = model
        _windowID = State(initialValue: windowID)
        self.initialSpaceID = initialSpaceID
    }

    var body: some View {
        ZStack {
            // ⌘S pushes the sidebar with the card's edge beside it; the card
            // is laid out beside it only at rest (`isSidebarLaidOut(in:)`). Each
            // window reads its own sidebar: ⌘S in one leaves the others alone.
            ZStack(alignment: Alignment(horizontal: placement.side.horizontalAlignment, vertical: .top)) {
                contentCard
                    // ⇧⌘S widening: the sidebar's new rows are laid out at
                    // once, and the card sliding with its edge covers them.
                    .zIndex(model.sidebarMorph(in: windowID).map { $0.isNarrowing ? 0 : 1 } ?? 0)
                if model.isSidebarVisible(in: windowID) || model.isSidebarSliding(in: windowID), !isPageFullscreen {
                    let width = model.sidebarWidth(in: windowID)
                    SidebarView(model: model, draggedItemID: draggedItem)
                        .offset(x: CGFloat(placement.sidebarOffset(reveal: model.sidebarReveal(in: windowID), width: Double(width),
                                                                   growth: model.sidebarGrowth(in: windowID))))
                }
            }
            // An extension's side panel (ABI 1.47) at the window's other
            // edge; one on the sidebar's side is laid out with the card.
            .extensionSidePanel(model.extensions, window: windowID, side: sidePanelLayout.side,
                                topInset: sidePanelLayout.clearsTrafficLights ? TrafficLightPositioner.cardClearance : Self.cardInset,
                                isHidden: isPageFullscreen || sidePanelLayout.isBesideSidebar)
            // The sidebar and card run up under the title bar: the traffic
            // lights sit on the theme like the rest of the sidebar (§4.5).
            .ignoresSafeArea(.container, edges: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A side change swaps the layout once, while both are faded out.
            .opacity(model.sidebarFlipOpacity)
            .background(SpaceThemeBackground(model: model, window: windowID, pager: pager).ignoresSafeArea())

            if !model.isSidebarVisible(in: windowID), model.isSidebarPeeking(in: windowID), !isPageFullscreen {
                let edge = placement.side.edge
                HStack(spacing: 0) {
                    if edge == .trailing { Spacer(minLength: 0) }
                    SidebarView(model: model, draggedItemID: draggedItem)
                        .background(SpaceThemeBackground(model: model, window: windowID, pager: pager))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.25), radius: 12, x: 2 * CGFloat(placement.inward))
                        .padding(.vertical, 6)
                        .padding(edge == .leading ? .leading : .trailing, 6)
                    if edge == .leading { Spacer(minLength: 0) }
                }
                .transition(.move(edge: edge).combined(with: .opacity))
            }

            if model.showsPeek(in: windowID), let session = model.peekSession {
                GeometryReader { proxy in
                    PeekOverlayView(model: model, session: session, layout: peekLayout(windowSize: proxy.size),
                                    bounds: CGRect(origin: .zero, size: proxy.size), accent: model.themeColor(in: windowID),
                                    toast: model.peekToast(in: windowID))
                }
                .ignoresSafeArea()
                .id(session.engineID)
            } else if let closing = model.peekClosing, closing.windowID == nil || closing.windowID == windowID {
                GeometryReader { proxy in
                    PeekClosingCard(closing: closing, layout: peekLayout(windowSize: proxy.size),
                                    bounds: CGRect(origin: .zero, size: proxy.size))
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .id(closing.id)
            }

            boostEditorChrome

            if model.sidebarRecoveredFromCorruption {
                VStack {
                    Text("Recovered from a corrupted file — your previous state was preserved separately")
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 8)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            }

            if model.showsCommandBar(in: windowID) {
                // Arc does not dim the page: a clear layer only takes the click that closes the bar.
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { model.dismissCommandBar() }
                // Centred on the window, not the card, its top 38 % down (ARC-RECORDING-ANALYSIS.md §8).
                GeometryReader { geometry in
                    commandBar(width: min(CommandBarOverlay.arcWidth, geometry.size.width - 40))
                        .frame(maxWidth: .infinity)
                        .padding(.top, max(20, min(geometry.size.height * CommandBarOverlay.topFraction,
                                                   geometry.size.height - 440 - model.commandBarTabGroupsRoom)))
                }
                .ignoresSafeArea()
            }

            if let switcher = model.tabSwitcher, isKeyWindowSheetOwner {
                TabSwitcherOverlay(
                    session: switcher,
                    theme: model.shownTheme(in: windowID),
                    favicon: { item in model.store.tab(withID: item.id).flatMap { model.favicon(for: $0) } },
                    thumbnail: { item in TabThumbnails.shared.image(forTabID: item.id, url: item.url) },
                    onSelect: { model.selectTabSwitcherItem($0) }
                )
                .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) { BrowserProbeMarkers(model: model, window: windowID, pager: pager) }
        .task { await SiteControlsPreview.openWhenReady(in: model) }
        .tint(model.themeColor(in: windowID))
        .environment(\.themeChrome, themeChrome)
        .environment(\.sidebarWindow, windowID)
        .environment(\.spacePager, pager)
        // Arc's bar is complete in its first frame and gone in one: no
        // transition either way (COMMAND-BAR §10, 2026-11-12 recordings).
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .background(
            DragSessionEndMonitor(isActive: draggedItemID != nil) { model.endSidebarDrag() }
                .frame(width: 0, height: 0)
        )
        // Wherever the drag ended (a drop, or let go over nothing), a pane chip's drag ends with it.
        .onChange(of: draggedItemID) { _, dragged in
            if dragged == nil { model.sidebarDragEnded() }
        }
        .background(WindowFullscreenReader { fullscreen, window in
            model.nativeFullscreenChanged(fullscreen, window: window)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { isNativeFullscreen = fullscreen }
        }.frame(width: 0, height: 0))
        .background(
            WindowOcclusionReader { model.handleWindowOcclusion($0) }
                .frame(width: 0, height: 0)
        )
        // Arc hides the traffic lights with the sidebar (ARC-RECORDING-ANALYSIS.md §3).
        // With the sidebar on the right they stay at the top left, in the card's toolbar strip.
        .background(TrafficLightPositioner(isHidden: !showsTrafficLights,
                                           centreY: trafficLightsCentreY)
            .frame(width: 0, height: 0))
        // The shown space's Appearance (Automatic, Light, Dark) sets the
        // window's, which its pages, easels and notes follow.
        .background(
            WindowAppearanceSetter(appearance: model.shownTheme(in: windowID).appearance)
                .frame(width: 0, height: 0)
        )
        .background(
            WindowKeyObserver(
                onBecameKey: { model.windowBecameKey(windowID) },
                onClose: { model.forgetBrowserWindow(windowID) },
                onWindow: { model.noteBrowserWindow($0, id: windowID) }
            )
            .frame(width: 0, height: 0)
        )
        .background(
            SidebarEdgeHoverMonitor(
                placement: placement,
                isEnabled: !model.isSidebarVisible(in: windowID) && !isPageFullscreen,
                isPeeking: model.isSidebarPeeking(in: windowID),
                dismissWidth: model.sidebarWidth(in: windowID) + 36,
                onChange: { model.setSidebarPeeking($0, in: windowID) }
            )
            .frame(width: 0, height: 0)
        )
        .navigationTitle(contentTitle)
        .modifier(ProfileMoveAlert(model: model, isOwner: isKeyWindowSheetOwner))
        // One model serves every window, so each shared sheet and alert is
        // presented by the key window alone: otherwise every open window
        // puts up its own copy of the same question.
        .sheet(isPresented: Binding(
            get: { model.isCapturePreviewPresented && isKeyWindowSheetOwner },
            set: { model.isCapturePreviewPresented = $0 }
        )) {
            if let record = model.lastCapturePreview {
                CapturePreviewSheet(record: record, model: model)
            }
        }
        .alert("Capture failed", isPresented: Binding(
            get: { model.captureErrorMessage != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.captureErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.captureErrorMessage ?? "")
        }
        .alert("Default Browser", isPresented: Binding(
            get: { model.defaultBrowserMessage != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.defaultBrowserMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.defaultBrowserMessage = nil }
        } message: {
            Text(model.defaultBrowserMessage ?? "")
        }
        .onAppear {
            ExternalLinkRouter.shared.attach(model)
            model.installTabSwitcherMonitor()
            model.startLittleArcHotkey()
            model.openSidebarMode(for: windowID)
            model.store.registerWindow(windowID, spaceID: initialSpaceID)
            stripCloseWindowShortcut()
            model.restoreLittleArcWindowsIfNeeded()
        }
        // Any other item shown in this window (a shortcut, a space switch)
        // closes its Library for good.
        .onChange(of: model.selectedItemID(in: windowID)) { _, _ in
            model.library.closeStale { model.selectedItemID(in: $0) }
        }
        .onChange(of: model.littleArcOpenRequests) { _, requests in
            for id in requests {
                openWindow(id: "littleArc", value: id)
            }
            if !requests.isEmpty {
                model.clearLittleArcOpenRequests()
            }
        }
        .onChange(of: model.isAirTrafficControlPresented) { _, presented in
            guard presented else { return }
            model.isAirTrafficControlPresented = false
            openWindow(id: "airTrafficControl")
        }
        .onChange(of: model.privateWindowOpenRequests) { _, requests in
            for id in requests {
                openWindow(id: "private", value: id)
            }
            if !requests.isEmpty {
                model.clearPrivateWindowOpenRequests()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.prepareForQuit()
        }
        .sheet(isPresented: Binding(
            get: { model.legacyBoostEditorID != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.legacyBoostEditorID = nil } }
        )) {
            if let id = model.legacyBoostEditorID {
                LegacyBoostEditorView(model: model, packageID: id)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.spaceEditorID != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.spaceEditorID = nil } }
        )) {
            if let id = model.spaceEditorID {
                SpaceEditorView(model: model, spaceID: id)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.isExtensionReinstallPresented && isKeyWindowSheetOwner },
            set: { model.isExtensionReinstallPresented = $0 }
        )) {
            if let session = model.extensionReinstallSession {
                ExtensionReinstallView(session: session)
            }
        }
        .modifier(SidebarPersonalizationSheets(model: model, isOwner: isKeyWindowSheetOwner))
        .alert(model.pendingRename?.alertTitle ?? "Rename", isPresented: Binding(
            get: { model.pendingRename != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.pendingRename = nil } }
        )) {
            TextField("Name", text: $model.pendingRenameText)
            Button("Cancel", role: .cancel) { model.pendingRename = nil }
            Button("Save") { model.commitRename() }
        } message: {
            if case .tab = model.pendingRename {
                Text("Leave empty to use the page title.")
            }
        }
        .alert(model.pendingDeletionMessage.title, isPresented: Binding(
            get: { model.pendingDeletion != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.pendingDeletion = nil } }
        )) {
            Button("Cancel", role: .cancel) { model.pendingDeletion = nil }
            Button(model.pendingDeletionMessage.action, role: .destructive) { model.confirmPendingDeletion() }
        } message: {
            Text(model.pendingDeletionMessage.message)
        }
        .modifier(SessionCrossingAlert(
            text: model.pendingSpaceProfileChange.map(model.spaceProfileChangeMessage),
            isPresented: { model.pendingSpaceProfileChange != nil && isKeyWindowSheetOwner },
            cancel: { model.pendingSpaceProfileChange = nil },
            confirm: { model.confirmSpaceProfileChange() }
        ))
        .alert("Rename Profile", isPresented: Binding(
            get: { model.pendingProfileRenameID != nil && isKeyWindowSheetOwner },
            set: { if !$0 { model.pendingProfileRenameID = nil } }
        )) {
            TextField("Name", text: $model.pendingProfileRenameName)
            Button("Cancel", role: .cancel) { model.pendingProfileRenameID = nil }
            Button("Save") {
                if let id = model.pendingProfileRenameID {
                    _ = model.store.renameProfile(id, to: model.pendingProfileRenameName)
                }
                model.pendingProfileRenameID = nil
            }
        }
    }

    private func commandBar(width: CGFloat) -> some View {
        CommandBarContainer(model: model, width: width)
    }

    /// The focused space's chrome colours in its resolved appearance, or
    /// Create a Space's draft while the window shows it.
    private var themeChrome: ThemeChromeColors {
        let theme = model.shownTheme(in: windowID)
        let dark = theme.appearance.isDark(systemDark: SystemAppearance.isDark(colorScheme))
        let id = model.isCreatingSpace(in: windowID) ? SpaceCreationSession.pageID : model.space(in: windowID).id
        return model.themeColors.colors(for: id, theme: theme, dark: dark)
    }

    /// The Peek centred beside a laid-out sidebar, else in the whole window;
    /// a fullscreen Peek page fills the window.
    private func peekLayout(windowSize: CGSize) -> PeekLayout {
        model.peekLayout(in: windowID, windowSize: windowSize)
    }

    private var pageCardLayout: PageCardLayout {
        PageCardLayout(isNativeFullscreen: isNativeFullscreen, isPageFullscreen: isPageFullscreen)
    }

    private var placement: SidebarPlacement { model.sidebarPlacement(in: windowID) }
    private var sidePanelLayout: SidePanelLayout { model.sidePanelLayout }

    /// The card's toolbar strip, when shown (it holds the traffic lights with
    /// the sidebar on the right). A mini sidebar has no room for the URL
    /// field and buttons, so the strip shows whatever the setting.
    private var showsCardToolbar: Bool {
        (urlInToolbar || model.isMiniSidebar(in: windowID)) && !isPageFullscreen
            && model.librarySection(in: windowID)?.coversPage != true && model.selectedEaselRef(in: windowID) == nil
    }

    /// The strip holds its place at the card's top. An auto-hiding one slides
    /// over the page instead, so the card and traffic lights are laid out as
    /// without a strip: the buttons never float over the page.
    private var reservesCardToolbar: Bool {
        showsCardToolbar && !autoHideAddressBar
    }

    /// Arc's height in the sidebar's top row; on the right, the card toolbar's middle.
    private var trafficLightsCentreY: CGFloat {
        guard !placement.trafficLightsInSidebar, reservesCardToolbar else { return TrafficLightPositioner.centreY }
        return Self.cardInset + CardToolbarView.height / 2
    }

    /// This window shows a page in HTML fullscreen: only the page, edge to edge.
    private var isPageFullscreen: Bool {
        model.isHTMLFullscreen(in: windowID)
    }


    /// Only the key window presents the shared sheets.
    private var isKeyWindowSheetOwner: Bool {
        model.store.keyWindowID == nil || model.store.keyWindowID == windowID
    }

    private var contentTitle: String {
        if let section = model.librarySection(in: windowID) {
            return section.title
        }
        if let ref = model.selectedEaselRef(in: windowID) {
            return model.easelTitle(for: ref)
        }
        return model.selectedTab(in: windowID)?.displayTitle ?? "Darni"
    }

    /// Removes ⌘W from File > Close Window so the Tabs menu's Close Tab
    /// command is the only ⌘W in the app. The window can still be closed
    /// with the red traffic-light button.
    private func stripCloseWindowShortcut() {
        guard let mainMenu = NSApp.mainMenu else { return }
        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            for item in submenu.items
            where item.keyEquivalent == "w"
                && item.keyEquivalentModifierMask == .command
                && item.action == NSSelectorFromString("performClose:") {
                item.keyEquivalent = ""
            }
        }
    }

    /// Shown while the focused tab is not at 100%; clicking resets it (Cmd+0).
    /// At the card's top right, so a sidebar or side panel beside it on the right moves it in.
    /// A split draws it in the focused pane instead (`SplitContentView`).
    @ViewBuilder
    private var zoomBadge: some View {
        if shownSplit == nil, let engine = model.focusedEngine(in: windowID) {
            PageZoomBadge(engine: engine, topInset: showsCardToolbar ? CardToolbarView.height : 0)
        }
    }

    @ViewBuilder
    private var boostEditorChrome: some View {
        if let draft = model.boostEditorDraft(in: windowID) {
            VStack {
                if draft.pickerActive {
                    Text("Pick an element — Esc to cancel")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 12)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(draft.pickerActive)

            BoostEditorDrawerView(model: model, draft: draft)
        }
    }

    /// The page as a rounded card inset on the theme background (Arc's
    /// content frame, THEMES.md §4.3): 10 pt from the top, right and bottom,
    /// flush with the sidebar, 8 pt corners and a soft shadow. Its own fill
    /// is 62 % white over the theme, so an empty card is tinted by it and
    /// changes colour with a swipe. With
    /// "URL in toolbar" on, the toolbar strip sits at its top (§4.4). With
    /// the sidebar hidden it is inset on every side. With the sidebar on the
    /// right it is the mirror, and without the strip its top clears the
    /// traffic lights. An extension side panel on the sidebar's side sits
    /// between the two: the sidebar's lead is outside both, so ⌘S and the
    /// Library's widening move the pane with the card (`SidePanelLayout`). In
    /// HTML fullscreen the same view loses its inset and
    /// corners: a different view tree would detach the page, which ends fullscreen.
    private var contentCard: some View {
        let fullscreen = isPageFullscreen
        let layout = pageCardLayout
        let radius = CGFloat(layout.radius)
        let inset = CGFloat(layout.inset)
        let showsToolbar = showsCardToolbar
        let placement = placement
        let topInset = CGFloat(layout.topInset(showsToolbar: reservesCardToolbar, trafficLightsInSidebar: placement.trafficLightsInSidebar,
                                               trafficLightClearance: Double(TrafficLightPositioner.cardClearance)))
        let sidebarWidth = model.sidebarWidth(in: windowID)
        // The Library widening the sidebar moves the page without laying it out again.
        let growth = fullscreen ? nil : model.sidebarGrowth(in: windowID)
        // ⇧⌘S moving the sidebar's edge: the page is laid out once, as for ⌘S.
        let morph = fullscreen || growth != nil ? nil : model.sidebarMorph(in: windowID)
        let slide = fullscreen ? SidebarSlide() : SidebarSlide(
            reveal: model.sidebarReveal(in: windowID), width: sidebarWidth, inset: inset,
            showing: model.isSidebarVisible(in: windowID), laidOut: model.isSidebarLaidOut(in: windowID), morph: morph
        )
        let shape = CardShape(radius: radius, sidebarCut: slide.cut, cutEdge: placement.cardSidebarEdge)
        let panelLayout = sidePanelLayout
        let lead = fullscreen ? 0 : SidePanelLayout.lead(sidebarLaidOut: model.isSidebarLaidOut(in: windowID),
                                                          sidebarWidth: growth.map(\.from) ?? morph?.layoutWidth ?? Double(sidebarWidth),
                                                          inset: Double(inset))
        // A split's panes are cards of their own, each with its own row (SPLIT-VIEW §3.1).
        let splitCards = !fullscreen && shownSplit != nil
        let pageTab = model.startupDeferred || shownSplit != nil ? nil : model.selectedTab(in: windowID)
        return AddressBarContainer(
            showsToolbar: showsToolbar && shownSplit == nil,
            holdsForAddressEditing: model.addressBarHasKeyboardFocus(for: model.selectedTab(in: windowID)?.id, in: windowID),
            revealOrigin: pageTab.flatMap { PageOrigin.of($0.url) },
            holdsForPrompt: pageTab.flatMap(model.shownEngine(for:))?.pagePrompts.asksUser ?? false,
            container: model.containerLabel(for: pageTab.flatMap(model.shownEngine(for:)), tab: pageTab)
        ) {
            contentArea
                .overlay {
                    if let session = model.pageCaptureSession,
                       session.window == nil ? isKeyWindowSheetOwner : session.window == windowID {
                        PageCaptureOverlay(model: model)
                    }
                }
                .overlay {
                    // Only for a drag that began in this window: on another window's
                    // page a sidebar drag drops nothing, as before.
                    if let dragged = draggedItemID, model.sidebarDragBegan(in: windowID),
                       model.canDropToSplit(dragged, in: windowID) {
                        ContentSplitDropZone(draggedItemID: dragged, accent: model.themeColor(in: windowID)) { id, edge in
                            model.endSidebarDrag()
                            return model.dropToSplit(id, edge: edge, in: windowID)
                        }
                    }
                }
        } toolbar: {
            CardToolbarView(model: model, trafficLightsClearance: cardToolbarTrafficLightsClearance)
        }
        .shellToast(model.cardToast(in: windowID),
                    toolbarHeight: showsCardToolbar ? CardToolbarView.height : 0,
                    openSettings: { model.showSettings($0) }, undo: { model.runToastUndo() }) { start in
            if start { model.startPendingExtensionReinstall() } else { model.postponePendingExtensionReinstall() }
        }
        // In every browser window, key or not, until it is answered in one of them.
        .overlay(alignment: .top) {
            ExtensionWindowNoticeLayer(model: model, window: windowID, toolbarHeight: showsCardToolbar ? CardToolbarView.height : 0)
        }
        // DB-01: an extension's debugger controls a page shown here: an edge and a strip with Stop.
        .overlay(alignment: .top) {
            DebuggerMarkerLayer(model: model, tabIDs: Array(model.visibleTabIDs(in: windowID)),
                                toolbarHeight: showsCardToolbar ? CardToolbarView.height : 0,
                                topOffset: model.extensionWindowNotice(in: windowID) == nil ? 0 : ShellToastView.height + 6)
        }
        // DB-01: sessions on targets with no tab, in every browser window.
        .overlay(alignment: .top) {
            DebuggerAppNoticeLayer(model: model, toolbarHeight: showsCardToolbar ? CardToolbarView.height : 0,
                                   topOffset: (model.extensionWindowNotice(in: windowID) == nil ? 0 : ShellToastView.height + 6)
                                       + (model.visibleTabIDs(in: windowID).contains(where: model.debuggerSessions.isDebugged)
                                          ? ShellToastView.height + 6 : 0))
        }
        // The whole card, its toolbar strip too, as in Arc.
        .overlay {
            PeekBackdropWash(isShown: model.showsPeek(in: windowID) && !model.isPeekPageFullscreen) {
                SpaceThemeBackground(model: model, window: windowID, pager: pager)
            }
        }
        .clipShape(shape)
        .background(shape.fill(splitCards ? .clear : cardFill))
        .background(CardShadow(shape: shape).opacity(layout.showsDecoration ? 1 : 0))
        .overlay { LibrarySpacesOverlay(model: model, window: windowID) }
        .overlay(alignment: .topTrailing) { if !fullscreen { zoomBadge } }
        .padding(.top, topInset)
        .padding(.bottom, inset)
        .padding(.horizontal, inset)
        .extensionSidePanel(model.extensions, window: windowID, side: panelLayout.side, topInset: topInset,
                            paneOffset: CGFloat(panelLayout.paneOffset(sidebarCut: Double(slide.cut))),
                            isHidden: fullscreen || !panelLayout.isBesideSidebar)
        .padding(placement.side.edgeSet, CGFloat(lead))
        .offset(x: CGFloat(placement.pageOffset(slide: Double(slide.offset), growth: growth)))
        .ignoresSafeArea(edges: fullscreen ? .all : [])
    }

    /// With the sidebar on the right, or a mini one on the left, the
    /// toolbar's first glyph starts after the traffic lights: past the window
    /// x they end at, less where the card starts.
    private var cardToolbarTrafficLightsClearance: CGFloat {
        guard !placement.trafficLightsInSidebar, showsTrafficLights, reservesCardToolbar else { return 0 }
        let cardStart = placement.side == .left ? model.sidebarWidth(in: windowID) : Self.cardInset
        return max(0, TrafficLightPositioner.titlebarWidth - cardStart)
    }

    /// The split the content area shows, if it shows one (`contentArea`'s order).
    private var shownSplit: SplitViewItem? {
        guard !model.startupDeferred, model.librarySection(in: windowID)?.coversPage != true,
              model.selectedEaselRef(in: windowID) == nil else { return nil }
        return model.activeSplit(in: windowID)
    }

    /// The traffic lights show with the sidebar, as in Arc (ARC-RECORDING-ANALYSIS.md §3).
    private var showsTrafficLights: Bool {
        (model.isSidebarVisible(in: windowID) || model.isSidebarPeeking(in: windowID)) && !isPageFullscreen
    }

    static let cardInset: CGFloat = 10
    static let cardRadius: CGFloat = 8

    /// About 62 % white over the theme in light: saturated themes put it
    /// at 0.60–0.65 (2026-11-06-space-swipe-feel-and-new-space.md §2.2; the
    /// pale default gave ≈ 70 %). In dark the card has no wash: an empty page
    /// shows the gradient at full strength (ARC-RECORDING-ANALYSIS.md §2.7).
    private var cardFill: Color {
        themeChrome.isWindowDark ? Color.clear : Color.white.opacity(0.62)
    }

    @ViewBuilder
    private var contentArea: some View {
        if model.startupDeferred {
            Color.clear.accessibilityLabel("Loading page")
        } else if let ref = model.selectedEaselRef(in: windowID),
           let document = model.easelDocument(forSidebarItem: ref.id) {
            if document.kind == .note {
                NoteEditorView(model: model, sidebarItemID: ref.id, document: document)
                    .id(document.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EaselEditorView(model: model, sidebarItemID: ref.id, document: document)
                    .id(document.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let split = model.activeSplit(in: windowID) {
            SplitContentView(
                split: split, model: model, accent: model.themeColor(in: windowID),
                showsRows: SplitPaneToolbarLayout.showsRows(urlInToolbar: showsCardToolbar, pageFullscreen: isPageFullscreen),
                showsCards: !isPageFullscreen, cardFill: cardFill,
                cardLayout: pageCardLayout,
                trafficLightsClearance: cardToolbarTrafficLightsClearance
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let tab = model.selectedTab(in: windowID) {
            // Views only look engines up; the model makes them (`shownEngine(for:)`).
            if let engine = model.shownEngine(for: tab) {
                tabPage(tab, engine: engine)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: tab.id) { model.loadShownTab(tab.id) }
            }
        } else {
            // Arc's empty card is blank: only the card fill shows.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("No tab selected. Press ⌘T to open one.")
        }
    }

    /// The selected tab's page, with DevTools docked or in the tab when open.
    @ViewBuilder
    private func tabPage(_ tab: Tab, engine: any WebEngine) -> some View {
            if let inTab = model.devToolsInTab(for: tab.id) {
                DevToolsInTabLayout(layout: inTab.layout, view: inTab.view) {
                    engine.makeView()
                        .id(tab.id)
                        .pageReturnVeil(model, tabID: tab.id)
                        .pageStatus(engine.activity) { engine.reload() }
                        .findBar(model.findBar, for: engine)
                        .readerOverlay(model, tabID: tab.id, engine: engine)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let frontend = model.dockedDevTools(for: tab.id) {
                DevToolsDockedLayout(model: model, tabID: tab.id, frontend: frontend) {
                    engine.makeView()
                        .id(tab.id)
                        .pageReturnVeil(model, tabID: tab.id)
                        .pageStatus(engine.activity) { engine.reload() }
                        .findBar(model.findBar, for: engine)
                        .readerOverlay(model, tabID: tab.id, engine: engine)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                engine.makeView()
                    .id(tab.id)
                    .pageReturnVeil(model, tabID: tab.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pageStatus(engine.activity) { engine.reload() }
                    .findBar(model.findBar, for: engine)
                    .readerOverlay(model, tabID: tab.id, engine: engine)
            }
    }
}

/// The card's shadow without its shape: black 22 %, radius 3, 1.25 pt down,
/// fitted pixel by pixel to the capture (THEMES.md §4.3 estimated σ 3.5,
/// y 2.5). The shape itself is cut out, so the card's translucent fill is
/// not darkened by the shadow underneath it.
private struct CardShadow: View {
    let shape: CardShape

    var body: some View {
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1.25)
            .mask {
                Rectangle()
                    .padding(-24)
                    .overlay { shape.blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// Where the card sits while ⌘S slides (ARC-RECORDING-ANALYSIS.md §3). The
/// sidebar's right edge is at `reveal × width`. Hiding, the card is already
/// laid out wide and the strip the sidebar still covers is cut away
/// (`cut`). Showing, the wide card moves right with the edge (`offset`)
/// until it is laid out narrow at the end.
struct SidebarSlide: Equatable {
    var cut: CGFloat = 0
    var offset: CGFloat = 0

    init() {}

    init(reveal: Double, width: CGFloat, inset: CGFloat, showing: Bool, laidOut: Bool, morph: SidebarWidthMorph? = nil) {
        let edge = CGFloat(reveal) * width
        if !showing { cut = max(0, edge - inset) }
        if showing, !laidOut { offset = CGFloat(reveal) * (width - inset) }
        // ⇧⌘S: a narrowing cuts what the receding edge still covers; a
        // widening slides the page with it (`SidebarWidthMorph`).
        if let morph, showing, laidOut {
            cut = CGFloat(morph.pageCut)
            offset = CGFloat(morph.pageOffset)
        }
    }
}

/// The card's rounded rectangle less a strip at its edge beside the sidebar
/// (the part a sliding sidebar still covers). The strip animates with the sidebar.
struct CardShape: Shape {
    var radius: CGFloat
    var sidebarCut: CGFloat = 0
    var cutEdge: SidebarSide = .left

    var animatableData: CGFloat {
        get { sidebarCut }
        set { sidebarCut = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let card = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        let cut = min(max(sidebarCut, 0), rect.width)
        guard cut > 0 else { return card }
        let minX = cutEdge == .left ? rect.minX + cut : rect.minX
        return card.intersection(Path(CGRect(x: minX, y: rect.minY, width: rect.width - cut, height: rect.height)))
    }
}

/// Watches pointer movement in its window: reports `true` when the pointer
/// reaches the sidebar's edge while the sidebar is hidden, `false` once it moves
/// clear of the floating sidebar. A local event monitor sees moves over web
/// content too (WKWebView or the Chromium host view), which SwiftUI hover
/// tracking on an overlay would not reliably get.
struct SidebarEdgeHoverMonitor: NSViewRepresentable {
    var placement = SidebarPlacement(side: .left)
    var isEnabled: Bool
    var isPeeking: Bool
    /// This far from the edge the floating sidebar hides again (its width plus a margin).
    var dismissWidth: CGFloat
    var onChange: (Bool) -> Void

    static let revealWidth: CGFloat = 4

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.view = view
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak coordinator = context.coordinator] event in
            coordinator?.handle(event)
            return event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        nsView.window?.acceptsMouseMovedEvents = true
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator {
        var parent: SidebarEdgeHoverMonitor
        weak var view: NSView?
        var monitor: Any?

        init(parent: SidebarEdgeHoverMonitor) { self.parent = parent }

        func handle(_ event: NSEvent) {
            guard parent.isEnabled, let window = view?.window, event.window === window else { return }
            let x = Double(event.locationInWindow.x)
            let y = event.locationInWindow.y
            let width = Double(window.frame.width)
            let inside = y >= 0 && y <= window.frame.height
            let placement = parent.placement
            if !parent.isPeeking, inside,
               placement.revealsPeek(x: x, windowWidth: width, revealWidth: Double(SidebarEdgeHoverMonitor.revealWidth)) {
                parent.onChange(true)
            } else if parent.isPeeking,
                      placement.dismissesPeek(x: x, windowWidth: width, dismissWidth: Double(parent.dismissWidth)) || !inside {
                parent.onChange(false)
            }
        }
    }
}

/// The page's zoom while it is not at 100%; a click resets it (⌘0). Over the
/// page's top right, under its toolbar row (`topInset`) so it covers neither
/// the split nor the site controls button.
struct PageZoomBadge: View {
    let engine: any WebEngine
    var topInset: CGFloat = 0

    var body: some View {
        if !PageZoom.isDefault(engine.zoomFactor) {
            Button("\(PageZoom.percent(engine.zoomFactor))%") {
                engine.setZoomFactor(PageZoom.factor(after: .reset, from: engine.zoomFactor))
            }
            .buttonStyle(.plain)
            .font(.caption.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(10)
            .padding(.top, topInset)
            .help("Page zoom — click to reset to 100% (⌘0)")
        }
    }
}

/// Move to Profile's one confirmation, for one row or a whole selection
/// (`BrowserViewModel.requestProfileMove`).
private struct ProfileMoveAlert: ViewModifier {
    let model: BrowserViewModel
    let isOwner: Bool

    func body(content: Content) -> some View {
        content.modifier(SessionCrossingAlert(
            text: model.pendingProfileMove.map(model.profileMoveMessage),
            isPresented: { model.pendingProfileMove != nil && isOwner },
            cancel: { model.pendingProfileMove = nil },
            confirm: { model.confirmProfileMove() }
        ))
    }
}

/// The one question asked before a page changes session, on the window it is
/// asked of: Move to Profile for tabs, Change Profile for a space and its tabs
/// (here and in the space editor), and Little Darni's Open in for a space of
/// another profile or container. Cancel and one action, with the three texts
/// from the model. `isPresented` is read from the model each time it is asked,
/// so an answer given elsewhere takes the alert down.
struct SessionCrossingAlert: ViewModifier {
    let text: (title: String, message: String, action: String)?
    let isPresented: () -> Bool
    let cancel: () -> Void
    let confirm: () -> Void

    func body(content: Content) -> some View {
        content.alert(text?.title ?? "", isPresented: Binding(
            get: { isPresented() },
            set: { if !$0 { cancel() } }
        )) {
            Button("Cancel", role: .cancel) { cancel() }
            Button(text?.action ?? "") { confirm() }
        } message: {
            Text(text?.message ?? "")
        }
    }
}
