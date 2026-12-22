import AppKit
import Combine
import Security
import SwiftUI
import SidebarModel

/// Glues the pure model (`SidebarStore`) to the chrome: selection side
/// effects (loading the engine), the command-bar overlay, and sidebar
/// visibility. Keyboard shortcuts and views both drive the app through here.
@Observable
final class BrowserViewModel {

    struct PeekSession: Equatable {
        var url: URL
        var title: String
        var engineID: UUID
        var profileID: Profile.ID
        /// The tab whose page opened it (nil from the command bar): Open in Split View joins it.
        var sourceTabID: Tab.ID? = nil
        /// The browser window it shows in (nil: whichever is key).
        var windowID: SidebarWindowID? = nil
        /// The click it grows from and shrinks back to, in that window (top-left origin).
        var origin: CGPoint? = nil
    }

    /// A closed Peek's card shrinking back to its click, for `PeekMotion.closeDuration`.
    struct PeekClosing: Equatable {
        let id = UUID()
        var windowID: SidebarWindowID?
        var origin: CGPoint?
    }

    enum CommandBarURLIntent: Equatable {
        case peek
        case littleArc
    }
    let store: SidebarStore
    let engineHost = EngineHost()
    /// The reader view: open readers, which pages are articles, its appearance (docs/FEATURE-SPECS/READER-VIEW.md).
    /// Settable only so a test can give it scratch defaults before anything reads it.
    @ObservationIgnored var reader = ReaderCenter()
    @ObservationIgnored let themeColors = SpaceThemeColorCache()
    let easelStore = EaselDocumentStore()
    let captureFileStore = CaptureFileStore()
    let faviconStore: FaviconStore
    /// Profile pictures, beside the sidebar file.
    @ObservationIgnored let avatarImages: ProfileAvatarImageStore
    let persistence: SidebarFilePersistence
    private let syncPipeline: SyncOutboundPipeline
    let syncEngine: SyncEngine
    private(set) var syncStatus: SyncEngineStatus = .local
    /// Settings > iCloud Sync; nil when this build has no iCloud entitlement.
    var syncDetails: SyncStatusDetails?
    /// What the last look at iCloud found (Settings › Account's iCloud box); nil until one
    /// finished. Kept for the session: a look runs again only when asked (the refresh arrow).
    var cloudDetection: CloudSidebarDetection?
    /// A look under way, and how far it got.
    var cloudLook: CloudLookState = .idle
    /// The switch was pressed and waits for the look before it does anything.
    var syncSwitchWaiting = false
    /// The profiles Put in iCloud… turns the switch on for (`putInICloud`).
    @ObservationIgnored var syncPuttingInICloud: Set<Profile.ID> = []
    @ObservationIgnored var cloudCheckWaiters: [(CloudSidebarDetection) -> Void] = []
    @ObservationIgnored var cloudLooksStarted = 0
    @ObservationIgnored var cloudLooksRunning = 0
    @ObservationIgnored var newestCloudLookFinished = 0
    /// Switching sync on found a sidebar in iCloud: the sheet asking what to do with it.
    var syncCloudChoice: CloudSidebarFound?
    /// Why the switch stayed off, or an iCloud action failed.
    var syncCloudMessage: String?
    /// Settings › Account's "Save a Copy of What's in iCloud": how the last one went.
    var cloudCopy: CloudCopyState = .idle
    /// Counts each copy saved or deleted: the list of copies is read from their folder.
    var cloudCopiesRevision = 0
    /// Settings › Profiles: deleting one profile from iCloud.
    let cloudProfileDeletes = CloudProfileDeletes()
    @ObservationIgnored var syncActivationObserver: NSObjectProtocol?
    private let nowPlaying: MediaKeyRouting
    private var mediaSubscriptions: [Tab.ID: AnyCancellable] = [:]
    private var captureSubscriptions: [Tab.ID: AnyCancellable] = [:]
    /// Camera and microphone use per tab, for the call card (engines with `media_capture`).
    var captureStateByTab: [Tab.ID: MediaCaptureState] = [:]
    /// What tabs' pages share now (a tab, a window, the screen), for the
    /// sharing card and the bar over a shared tab (engines with `display_capture`).
    var screenShares = ScreenShareLedger<Tab.ID>() {
        didSet { if screenShares != oldValue { refreshScreenShareMarks() } }
    }
    /// The site each sharing tab's shares go to.
    var screenShareSites: [Tab.ID: String] = [:]
    /// Tabs whose page currently says "… is sharing this tab".
    @ObservationIgnored var screenShareMarkedTabs: Set<Tab.ID> = []

    var mediaStateByTab: [Tab.ID: WebMediaState] = [:] {
        didSet {
            followMediaControls()
            notePlaybackChanges(from: oldValue)
            reconcileLivePlacements()
        }
    }
    /// Arc's sidebar media strips (wave 32), following `mediaStateByTab` (`followMediaControls`).
    var mediaControls = MediaControlsModel()
    /// The next look at the strips that only the clock brings: sound with no media session.
    @ObservationIgnored var mediaControlsRecheck: DispatchWorkItem?
    /// The floating PiP panel for a live video (Arc mode, or popped out).
    @ObservationIgnored lazy var livePanel = MainActor.assumeIsolated { LiveVideoPanelController(model: self) }
    /// Where each tab's live video shows (Chromium `pip_embedded`).
    var livePlacements: [Tab.ID: LiveVideoPlacement] = [:]
    /// The tab whose video the floating panel shows on a screen now.
    var livePanelTabID: Tab.ID?
    /// Live videos whose view showed no picture while playing (`LiveVideoDrawing`):
    /// their strip stays and the player shows a still of the tab instead of black.
    var blankLiveVideos: Set<Tab.ID> = []
    /// The still each blank live video shows (the tab's snapshot), when one was taken.
    var liveVideoStills: [Tab.ID: NSImage] = [:]
    /// The row the sidebar list scrolls to (the media strip's go to tab).
    var sidebarRowReveal: SidebarReveal?
    /// Live videos taken away from their player (the page went to another site): no
    /// placement until the engine reports the session over (`endVideoOutsidePage`).
    @ObservationIgnored var revokedLiveVideos: Set<Tab.ID> = []
    /// The origin each tab's page had when its video left it (Picture in Picture began),
    /// private tabs included, by the tab's id. A commit on another origin ends the video.
    @ObservationIgnored var videoOrigins: [UUID: String] = [:]
    /// Where each tab's next PiP session was asked to show (the strip's Pop
    /// Out and Show in Sidebar, the panel for a covered window).
    @ObservationIgnored var livePlacementRequests: [Tab.ID: LiveVideoPlacement] = [:]
    /// Settings › Advanced › When you leave a playing video: Picture in
    /// Picture, the sidebar or the controls alone (`VideoLeaveMode`). It
    /// decides only what leaving a tab does; a video already showing stays
    /// where it is. It replaced Automatic Picture in Picture and Video in
    /// Sidebar (`migrateVideoLeaveMode`).
    var videoLeaveMode = VideoLeaveMode.load(from: .standard) {
        didSet { if videoLeaveMode != oldValue { videoLeaveMode.save(to: externalLinkDefaults) } }
    }
    var tabMuteModel = TabMediaMuteModel()
    private(set) var windowOcclusionState: WindowOcclusionState = .visible
    private var autoPiPTriggeredThisOcclusion: Set<Tab.ID> = []
    /// Tabs ReArc put in PiP on a tab switch; showing one again brings its video back.
    @ObservationIgnored var autoPiPEnteredTabIDs: Set<Tab.ID> = []
    /// Tabs whose playback (or call) began after the person acted on that page, or
    /// from Darni's own play button: only their video may leave the page by itself
    /// (`AutoPiPPolicy.refusal`). Asked of the engine at each start (`PageActivationReporting`).
    @ObservationIgnored var videosStartedByPerson: Set<Tab.ID> = []
    /// Tabs the self-test (or a test) vouches for: its fixture video is silent and starts by
    /// itself, so by the rule it never leaves its page, and the steps about what leaving then
    /// does stand in for the sound and the person's start. Nothing in the app adds to it
    /// (`VideoLeaveSourceRulesTests`).
    @ObservationIgnored var vouchedVideos: Set<Tab.ID> = []
    /// Tabs whose engine has been asked and has not answered yet: one question at a time per tab,
    /// however fast a page starts and stops its media.
    @ObservationIgnored var activationQuestionsPending: Set<Tab.ID> = []
    /// Tabs the person just pressed play for in Darni's own controls: the playback that follows is theirs.
    @ObservationIgnored var personPlayRequests: [Tab.ID: Date] = [:]
    /// The person's last key, button or swipe in a Darni window: what "left the tab by
    /// their own act" is measured from (`AutoPiPPolicy.personActWindow`).
    @ObservationIgnored var lastPersonAct: Date?
    /// Above 0 while a page, an extension or another app is changing what is on screen
    /// (`asProgram`): a tab that leaves the screen then was not left by the person.
    @ObservationIgnored var programActDepth = 0
    /// The app's own startup migrates settings once the engine is known (`migrateVideoLeaveMode`).
    /// A model a test or the self-test builds does not: it has no say over the person's settings.
    @ObservationIgnored var migratesSettingsOnStartup = false
    /// The tabs on screen at the last selection change (what "switched away" compares with).
    @ObservationIgnored var pipVisibleTabIDs: Set<Tab.ID> = []

    // MARK: Settings window (wave 35)

    /// Settings › Shortcuts: the user's changes to Arc's bindings. The menu
    /// bar's key equivalents and `shortcutRouter` read them.
    var shortcutOverrides: ShortcutOverrides = .load(from: .standard) {
        didSet {
            guard shortcutOverrides != oldValue else { return }
            shortcutOverrides.save(to: externalLinkDefaults)
            onShortcutOverridesChanged?()
        }
    }
    /// The Chromium shell re-applies its menu key equivalents.
    @ObservationIgnored var onShortcutOverridesChanged: (() -> Void)?
    /// Text for Settings › Shortcuts' search the next time the pane shows
    /// (a command row's Set Shortcut…); the pane takes it and clears it.
    var shortcutsPaneQuery: String?
    /// Settings › Links: Shift-click on a link opens it in Peek (Arc's default).
    var peekOnShiftClick = UserDefaults.standard.object(forKey: BrowserViewModel.peekOnShiftClickKey) as? Bool ?? true {
        didSet {
            externalLinkDefaults.set(peekOnShiftClick, forKey: Self.peekOnShiftClickKey)
            reconfigureLinkPeek()
        }
    }
    /// Settings › Links: ⌥⌘-click on a link opens it in Little Arc (Arc's default).
    var littleArcOnModifiedClick = UserDefaults.standard.object(forKey: BrowserViewModel.littleArcOnModifiedClickKey) as? Bool ?? true {
        didSet {
            externalLinkDefaults.set(littleArcOnModifiedClick, forKey: Self.littleArcOnModifiedClickKey)
            reconfigureLinkPeek()
        }
    }
    /// Settings › Links › Archive Little Arcs after; checked with the tab auto-archive.
    var littleArcArchiveAfter: AutoArchiveThreshold = LittleArcArchivePreference.load(from: .standard) {
        didSet { LittleArcArchivePreference.save(littleArcArchiveAfter, to: externalLinkDefaults) }
    }
    /// Settings › General › New spaces: shared profile or a fresh container.
    var newSpaceContainerPolicy = NewSpaceContainerPolicy.load(from: .standard) {
        didSet { newSpaceContainerPolicy.save(to: externalLinkDefaults) }
    }
    var spaceIconStyle = SpaceIconStyle.load(from: .standard) {
        didSet { spaceIconStyle.save(to: externalLinkDefaults) }
    }

    /// Settings › General › Dark mode for websites (`BrowserViewModel+WebsiteDarkMode`).
    var websiteDarkModeSetting = WebsiteDarkModeSetting.load(from: .standard) {
        didSet {
            guard websiteDarkModeSetting != oldValue else { return }
            websiteDarkModeSetting.save(to: externalLinkDefaults)
            websiteDarkModeStateChanged()
        }
    }

    var warnBeforeQuitting = QuitWarning.isEnabled(in: .standard) {
        didSet { externalLinkDefaults.set(warnBeforeQuitting, forKey: QuitWarning.defaultsKey) }
    }
    /// Settings › General › Tab groups: off, nothing offers to make a group
    /// and the command bar lists none (`BrowserViewModel+TabGroups`).
    var tabGroupsEnabled = TabGroupsPreference.isEnabled(in: .standard) {
        didSet { TabGroupsPreference.setEnabled(tabGroupsEnabled, in: externalLinkDefaults) }
    }
    /// Delete Group asks first, and so does closing or moving out a group's
    /// last tab; the question's "Don't ask again" turns this off for both.
    var asksBeforeDeletingTabGroup = TabGroupDeleteConfirmation.asks(in: .standard) {
        didSet { TabGroupDeleteConfirmation.setAsks(asksBeforeDeletingTabGroup, in: externalLinkDefaults) }
    }
    /// Settings › General › New tabs open: where a new tab's row goes. The store places it
    /// (`SidebarStore.addNewTab`); a private window's list asks `privateTabIndex`.
    var newTabPosition = NewTabPosition.load(from: .standard) {
        didSet {
            store.newTabPosition = newTabPosition
            if newTabPosition != oldValue { newTabPosition.save(to: externalLinkDefaults) }
        }
    }
    /// The tab group whose name and colour editor is open.
    var tabGroupEditor: TabGroupEditorRequest?
    /// The sidebar lists on screen, each asked to hold the keyboard on one of its rows
    /// (`holdKeyboard(onSidebarRow:)`); a list that is gone answers no and is dropped.
    @ObservationIgnored var sidebarRowKeyboardHolders: [(UUID, NSWindow?) -> SidebarRowKeyboard] = []
    /// The row the keyboard is on in each window's sidebar (a private window's under its
    /// `sidebarID`); a window is in here only while its sidebar has the keyboard
    /// (`sidebarKeyboardRow(in:)`). The row draws the ring.
    var sidebarKeyboardRows: [SidebarWindowID?: UUID] = [:]
    /// Where the stops that are no row of a list's table are on screen: a favourite's tile,
    /// a private window's tab row (`SidebarRowFrameAnchor`, `sidebarRowScreenFrame`).
    @ObservationIgnored var sidebarRowAnchors: [SidebarRowAnchorKey: Weak<SidebarRowAnchorView>] = [:]
    /// Counts, for each window, the times its shown page was asked to take a keyboard nobody
    /// has: only the latest ask of a window still hands it over (`shownPageTakesKeyboardNobodyHas`).
    @ObservationIgnored var pageKeyboardAsks: [SidebarWindowID?: Int] = [:]
    /// The same count for each Little Darni window (`littleDarniPageTakesKeyboardNobodyHas`); a
    /// window is in here from its first ask until it closes.
    @ObservationIgnored var littleDarniKeyboardAsks: [LittleArcWindow.ID: Int] = [:]
    /// The Little Darni windows a link from another app opened, until the keyboard in each is
    /// settled: its page waits for quiet input before it takes the keyboard (`LittleDarniLinkArrival`).
    @ObservationIgnored var littleDarniLinkArrivals: [LittleArcWindow.ID: LittleDarniLinkArrival] = [:]
    /// The page's claim on the keyboard after Return in a private window's address field, by
    /// the window's id, for as long as it stands (`pageKeepsKeyboardAfterSubmit`).
    @ObservationIgnored var submittedPageKeyboards: [UUID: SubmittedPageKeyboard] = [:]
    /// What each browser window showed when its page was last asked (`shownPageFollowsSelection`);
    /// nil inside for a window that showed nothing.
    @ObservationIgnored var keyboardShownItems: [SidebarWindowID?: UUID?] = [:]
    /// New Tab in Group: the group ⌘T's new tab joins.
    var commandBarNewTabGroupID: TabGroup.ID?
    /// The ⌘T bar's chip the keyboard is on, after Tab moved into the Tab
    /// Groups chips (`BrowserViewModel+CommandBarKeys`). The field keeps the
    /// keyboard meanwhile.
    var commandBarTabGroupHighlight: TabGroup.ID?
    /// The bar's width on screen: where its Tab Groups chips wrap.
    var commandBarWidth = CommandBarOverlay.arcWidth
    /// Answers "Delete tab group?" and "Close tab and delete group?" in the
    /// question's place, at once (tests).
    @ObservationIgnored var answerTabGroupDeletion: ((TabGroupDeletionQuestion) -> TabGroupDeletionAnswer)?
    /// The "Delete tab group?" question that is up in the key window, and what
    /// follows its answer (`askTabGroupDeletion`, `TabGroupDeletionPrompt`). Setting it
    /// asks: the question is the key browser window's from then, and is withdrawn as Cancel
    /// when that window closes (`BrowserViewModel+QuestionWindow`).
    var pendingTabGroupDeletion: PendingTabGroupDeletion? {
        didSet { if pendingTabGroupDeletion == nil { questionGone(.tabGroupDeletion) } else { questionAsked(.tabGroupDeletion) } }
    }
    /// Settings › Advanced: reopen every window of the last session at launch.
    var restoresWindows = WindowRestorePreference.isEnabled(in: .standard) {
        didSet { externalLinkDefaults.set(restoresWindows, forKey: WindowRestorePreference.defaultsKey) }
    }
    /// Settings › Advanced: copied links lose their trackers (`BrowserViewModel+CleanLinks`).
    var copiesCleanLinks = CleanLinksPreference.isEnabled(in: .standard) {
        didSet { externalLinkDefaults.set(copiesCleanLinks, forKey: CleanLinksPreference.defaultsKey) }
    }
    /// Settings › Max: which rule-based helpers are on (MaxFeatures.swift).
    var maxPreferences: MaxPreferences = .load(from: .standard) {
        didSet { if maxPreferences != oldValue { maxPreferences.save(to: externalLinkDefaults) } }
    }
    /// Bumped when an assistant is switched, added or removed: the registry
    /// keeps them in defaults (`CommandBarAssistants`), so views re-read it.
    var assistantsRevision = 0
    /// The toast's Undo (Tidy Tabs, Tidy Downloads), for that toast only.
    @ObservationIgnored var toastUndo: (toastID: UUID, run: () -> Void)?
    /// Pinned tabs and favorites waiting for a page title to tidy.
    @ObservationIgnored var pendingTitleTidies: Set<Tab.ID> = []
    /// The Settings window's pane; it opens on the one shown last.
    var settingsPane: SettingsPane = .load(from: .standard) {
        didSet { settingsPane.save(to: externalLinkDefaults) }
    }
    /// Settings › Icon.
    var appIcon: AppIconChoice = .load(from: .standard) {
        didSet {
            appIcon.save(to: externalLinkDefaults)
            appIcon.apply()
        }
    }
    /// Opens the Settings window (the Chromium shell's; the WebKit app opens its scene).
    @ObservationIgnored var presentSettings: ((SettingsPane?) -> Void)?
    /// Settings › Profiles › Search engine, once the engine can read and set it.
    @ObservationIgnored var searchEngineSettings: (any SearchEngineSettings)?

    /// Each window's sidebar, shown or hidden (⌘S), its slide and its
    /// floating state (`BrowserViewModel+SidebarVisibility`). One value for
    /// every window made ⌘S in one window hide the sidebar in all of them.
    var sidebarVisibility = SidebarVisibility()
    /// Points; dragged from the sidebar's trailing edge, saved when the drag ends.
    var sidebarWidth: CGFloat = SidebarWidth.load()
    /// Each window's sidebar, full or the mini column (⇧⌘S).
    var sidebarModes = SidebarModes()
    /// Windows whose sidebar is moving between full and mini width (animated).
    var sidebarMorphs: [SidebarWindowID?: SidebarWidthMorph] = [:]
    /// Saves the window session after ⇧⌘S (the Chromium shell's recorder).
    @ObservationIgnored var onSidebarModeChange: (() -> Void)?
    /// Settings › General › Sidebar position, as laid out now. `setSidebarSide`
    /// changes it behind `sidebarFlipOpacity`.
    var sidebarSide: SidebarSide = .load(from: .standard)
    /// The sidebar and page fade out and back in around a side change.
    var sidebarFlipOpacity: Double = 1
    /// The side asked for last, while a flip's fade-out runs (Settings shows it at once).
    var pendingSidebarSide: SidebarSide?
    /// Settings › General › Side panel position, as laid out now. `setSidePanelPosition`
    /// changes it behind the same fade as the sidebar's side.
    var sidePanelPosition: SidePanelPosition = .load(from: .standard)
    /// The position asked for last, while the fade-out runs.
    var pendingSidePanelPosition: SidePanelPosition?
    /// The Library per window (Home button, View Library).
    var library = LibraryPresentation()
    /// Windows whose sidebar the Library is widening (animated).
    var libraryGrowth: [SidebarWindowID?: LibrarySidebarGrowth] = [:]
    /// Shown in the bottom bar's update slot: the update the sidebars'
    /// notice shows (`UpdateNoticeCenter`), shared by every browser window.
    @MainActor var availableUpdate: AvailableUpdate? { UpdateNoticeCenter.shared.sidebarUpdate }
    /// Restart and Update for `availableUpdate`.
    @MainActor var installUpdate: (() -> Void)? {
        availableUpdate == nil ? nil : { UpdateNoticeCenter.shared.install() }
    }
    /// Where links from other apps open; remembered across launches.
    var externalLinkDestination: ExternalLinkDestination = .load(from: .standard) {
        didSet { externalLinkDestination.save(to: externalLinkDefaults) }
    }
    @ObservationIgnored var externalLinkDefaults: UserDefaults = .standard
    /// "Search suggestions", per profile (Settings › Profiles): on until the person turns it
    /// off (`SearchSuggestionsPreference.defaultIsOn`). Only the choices people made are kept.
    var searchSuggestionsPreference: SearchSuggestionsPreference = .load(from: .standard) {
        didSet { if searchSuggestionsPreference != oldValue { searchSuggestionsPreference.save(to: externalLinkDefaults) } }
    }
    /// True in the Chromium shell from the moment it takes the model until its own command-bar
    /// services are in place (at ready). Before that the model still has the WebKit services,
    /// whose search engine is not the profile's: nobody is asked for suggestions meanwhile.
    @ObservationIgnored var searchSuggestionsHeld = false
    /// Air Traffic Control: rules that send links from other apps to a space
    /// or a Little Arc profile; saved with the external-link choice.
    var linkRouting: LinkRoutingState = .load(from: .standard) {
        didSet { linkRouting.save(to: externalLinkDefaults) }
    }
    /// The Air Traffic Control settings window (both paths).
    var isAirTrafficControlPresented = false
    /// Set by the Chromium shell, which owns its windows.
    @ObservationIgnored var presentAirTrafficControl: (() -> Void)?
    /// File › Import from Arc, Chrome or Brave… (both engines).
    @ObservationIgnored var browserImportWindow: BrowserImportWindowController?
    /// Extensions the onboarding queued to reinstall (PendingExtensionReinstall).
    var isReconcilingExtensionInventory = false
    var isExtensionReinstallPresented = false
    var extensionReinstallSession: ExtensionReinstallSession?
    var pendingExtensionReinstall: PendingExtensionReinstall?
    /// Under the sunrise nothing installs, and install progress and its
    /// result wait (`holdExtensionFeedback`): a toast under the takeover is
    /// never seen.
    @ObservationIgnored var extensionFeedbackHeld = false
    @ObservationIgnored var heldExtensionToast: HeldExtensionToast?
    /// An import's extensions, whose own tabs open in the background.
    @ObservationIgnored var quietExtensionInstalls = QuietExtensionInstalls()
    /// Other apps' AppleScript commands (Chromium only: Darni.sdef ships in that bundle).
    @ObservationIgnored var scripting: ScriptingController?
    /// The person's last key or button press in a Darni window (`noteUserInput`).
    @ObservationIgnored var lastPersonInput: Date?
    /// Windows extensions made as tabs of a space (Open New Windows as Tabs).
    /// Observed: the extension host reports windows again when one changes.
    var extensionSpaceWindows = ExtensionSpaceWindows()
    /// Whether an extension or a page may change the space on screen, and the
    /// loop breaker behind it (`BrowserViewModel+ExtensionFocus`).
    @ObservationIgnored var extensionFocusGate = ExtensionFocusGate()
    /// The blank tabs each extension opened and never used.
    @ObservationIgnored var extensionBlankTabs = ExtensionBlankTabs()
    /// How often each extension asked for a new tab or window lately.
    @ObservationIgnored var extensionTabRate = ExtensionTabRate()
    /// Links from other apps lately, and those held behind "Open N more links?"
    /// (`BrowserViewModel+IncomingLinks`). Observed: the card shows while links are held.
    /// Holding links asks the question of the key browser window, and shows it in the window
    /// in front (`heldLinksAsked`); the answer ends it.
    var externalLinkFlood = ExternalLinkFlood() {
        didSet {
            guard (oldValue.held == nil) != (externalLinkFlood.held == nil) else { return }
            if externalLinkFlood.held == nil { questionGone(.heldLinks) } else { questionAsked(.heldLinks) }
        }
    }
    /// The address each tab or Little Darni window made for a link from another app waits
    /// for, by its id, until the link's page commits (`IncomingLinkCommit`).
    @ObservationIgnored var incomingLinkAddresses: [UUID: URL] = [:]
    /// The Little Darni windows extensions opened behind the window in front
    /// that the user has not brought forward yet, oldest first
    /// (`extensionWindowNotice`).
    var extensionWindowsBehind: [ExtensionWindowBehind] = []
    /// Extensions' chrome.debugger sessions (DB-01): the page strip, the row and space marks.
    var debuggerSessions = DebuggerSessions()
    /// tabs.move budget per extension (tab/114): 30 in 10 s, one toast per burst.
    @ObservationIgnored var extensionMoveRate = ExtensionEventRate()
    /// Ends one session through the engine (Chrome's Cancel); the detach event then removes it.
    @ObservationIgnored var stopDebuggerSession: (UInt64) -> Void = { _ in }
    /// Turn Off <Extension> after a Stop (tab/115): the engine's disable, in the session's profile.
    /// nil (an engine without it): the extension's own page instead.
    @ObservationIgnored var turnOffExtension: ((_ extensionID: String, _ engineProfileID: UInt64) -> ExtensionTurnOffResult)?
    /// DB-01's local log (`RotatingLog.debuggerURL`); nil writes nothing (tests).
    @ObservationIgnored var debuggerLog: ((String) -> Void)? = nil
    /// Settings › Advanced: one switch per pinned native host (OpenAI's); empty when this run has none.
    @ObservationIgnored var pinnedNativeHosts: [PinnedNativeHostController] = []
    /// The Dock icon has bounced for them since the user was last at Darni.
    @ObservationIgnored var extensionWindowAttentionRequested = false
    /// Whether Darni is the active app, and the Dock icon's single bounce
    /// (`noteExtensionWindowBehind`). Tests put their own here.
    @ObservationIgnored var appIsActive: () -> Bool = { NSApp?.isActive ?? true }
    @ObservationIgnored var requestDockAttention: () -> Void = { _ = NSApp?.requestUserAttention(.informationalRequest) }
    /// How the site controls' Show Certificate… shows a chain (macOS's viewer). Per model, so a
    /// test's stand-in never reaches another test. Tests put their own here.
    @ObservationIgnored var presentCertificate: @MainActor (SecTrust, NSWindow?) -> Void = { SiteCertificate.present($0, in: $1) }
    /// Each loop breaker trip, for the log and the self-test.
    @ObservationIgnored var extensionFocusLog: [String] = []
    /// Each burst the rate cap stopped, for the log and the self-test.
    @ObservationIgnored var extensionTabRateLog: [String] = []
    @ObservationIgnored let pendingExtensionReinstallURL: URL
    /// Bumped by the Site Controls command; the key window's URL field opens its panel.
    var siteControlCenterRequest = 0
    /// The zoom just asked of a page (⌘+ ⌘- ⌘0, the View menu, the zoom popover):
    /// that page's zoom button shows its percent until this clears, after
    /// `PageZoomIndicator.flashDuration` (`PageZoomAddressButton`).
    var pageZoomChange: PageZoomChange?
    @ObservationIgnored var pageZoomSerial = 0
    @ObservationIgnored var defaultBrowser: any DefaultBrowserSetting = SystemDefaultBrowser()
    /// Bumped when the default-browser state may have changed (menus re-read it).
    var defaultBrowserRevision = 0
    var defaultBrowserMessage: String?
    /// "Connect 1Password to ReArc" (BrowserViewModel+OnePassword.swift).
    @ObservationIgnored var onePasswordApp: any OnePasswordAppLocating = SystemOnePasswordApp()
    /// The 1Password app, once a look has found it.
    var onePasswordAppURL: URL?
    @ObservationIgnored var isLocatingOnePasswordApp = false
    var onePasswordPreference: OnePasswordConnectPreference = .load(from: .standard) {
        didSet { if onePasswordPreference != oldValue { onePasswordPreference.save(to: externalLinkDefaults) } }
    }
    /// The card's close button was pressed in this launch.
    var onePasswordDismissedThisLaunch = false
    /// Whether 1Password's helper is seen attached (`OnePasswordConnection`).
    /// Only `stored` outlives the launch.
    var onePasswordConnection: OnePasswordConnectionState = .load(from: .standard) {
        didSet { if onePasswordConnection.stored != oldValue.stored { onePasswordConnection.save(to: externalLinkDefaults) } }
    }
    @ObservationIgnored var onePasswordProcesses: any ChildProcessListing = SystemChildProcesses()
    /// The `path` of the 1Password host manifest ReArc copied at this launch
    /// (`ChromiumNativeMessagingHosts.copiedHostPath`); nil when it copied none.
    @ObservationIgnored var onePasswordHelperPath: String?
    /// Time awake since boot, for the readings.
    @ObservationIgnored var onePasswordUptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored var onePasswordConnectionTimer: Timer?
    @ObservationIgnored var isOnePasswordSettingsRowShown = false
    /// Space being edited in the Edit Space sheet (name, theme, icon).
    var spaceEditorID: Space.ID?
    /// Edit Theme Color: the space whose header shows the theme editor popover.
    var themePopoverSpaceID: Space.ID?
    /// Create a Space while it is open, as a page of one window's sidebar.
    /// The window reads its theme and where it shows (`creationShell`); the
    /// name and icon are observed apart, so typing redraws the page alone.
    var spaceCreation: SpaceCreationSession? {
        get {
            guard var session = creationShell else { return nil }
            session.draft.name = creationName
            session.draft.iconName = creationIcon
            return session
        }
        set {
            let shell = newValue.map { session -> SpaceCreationSession in
                var session = session
                session.draft.name = ""
                session.draft.iconName = ""
                return session
            }
            if shell != creationShell { creationShell = shell }
            if newValue?.draft.name ?? "" != creationName { creationName = newValue?.draft.name ?? "" }
            if newValue?.draft.iconName ?? "" != creationIcon { creationIcon = newValue?.draft.iconName ?? "" }
        }
    }
    private var creationShell: SpaceCreationSession?
    private var creationName = ""
    private var creationIcon = ""
    /// Create a Space's fields; setting a draft opens the page in the key window.
    var spaceCreationDraft: SpaceDraft? {
        get { spaceCreation?.draft }
        set {
            if let newValue {
                if spaceCreation == nil {
                    spaceCreation = SpaceCreationSession(draft: newValue, window: store.keyWindowID, origin: .command)
                } else {
                    spaceCreation?.draft = newValue
                }
            } else {
                spaceCreation = nil
            }
        }
    }
    var profileEditorRequest: ProfileEditorRequest?
    var itemIconEditorID: UUID?
    /// The split row whose name is being edited in place.
    var renamingSplitID: SplitViewItem.ID?
    /// A pane chip being dragged along its split's sidebar row, and where it would land.
    var splitPaneChipDrag: SplitPaneChipDrag?
    /// The pane chip under the pointer: a drag that begins there may reorder the panes.
    @ObservationIgnored var hoveredSplitPaneChip: (splitID: SplitViewItem.ID, tabID: Tab.ID)?
    /// The sidebar drag under way, for every window (`BrowserViewModel+SidebarDrag`).
    var sidebarDrag: SidebarDragSession?
    /// Watches which window the pointer is over while a sidebar drag is under way.
    @ObservationIgnored var sidebarDragPointerWatch: Timer?
    /// Today tabs archived by the last Clear, for Undo.
    var lastClearedTabIDs: [Tab.ID] = []
    var archiveFilter = LibraryArchiveFilter()
    var pendingRename: SidebarRenameRequest?
    var pendingRenameText = ""
    /// A tab or folder being renamed in its own row.
    var inlineRename: SidebarInlineRename?
    /// The just-pinned row showing "Double-click to rename", and since when.
    var renameHint: (tabID: Tab.ID, shownAt: Date)?
    var pendingDeletion: SidebarDeletionRequest?
    /// A space waiting for confirmation to move to another profile.
    var pendingSpaceProfileChange: SpaceProfileChange? {
        didSet { spaceProfileChangeAsked(was: oldValue) }
    }
    /// Rows moving to a space of another profile, as the question about them was last
    /// stored. Read and write `pendingProfileMove`, which leaves out rows that have gone.
    var askedProfileMove: SidebarProfileMove?
    /// The browser window each question that waits was asked in: it goes when that window
    /// closes (`BrowserViewModel+QuestionWindow`). None for a question not asked, and for
    /// one asked while no browser window was on record as the key one.
    @ObservationIgnored var questionWindows: [BrowserQuestion: SidebarWindowID] = [:]
    /// The Little Darni window that shows "Open N more links?": the one in front when it was
    /// asked, or one that took the keyboard since. Nil: a browser window shows it
    /// (`BrowserViewModel+QuestionWindow`, "A question another app asked"). Observed: the
    /// card is drawn by what it says.
    var heldLinksLittleArcID: LittleArcWindow.ID?
    /// The latest watch on those rows (`watchProfileMoveRows`); an older one does nothing.
    @ObservationIgnored var profileMoveWatch = 0
    @ObservationIgnored var autoArchiveTimer: Timer?
    /// Engine whose favicon is being tracked, per tab.
    @ObservationIgnored var faviconObservedEngines: [Tab.ID: ObjectIdentifier] = [:]
    /// Engine whose page title is tracked for unread activity, per tab.
    @ObservationIgnored var titleObservedEngines: [Tab.ID: ObjectIdentifier] = [:]
    @ObservationIgnored var observedPageTitles: [Tab.ID: String] = [:]
    /// Last navigation commit or load finish per tab (titles settle after it).
    @ObservationIgnored var lastNavigationAt: [Tab.ID: Date] = [:]
    /// Collapsed Pinned sections, per window and space.
    var pinnedSectionCollapse = PinnedSectionCollapseState()
    /// Expand Current Split: the pane a window shows alone, per split.
    var splitMaximize = SplitPaneMaximizeState()
    /// The open Ctrl+Tab switcher.
    var tabSwitcher: TabSwitcherSession?
    @ObservationIgnored var tabSwitcherMonitor: ShellKeyMonitor?
    /// Arc's shortcut priorities while a page has focus (wave 30).
    @ObservationIgnored let shortcutRouter = ShortcutRouter()
    /// Cycle Tab Backward/Forward's visit order (⌃⌘← / ⌃⌘→).
    @ObservationIgnored var tabVisitCycle: TabVisitCycle?
    /// ⌘T opens only the field. Its Today tab is created when a page is chosen.
    var commandBarCreatesNewTab = false
    /// The Little Arc whose window is key (nil when a browser window is).
    var keyLittleArcID: LittleArcWindow.ID? {
        didSet {
            // Focus in and out counts as use, so a window in use never looks idle to the auto-archive.
            guard keyLittleArcID != oldValue else { return }
            for id in [oldValue, keyLittleArcID].compactMap({ $0 }) { store.touchLittleArcWindow(id: id) }
            // A window an extension opened behind is no longer behind (`extensionWindowNotice`).
            if let keyLittleArcID { extensionWindowCameForward(keyLittleArcID) }
            // The keyboard left the private window that had it.
            if keyLittleArcID != nil, keyPrivateWindowID != nil { keyPrivateWindowID = nil }
            // "Open N more links?" shows where the keyboard is.
            if let keyLittleArcID { heldLinksFollow(littleArc: keyLittleArcID) }
        }
    }
    /// The private window that last took the keyboard, until a browser window
    /// or a Little Darni takes it or the private window closes. Extensions
    /// see it as the focused window (`extensionWindowFocus`). It stays while
    /// an extension's popup, a panel of this window, has the keyboard: the
    /// popup's "current tab" is this window's.
    var keyPrivateWindowID: UUID?
    /// A Little Arc whose address field should start editing (⌘L, New Little Arc Window).
    var littleArcFocusRequest: LittleArcWindow.ID?
    /// Open in ▸ a space of another session, waiting for its answer on that
    /// Little Darni window (`openLittleArcWindow(_:in:)`).
    var pendingLittleArcOpenIn: LittleArcOpenInMenu.Question?
    /// A toast on one Little Darni window.
    var littleArcToast: LittleArcToast?
    var littleArcHotkeyPreference = LittleArcHotkeyPreference()
    @ObservationIgnored var littleArcHotkeyDefaults: UserDefaults = .standard
    @ObservationIgnored var littleArcHotkey: GlobalHotkey?
    @ObservationIgnored var littleArcHotkeyStarted = false
    /// ⌥⌘-click contents the Chromium shell adopted as Little Arcs (self-test).
    @ObservationIgnored var littleArcAdoptions = 0
    @ObservationIgnored var lastMouseDown: (modifiers: NSEvent.ModifierFlags, at: Date)?
    /// The confirmation toast over the page ("Copied Current URL"), cleared after a moment.
    var toast: ShellToast?
    var fullscreenEscapes: [Int: FullscreenEscape] = [:]
    var fullscreenHintID: UUID?
    @ObservationIgnored var lastCopiedLinkText: String?
    /// Copy URL's pasteboard: the person's clipboard, private in tests and the self-test (`AppPasteboard`).
    @ObservationIgnored var linkPasteboard: NSPasteboard = AppPasteboard.general
    var isCommandBarPresented = false {
        didSet {
            if isCommandBarPresented { cancelTabSwitcher() }
        }
    }
    /// The browser window the command bar opened in. Every browser window
    /// shares this model, so without it each window showing the space drew
    /// the bar and mirrored its typing (owner's recording, 2026-11-19).
    /// nil when no browser window was key: the key one shows it then.
    var commandBarWindowID: SidebarWindowID?
    /// Each browser window's NSWindow, as its `BrowserView` reports it, so a
    /// click's window can be read as a sidebar window (`handleCommandBarMouseDown`).
    @ObservationIgnored var browserWindowRefs: [BrowserWindowRef] = []

    /// Whether `window` draws the command bar: only the window it opened in.
    func showsCommandBar(in window: SidebarWindowID?) -> Bool {
        guard isCommandBarPresented else { return false }
        guard let opened = commandBarWindowID else { return isKeyBrowserWindow(window) }
        return opened == window
    }
    var commandBarText = "" {
        didSet {
            // Only an edit moves the highlight back to the top. The field
            // writes its unchanged text back on Return, just before submit,
            // so ↓ then Return ran the first row (Break check 2026-11-08).
            if commandBarText != oldValue {
                commandBarHighlightedIndex = 0
                // Typing folds the Tab Groups chips away.
                if !commandBarText.isEmpty { commandBarTabGroupHighlight = nil }
                // Typing into a fresh chip ends the beat its old rows had.
                if !commandBarText.isEmpty, commandBarSiteSearchHeldRows != nil { collapseCommandBarSiteSearchRows() }
                PerfSignposts.interaction(.commandBarKey, "\(commandBarText.count) chars")
                refreshCommandBarLive()
            }
        }
    }
    var commandBarHighlightedIndex = 0
    /// The text ⌘L filled in (the tab's address). While the field still holds
    /// exactly that, the tab on screen is the first row: Return on an
    /// untouched address reloads nothing. Anything typed is the first row
    /// itself (`CommandBarSearch.results`).
    var commandBarPrefill: String?
    /// The tab the command bar will navigate on submit.
    var commandBarTargetID: Tab.ID?
    /// The tab shown before ⌘T: a ⌥↩ split pairs with it.
    var commandBarSplitAnchorID: Tab.ID?
    /// Bumped to give the command bar's field focus again (`CommandBarOverlay.focusRequest`).
    var commandBarFocusRequest = 0

    /// The site a Tab-triggered scoped search is aimed at (Arc site search pill).
    var commandBarSiteSearch: SiteSearchEngine?
    /// What was typed before Tab, restored when the pill is removed
    /// (Arc `queryBeforeEnteringScopedSearch`).
    @ObservationIgnored var commandBarTextBeforeSiteSearch = ""
    /// The chip's earlier queries, read from history as it is entered.
    var commandBarSiteSearchQueries: [SiteSearchQuery] = []
    /// The rows from before Tab, shown recoloured for a beat before the
    /// list collapses to the field (`CommandBarOverlay.collapseHold`).
    var commandBarSiteSearchHeldRows: [CommandBarSearch.Result]?
    @ObservationIgnored var commandBarSiteSearchHold: DispatchWorkItem?
    /// Bumped as the list collapses: the card's tint and pulse play once.
    var commandBarCollapseCount = 0
    /// How long the recoloured rows stay before collapsing (0 in tests).
    @ObservationIgnored var commandBarCollapseHold: TimeInterval = CommandBarOverlay.collapseHold
    /// The last engine answer, kept while the next keystroke's is pending so
    /// rows narrow in place instead of the list emptying and refilling.
    @ObservationIgnored var commandBarLiveCarry: CommandBarLiveResults?
    /// `commandBarSiteSearchEngines`, rebuilt when a source changes, not per keystroke.
    @ObservationIgnored let commandBarSiteSearchCache = ObservedCache<[SiteSearchEngine]>()
    /// Site searches brought from other browsers (`SiteSearches.json`).
    var importedSiteSearches = ImportedSiteSearches()
    @ObservationIgnored var importedSiteSearchesURL: URL?
    /// Favicon colours by host for site-search chips (nil: monochrome icon).
    @ObservationIgnored var siteSearchFaviconColors: [String: SpaceColor?] = [:]

    @ObservationIgnored let commandBarResultCache = ObservedCache<[CommandBarSearch.Result]>()
    @ObservationIgnored let commandBarCatalogCache = ObservedCache<[AppCommand]>()
    @ObservationIgnored let commandBarDomainCache = ObservedCache<[String]>()
    /// The active container's share of `visitHistory`.
    @ObservationIgnored let commandBarHistoryCache = ObservedCache<VisitHistory>()
    @ObservationIgnored let commandBarCompletionCache = ObservedCache<String?>()
    /// Open tabs and enabled commands prepared for matching, rebuilt when the
    /// sidebar or the catalog changes rather than on every keystroke.
    @ObservationIgnored let commandBarTabIndexCache = ObservedCache<CommandBarSearch.TabIndex>()
    @ObservationIgnored let commandBarCommandIndexCache = ObservedCache<CommandBarSearch.CommandIndex>()
    /// The main menu's commands while the bar is open (`commandBarMenuCommands`).
    @ObservationIgnored var commandBarMenuSnapshot: [MenuCommand]?
    /// That snapshot prepared against the catalog (`commandBarMenuIndex`).
    @ObservationIgnored var commandBarMenuIndexMemo: MenuCommandSearch.Index?
    /// The engine's history for the current text, prepared once for all of
    /// the passes its other answers cause.
    @ObservationIgnored var commandBarLiveHistoryMemo: (records: [VisitRecord], history: VisitHistory)?

    var commandBarResults: [CommandBarSearch.Result] {
        commandBarResultCache.value {
            ModelSignposts.measure(ModelSignposts.model, "CommandBarResults", detail: "\(commandBarText.count) chars") {
                computeCommandBarResults()
            }
        }
    }

    private func computeCommandBarResults() -> [CommandBarSearch.Result] {
        if let engine = commandBarSiteSearch {
            if let held = commandBarSiteSearchHeldRows, commandBarText.isEmpty { return held }
            return CommandBarSearch.siteSearchResults(engine, query: commandBarText, queries: commandBarSiteSearchQueries,
                                                      suggestions: commandBarSiteSearchSuggestions)
        }
        let (mode, needle) = CommandBarSearch.parseMode(commandBarText)
        // Peek at URL… with nothing typed: the copied link, if any.
        if mode == .blended, needle.isEmpty, commandBarURLIntent == .peek, let offer = commandBarCopiedLink {
            return [CommandBarCopiedLink.result(offer)]
        }
        // An empty ⌘T bar lists recent tabs, as Arc's does.
        if mode == .blended && needle.isEmpty {
            return commandBarCreatesNewTab && commandBarURLIntent == nil ? CommandBarSearch.recentTabResults(in: store) : []
        }
        let commandIndex = commandBarCommandIndex
        return CommandBarSearch.results(
            for: commandBarText,
            in: store,
            isSidebarVisible: isSidebarVisible(in: store.keyWindowID),
            peekURL: peekSession?.url,
            focusedLittleArcID: focusedLittleArcID,
            mediaByTab: mediaStateByTab,
            tabMuteModel: tabMuteModel,
            navigationSchemes: engineHost.navigationSchemes,
            history: visitHistory(for: store.activeProfileID),
            liveHistory: commandBarLive == nil ? nil : commandBarLiveHistory,
            tabIndex: commandBarTabIndex,
            commandIndex: commandIndex,
            menuIndex: commandBarMenuIndex(registered: commandIndex.catalog),
            externalLinkDestination: externalLinkDestination,
            live: commandBarLive ?? commandBarCarriedLive,
            searchProvider: searchProvider,
            completion: commandBarCompletion,
            typedAddressFirst: commandBarText != commandBarPrefill,
            shortcuts: shortcutOverrides
        )
    }

    /// Every open tab, prepared; rebuilt when the sidebar changes.
    var commandBarTabIndex: CommandBarSearch.TabIndex {
        commandBarTabIndexCache.value { CommandBarSearch.TabIndex(store: store) }
    }

    /// The enabled command catalog, prepared; its enabled checks read the sidebar.
    var commandBarCommandIndex: CommandBarSearch.CommandIndex {
        commandBarCommandIndexCache.value {
            CommandBarSearch.CommandIndex(catalog: commandBarCatalogCache.value {
                AppCommandRegistry.all(in: CommandBarContext(
                    store: store, isSidebarVisible: isSidebarVisible(in: store.keyWindowID), isMiniSidebar: isMiniSidebar(in: store.keyWindowID),
                    closedTabStack: store.closedTabStack,
                    peekURL: peekSession?.url, focusedLittleArcID: focusedLittleArcID,
                    mediaByTab: mediaStateByTab, tabMuteModel: tabMuteModel,
                    navigationSchemes: engineHost.navigationSchemes, externalLinkDestination: externalLinkDestination,
                    pendingExtensionReinstall: pendingExtensionReinstall?.title, tidyTabs: isMaxFeatureOn(.tidyTabs)))
            })
        }
    }

    /// The menu snapshot prepared against `registered`, kept while neither changes.
    func commandBarMenuIndex(registered: [AppCommand]) -> MenuCommandSearch.Index {
        let menus = commandBarMenuCommands
        if let memo = commandBarMenuIndexMemo, memo.commands == menus, memo.registered == registered { return memo }
        let index = MenuCommandSearch.Index(menus, registered: registered)
        commandBarMenuIndexMemo = index
        return index
    }

    /// `commandBarLive`'s history as a prepared store, built once per answer.
    private var commandBarLiveHistory: VisitHistory? {
        guard let records = commandBarLive?.history else { return nil }
        if let memo = commandBarLiveHistoryMemo, memo.records == records { return memo.history }
        let history = VisitHistory(records: records)
        commandBarLiveHistoryMemo = (records, history)
        return history
    }

    /// Engine history, suggestions and URL-vs-search for the typed text
    /// (`CommandBarServices`); nil until a source answers.
    var commandBarLive: CommandBarLiveResults?
    @ObservationIgnored var commandBarGate = CommandBarQueryGate()
    /// Engine lookups start once the keystroke's frame has been committed.
    @ObservationIgnored let commandBarAfterCommit = AfterCommit()
    /// The newest text waiting for that, with its gate generation.
    @ObservationIgnored var pendingCommandBarQuery: (text: String, generation: UInt64)?
    /// The engine's command-bar sources; the Chromium shell installs its own.
    @ObservationIgnored var commandBarServices: CommandBarServices = WebKitCommandBarServices() {
        didSet { observeSearchProvider() }
    }
    /// Bumped when a default search changes, so rows and menus re-read it.
    var searchProviderRevision = 0

    /// The active profile's default search (Chromium's, or the WebKit preference);
    /// a container's space uses its parent's.
    var searchProvider: SearchProvider {
        _ = searchProviderRevision
        return commandBarServices.searchProvider(for: activeSearchProfileID)
    }

    var peekURL: URL? { peekSession?.url }

    var commandBarError: String?
    var commandBarURLIntent: CommandBarURLIntent?
    /// Peek at URL… with a link on the pasteboard: the bar's first row (`BrowserViewModel+PeekAtURL`).
    var commandBarCopiedLink: CommandBarCopiedLink.Offer?
    /// Whether reading `linkPasteboard` may ask the person first; tests replace it.
    @ObservationIgnored var copiedLinkReadAsks: (NSPasteboard) -> Bool = BrowserViewModel.pasteboardReadAsks
    /// Whether the pasteboard holds a link, without reading it; tests replace it.
    @ObservationIgnored var copiedLinkDetect: (NSPasteboard) async -> Bool = BrowserViewModel.pasteboardHasLink
    var pendingProfileRenameID: Profile.ID?
    var pendingProfileRenameName = ""

    var peekSession: PeekSession?
    var peekClosing: PeekClosing?
    /// The open Peek's cover over its page until the page has drawn something (`PeekPageCover`).
    @ObservationIgnored var peekCover = PeekPageCover()
    /// What the Peek's card draws over its page now (`refreshPeekCover`).
    var peekCoverPhase: PeekPageCover.Phase = .clear
    /// Wakes the cover when it next changes by time alone.
    @ObservationIgnored var peekCoverTimer: DispatchWorkItem?
    /// The cover's clock, in seconds; tests replace it.
    @ObservationIgnored var peekCoverClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The NSWindow the Peek opened in: only its keys (Esc) reach it.
    @ObservationIgnored weak var peekHostWindow: NSWindow?
    /// Tabs whose page is coming back after an unload and has drawn nothing yet: the page
    /// is not drawn until it has (`BrowserViewModel+PageReturn`).
    var pagesReturning: Set<Tab.ID> = []
    @ObservationIgnored var pageReturns: [Tab.ID: PageReturn] = [:]
    /// Why each tab's last return ended, for tests and the self-test.
    @ObservationIgnored var pageReturnLifts: [Tab.ID: PeekPageCover.Lift] = [:]
    /// The mouse-up of a click the Peek took (`handlePeekMouse`).
    @ObservationIgnored var peekSwallowsMouseUp: NSEvent.EventType?
    var focusedLittleArcID: LittleArcWindow.ID?
    var littleArcOpenRequests: [LittleArcWindow.ID] = []
    /// Opens Little Arc windows when the app has no SwiftUI scenes (Chromium path).
    @ObservationIgnored weak var windowPresenter: BrowserWindowPresenting?
    /// Runs after a shell profile is deleted, to release its engine storage; with the
    /// Little ReArc windows it had open, which the store already forgot.
    @ObservationIgnored var onProfileDeleted: ((Profile.ID, [LittleArcWindow.ID]) -> Void)?
    /// True for a container whose engine data stays when it is deleted: it took over the
    /// startup `Default` folder (RC-0.1.0-602 S-07). Set by the Chromium host.
    @ObservationIgnored var profileKeepsDataOnDelete: ((Profile.ID) -> Bool)?
    /// Open private windows; never persisted. Each tells the model when it shows another
    /// of its tabs, so that tab's page takes a keyboard nobody has.
    var privateWindows: [UUID: PrivateWindowModel] = [:] {
        didSet {
            for window in privateWindows.values where window.onShownTabChange == nil {
                window.onShownTabChange = { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.privateWindowShowsAnotherTab(window)
                }
            }
        }
    }
    var privateWindowOpenRequests: [UUID] = []
    /// Runs when the last window of a private session closes, with that window.
    @ObservationIgnored var onPrivateSessionEnded: ((PrivateWindowModel) -> Void)?
    /// The app's key window, for commands that go to a private window when
    /// one is key (`keyPrivateWindow`). A test gives its own.
    @ObservationIgnored var keyWindowProvider: () -> NSWindow? = { NSApp?.keyWindow }
    private var didRestoreLittleArcWindows = false

    var boostEditorDraftByTab: [Tab.ID: BoostEditorDraft] = [:]
    /// The legacy (CSS and JavaScript) boost open in its editor sheet.
    var legacyBoostEditorID: UUID?
    /// Which tab a page opened from a link, for Back with nothing behind it (`TabOpeners`).
    var tabOpeners = TabOpeners()
    /// Open DevTools frontends, per sidebar tab, and their engines.
    var devTools = DevToolsSessions()
    @ObservationIgnored var devToolsEngines: [Tab.ID: any WebEngine] = [:]
    /// Tabs whose frontend was asked for and has not arrived yet.
    @ObservationIgnored var devToolsPending: Set<Tab.ID> = []
    /// Set by the Chromium shell when the engine hosts DevTools (ABI 1.40).
    @ObservationIgnored weak var devToolsOpener: DevToolsOpening?
    /// Frontends dock as in Chrome and lay out the page themselves (ABI 1.54).
    @ObservationIgnored var devToolsDockable = false
    /// Undocked frontends' device-mode toolboxes, per sidebar tab. Observed:
    /// the dock event naming a toolbox can arrive before the toolbox does.
    var devToolsToolboxes: [Tab.ID: (tabID: UInt64, engine: any WebEngine)] = [:]
    var boostSessionApplyByTab: [Tab.ID: BoostSessionApplyMap] = [:]
    var lastPickedSnapshotByTab: [Tab.ID: PickedElementSnapshot] = [:]
    var boostSelectorFingerprintByTab: [Tab.ID: BoostSelectorFingerprint] = [:]
    var boostLiveDebounceWorkItem: DispatchWorkItem?

    var easelMutationRevision = 0
    var sidebarRecoveredFromCorruption = false
    var isCapturePreviewPresented = false
    var lastCapturePreview: CaptureRecord?
    /// Capture's drag-or-click overlay, while it is up.
    var pageCaptureSession: PageCaptureSession?
    /// An area or element capture on its page, with its menu beside it.
    var pageCaptureResult: PageCaptureResult?
    /// Where the capture menu's Copy writes (`AppPasteboard`: private in tests and the self-test).
    @ObservationIgnored var capturePasteboard: NSPasteboard = AppPasteboard.general
    @ObservationIgnored var captureSharing: CaptureSharing = SystemCaptureSharing()
    @ObservationIgnored var captureDestinationChooser: CaptureDestinationChoosing = SavePanelCaptureChooser()
    /// Where copies for Messages and Markup go (`CaptureShareFolders`); tests use their own.
    @ObservationIgnored var captureShareRoot = CaptureShareFolders.defaultRoot
    /// The clock the day-old copies are measured by; tests set it.
    @ObservationIgnored var captureClock: () -> Date = Date.init

    /// Cmd+F bar; targets one page at a time.
    let findBar = FindBarModel()
    /// Settings › Account's membership card, next to the sidebar file.
    let membershipCard: MembershipCardStore
    /// The sidebar's downloads tray (both engines).
    let downloads: DownloadsController
    /// Extension actions and pins (Chromium only; hidden on WebKit).
    let extensions = ExtensionsController()
    /// Window › Task Manager: the engine's processes and what they use (both
    /// engines; WebKit lists ReArc itself). Its window is made when first shown.
    let taskManager = TaskManagerController()
    /// Built-in ad and tracker blocking: the engine seam, the list bundle and
    /// the one-time offer (`BrowserViewModel+ContentBlocking.swift`). Hidden
    /// until an engine with the blocking calls attaches.
    let contentBlocking = ContentBlockingController()
    /// Settings › Profiles › Passkeys on This Mac: which store this launch
    /// may use, and the engine's when one attached (`LocalPasskeysModel.swift`).
    let localPasskeys = LocalPasskeysController()
    /// Dark mode for websites: the engine seam, Darni's appearance and the
    /// sites with a choice of their own (`BrowserViewModel+WebsiteDarkMode.swift`).
    /// Hidden until an engine with the call attaches.
    let websiteDarkMode: WebsiteDarkModeController
    /// Blocking's recent log lines, newest last (the Chromium shell logs them).
    @ObservationIgnored var contentBlockingEvents: [String] = []
    @ObservationIgnored var onContentBlockingEvent: ((String) -> Void)?
    @ObservationIgnored var taskManagerWindow: TaskManagerWindowController?
    /// Permission answers per site (URL field indicator; WebKit's remembered answers).
    let sitePermissions: SitePermissionsController
    /// Command-bar visit history, saved next to the sidebar file.
    var visitHistory: VisitHistory
    /// No sidebar file yet, or an onboarding that never finished: the empty
    /// starter stands in until the onboarding makes the person's spaces
    /// (Onboarding/FirstRunOnboarding.swift).
    let isFirstRun: Bool
    private(set) var onboardingSetupState: OnboardingSetupState
    @ObservationIgnored let historyFileURL: URL?
    @ObservationIgnored var historySaveWorkItem: DispatchWorkItem?
    @ObservationIgnored let historySaveQueue = DispatchQueue(label: "net.rearc.history.persistence", qos: .utility)
    /// Last URL recorded per tab: a commit and its load-stop report the same visit.
    @ObservationIgnored var lastRecordedVisit: [Tab.ID: String] = [:]
    /// The page in HTML fullscreen, and what to restore when it leaves.
    var htmlFullscreen: HTMLFullscreenSession?
    /// Tabs whose engine the shell dropped to unload them (rows dim until shown).
    var unloadedTabIDs: Set<Tab.ID> = []
    /// Last time each tab was on screen, for the automatic unload.
    @ObservationIgnored var tabLastShown: [Tab.ID: Date] = [:]
    /// Last time an installed extension attached chrome.debugger to each
    /// sidebar tab (`noteExtensionUse`): tab sleep's idle checks count from
    /// it too (`TabUnloadCandidate.lastExtensionUse`). Never the shown time.
    @ObservationIgnored var tabExtensionUse: [Tab.ID: Date] = [:]
    /// The browser window each tab was on screen in last (`noteVisibleTabsShown`).
    @ObservationIgnored var tabLastShownWindow: [Tab.ID: SidebarWindowID] = [:]
    /// When the window that showed a tab last closed, for the tabs no window has shown
    /// since: they unload `closedWindowUnloadWait` after it (`noteTabsLeft(byClosing:)`).
    @ObservationIgnored var tabWindowClosedAt: [Tab.ID: Date] = [:]
    /// How long after its window closed a tab is unloaded.
    @ObservationIgnored var closedWindowUnloadWait: TimeInterval = TabUnloadPolicy.closedWindowWait
    /// Tabs whose page answered the automatic unload with "Leave site?": left loaded
    /// until they have been shown again (`unloadAskingThePage`, `unloadThroughItsPage`).
    @ObservationIgnored var tabsThatAskedToStay: Set<Tab.ID> = []
    /// Tabs whose page the automatic unload has asked, to discard it or to close it, and that
    /// have not answered yet: one question at a time.
    @ObservationIgnored var tabsAskedToCloseForUnload: Set<Tab.ID> = []
    /// When each sidebar tab was first shown or loaded in Darni, kept in
    /// `TabOpened.json` beside the sidebar file, local only (`BrowserViewModel+TabOpenedMarks.swift`).
    @ObservationIgnored var tabOpenedMarks: TabOpenedMarks
    @ObservationIgnored let tabOpenedMarksURL: URL?
    @ObservationIgnored var tabOpenedMarksSaveWorkItem: DispatchWorkItem?
    /// "Also clear the Archive" for each profile (`BrowserViewModel+ClearBrowsingData.swift`).
    var clearPreferences = ClearBrowsingDataPreferences()
    /// What the last clear did, for the log and tests.
    @ObservationIgnored var lastBrowsingDataClear: BrowsingDataClearReport?
    /// Freeze requests this shell made, for tab sleep's file log lines.
    @ObservationIgnored var tabFreezeJournal = TabFreezeJournal()
    /// Tabs put to sleep from the Task Manager: the rule does not wake them
    /// for being "no longer due"; using or showing them does.
    @ObservationIgnored var tabsSleptByHand: Set<Tab.ID> = []
    @ObservationIgnored var tabSleepLog = TabSleepLog.standard
    /// Tabs a memory pressure pass put to sleep or unloaded
    /// (`BrowserViewModel+MemoryPressure`): the Task Manager says "low memory"
    /// until the tab is shown, wakes or is unloaded another way, and the rule
    /// doesn't wake them for being "no longer due".
    @ObservationIgnored var tabsSleptForLowMemory: Set<Tab.ID> = []
    /// What macOS said of memory last (`TabSleepSystemWatch`).
    @ObservationIgnored var memoryPressureLevel: MemoryPressureLevel = .normal
    /// The memory pressure pass running now, if one is.
    @ObservationIgnored var memoryPressurePass: MemoryPressurePass?
    /// macOS's memory pressure source and the wake notification, from startup.
    @ObservationIgnored var tabSleepSystemWatch: TabSleepSystemWatch?
    /// Runs a pass's next step after the delay; tests run the steps themselves.
    @ObservationIgnored var scheduleMemoryPressureStep: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// Every page the engine has open now, whoever holds it, less the engine's own
    /// tools and extension pages (Chromium: `ChromiumRuntime.openPages`). nil: the
    /// leftover page check has nothing to look at (WebKit, a test, the self-test's model).
    @ObservationIgnored var livePages: (() -> [any WebEngine])?
    /// The leftover page check's sightings (`closeLeftoverPages`).
    @ObservationIgnored var leftoverPages = LeftoverPageSweep<LeftoverPageKey>()
    /// Leftovers a window shows, logged once each.
    @ObservationIgnored var leftoverPagesLoggedOnScreen: Set<UUID> = []
    /// Unload inactive tabs after this long unseen (remembered).
    var tabUnloadThreshold: TabUnloadThreshold = .load(from: .standard) {
        didSet { tabUnloadThreshold.save(to: tabUnloadDefaults) }
    }
    /// Freeze inactive tabs after this long unseen (remembered). A shorter
    /// wait takes effect at the next check; a longer one, or Never, thaws the
    /// tabs that are no longer due at once.
    var tabFreezeThreshold: TabFreezeThreshold = .load(from: .standard) {
        didSet {
            tabFreezeThreshold.save(to: tabUnloadDefaults)
            if tabFreezeThreshold != oldValue { runAutoFreeze() }
        }
    }
    @ObservationIgnored var tabUnloadDefaults: UserDefaults = .standard
    /// Waits between tries of a discard the engine refused for the moment.
    @ObservationIgnored var discardRetryDelays: [TimeInterval] = BrowserViewModel.discardRetryDelays
    private(set) var startupDeferred = false
    @ObservationIgnored private var didFinishStartup = false
    /// A mutation's engine reconcile and boost sync are queued (`scheduleMutationFollowUp`).
    @ObservationIgnored var mutationFollowUpScheduled = false
    @ObservationIgnored private var transientWarmupScheduled = false

    init(
        store: SidebarStore? = nil,
        persistence: SidebarFilePersistence? = nil,
        nowPlaying: MediaKeyRouting? = nil,
        syncEngine: SyncEngine? = nil,
        faviconStore: FaviconStore? = nil,
        preparedStartup: PreparedBrowserStartup? = nil,
        deferStartup: Bool = false
    ) {
        let persistence = persistence ?? SidebarFilePersistence()
        self.persistence = persistence
        self.faviconStore = faviconStore
            ?? FaviconStore(directory: persistence.fileURL.deletingLastPathComponent().appendingPathComponent("Favicons", isDirectory: true))
        self.avatarImages = ProfileAvatarImageStore(besideSidebarFile: persistence.fileURL)
        self.store = store ?? SidebarFilePersistence.loadStore(persistence: persistence)
        self.sidebarRecoveredFromCorruption = persistence.loadOutcome == .recoveredFromCorruptFile
        self.isFirstRun = persistence.isFirstRun
        self.onboardingSetupState = persistence.onboardingSetupState
        let historyFile = Self.siblingFile(VisitHistoryFile.fileName, of: persistence.fileURL)
        self.historyFileURL = historyFile
        self.visitHistory = preparedStartup?.history ?? VisitHistoryFile.load(from: historyFile)
        let marksFile = Self.siblingFile(TabOpenedMarks.fileName, of: persistence.fileURL)
        self.tabOpenedMarksURL = marksFile
        self.tabOpenedMarks = TabOpenedMarks.load(from: marksFile)
        let siteSearchFile = Self.siblingFile(ImportedSiteSearches.fileName, of: persistence.fileURL)
        self.importedSiteSearchesURL = siteSearchFile
        self.importedSiteSearches = ImportedSiteSearches.load(from: siteSearchFile)
        let reinstallFile = Self.siblingFile(PendingExtensionReinstall.fileName, of: persistence.fileURL)
        self.pendingExtensionReinstallURL = reinstallFile
        self.pendingExtensionReinstall = PendingExtensionReinstall.load(from: reinstallFile)
        self.membershipCard = MembershipCardStore(fileURL: Self.siblingFile(MembershipCard.fileName, of: persistence.fileURL))
        self.downloads = DownloadsController(fileURL: Self.siblingFile(DownloadListFile.fileName, of: persistence.fileURL), prepared: preparedStartup?.downloads,
                                             turnBudget: DownloadsController.appTurnBudget)
        engineHost.downloadCenter = downloads.webKit
        self.sitePermissions = SitePermissionsController(fileURL: Self.siblingFile(SitePermissionStore.fileName, of: persistence.fileURL), prepared: preparedStartup?.permissions)
        self.websiteDarkMode = WebsiteDarkModeController(fileURL: Self.siblingFile(WebsiteDarkModeSites.fileName, of: persistence.fileURL))
        engineHost.sitePermissions = sitePermissions
        self.nowPlaying = nowPlaying ?? NowPlayingController()
        let engine = syncEngine ?? MainActor.assumeIsolated {
            CloudKitSyncAvailability.makeEngine(stateFileURL: Self.siblingFile(SidebarSyncStateFile.fileName, of: persistence.fileURL), initialState: preparedStartup?.syncState)
        }
        self.syncEngine = engine
        self.syncPipeline = SyncOutboundPipeline(journal: self.store.mutationJournal, engine: engine)
        self.syncStatus = engine.status
        engine.onStatusChange = { [weak self] status in
            self?.syncStatus = status
        }
        attachSync()
        self.store.mutationJournal.onAppend = { [weak self] entry in
            self?.syncPipeline.handleJournalEntry(entry)
        }
        engineHost.linkRouter = self
        installTidyDownloads()
        installDownloadStartNotes()
        // A close or unload never hands the selection to a row without a
        // live page (a saved pin, a favorite, an unloaded Today tab):
        // selecting it would load it. A space coming back on screen asks the
        // same of every row.
        self.store.isTabOpen = { [weak self] id in self?.canUnloadTab(id) ?? false }
        self.store.newTabPosition = newTabPosition
        shortcutRouter.binding = { [weak self] key, modifiers in
            (self?.shortcutOverrides ?? ShortcutOverrides()).binding(for: key, modifiers: modifiers)
        }
        self.persistence.start(autoSave: self.store) { [weak self] in
            self?.scheduleMutationFollowUp()
        }
        if self.store.selectedItemID == nil {
            if let first = self.store.displayTabs().first {
                self.store.selectTab(first.id)
            } else if let easel = self.store.allEaselRefs().first {
                self.store.selectEasel(easel.id)
            }
        }
        startupDeferred = deferStartup
        if !deferStartup { finishStartup() }
    }

    /// A first run's onboarding is starting: until it finishes, every launch
    /// is a first run. The marker records the untouched starter, and the
    /// starter is saved now: a launch killed before its first edit would
    /// otherwise make a new starter, with a new profile, and leave the
    /// engine folder the first one opened unused.
    func beginFirstRunOnboarding() {
        persistence.beginOnboarding(starter: pristineStarter())
        persistence.flush()
    }

    /// The sidebar as the starter (or an older build's sample) left it; empty once it changed.
    private func pristineStarter() -> SidebarFilePersistence.OnboardingStarter {
        guard SidebarSyncProjection.isPristine(store.makeSnapshot()) else { return SidebarFilePersistence.OnboardingStarter() }
        return SidebarFilePersistence.OnboardingStarter(
            spaceIDs: store.spaces.map(\.id),
            favoriteIDs: store.profiles.flatMap { store.favorites(in: $0.id).map(\.id) },
            itemIDs: store.spaces.flatMap { space in Self.rowIDs(store.content(for: space.id)) })
    }

    private static func rowIDs(_ content: SidebarStore.SpaceContent) -> [UUID] {
        func ids(_ entries: [SidebarEntry]) -> [UUID] {
            entries.flatMap { entry -> [UUID] in
                switch entry {
                case .folder(let folder): return [folder.id] + ids(folder.children)
                case .split(let split): return [split.id] + split.tabs.map(\.id)
                default: return [entry.id]
                }
            }
        }
        return ids(content.pinned) + ids(content.today)
    }

    /// The starter an onboarding (perhaps an interrupted one) replaces, as
    /// far as it is still here.
    var onboardingStarter: SidebarFilePersistence.OnboardingStarter {
        var starter = persistence.onboardingStarter ?? pristineStarter()
        let rows = Set(starter.itemIDs)
        starter.spaceIDs = starter.spaceIDs.filter { id in
            store.space(withID: id) != nil && Self.rowIDs(store.content(for: id)).allSatisfy(rows.contains)
        }
        starter.favoriteIDs = starter.favoriteIDs.filter { store.tab(withID: $0) != nil }
        return starter
    }

    /// Set once this launch's first-run onboarding completed or was deferred.
    private var syncOnboardingResolved = false
    private var syncStarted = false

    /// Sync starts with the services, but on a first run only after onboarding
    /// completed or was deferred, so the starter sidebar and a half-done import
    /// never upload.
    private func startSyncIfReady() {
        guard didFinishStartup, !syncStarted, !isFirstRun || syncOnboardingResolved else { return }
        syncStarted = true
        syncEngine.start()
    }

    /// “Onboard later” keeps setup available inside the browser, including
    /// after a restart, without playing the takeover on each launch.
    func deferFirstRunOnboarding() {
        persistence.flush()
        persistence.deferOnboarding()
        onboardingSetupState = persistence.onboardingSetupState
        syncOnboardingResolved = true
        startSyncIfReady()
    }

    func dismissOnboardingCard() {
        persistence.dismissOnboardingCard()
        onboardingSetupState = persistence.onboardingSetupState
    }

    /// The first run's onboarding completed or was explicitly skipped by a
    /// launch flag. The sidebar is written first: it may not have changed yet, and
    /// without the file the next launch would be a first run again.
    func finishFirstRunOnboarding() {
        persistence.flush()
        persistence.finishOnboarding()
        onboardingSetupState = persistence.onboardingSetupState
        syncOnboardingResolved = true
        startSyncIfReady()
    }

    /// The cached sidebar can render before page/profile creation, archive,
    /// sync and media setup. Idempotent so multiple windows cannot start twice.
    func finishStartup() {
        guard !didFinishStartup else { return }
        didFinishStartup = true
        let wasDeferred = startupDeferred
        startupDeferred = false
        #if REARC_CHROMIUM
        LaunchTimeline.servicesStarted = ProcessInfo.processInfo.systemUptime
        #endif
        PerfSignposts.launchEvent("ServicesStarting")
        startSyncIfReady()
        observeSearchProvider()
        wireMediaKeyHandlers()
        runAutoArchive()
        startAutoArchiveTimer()
        startTabSleepSystemWatch()
        sweepCaptureShareFolders(waiting: false)
        // The first launch with a card sets ReArc's start date.
        membershipCard.loadInBackground()
        locateOnePasswordAppIfPromptMayShow()
        if migratesSettingsOnStartup { migrateVideoLeaveMode() }
        loadSelectedIfNeeded()
        if wasDeferred { restoreLittleArcWindowsIfNeeded() }
        MainActor.assumeIsolated { livePanel.track() }
    }

    func mediaState(for tabID: Tab.ID) -> WebMediaState {
        mediaStateByTab[tabID] ?? .silent
    }

    func showsAudibleIndicator(for tabID: Tab.ID) -> Bool {
        tabMuteModel.showsAudibleIndicator(for: tabID, media: mediaState(for: tabID))
    }

    func muteTab(_ tabID: Tab.ID) {
        guard let tab = store.tab(withID: tabID) else { return }
        let profileID = profileID(for: tab)
        engineHost.setMuted(true, forTabID: tabID, profileID: profileID)
        tabMuteModel.markUserMuted(tabID)
    }

    /// Storage context for a tab's engine: the profile owning its space, or
    /// owning the favorites strip it sits in.
    func profileID(for tab: Tab) -> Profile.ID {
        store.profileID(ofTab: tab.id)
    }

    func profileID(forTabID id: Tab.ID) -> Profile.ID? {
        store.tab(withID: id).map { profileID(for: $0) }
    }

    /// The loaded engine of sidebar tab `id`, in its profile; nil when the tab
    /// is gone or has none. Ask it with `as?` for what the page can do
    /// (`TabDiscarding`, `TabFreezing`).
    func liveEngine(for id: Tab.ID) -> (any WebEngine)? {
        profileID(forTabID: id).flatMap { engineHost.engine(forTabID: id, profileID: $0) }
    }

    func handleWindowOcclusion(_ state: WindowOcclusionState) {
        windowOcclusionState = state
        if state == .visible {
            autoPiPTriggeredThisOcclusion.removeAll()
        }
        evaluateAutoPiPIfNeeded()
    }

    var themeColor: Color {
        let theme = store.activeSpace.theme
        return Color(red: theme.red, green: theme.green, blue: theme.blue)
    }

    var syncStatusColor: Color {
        switch SyncStatusPresentation(syncStatus).indicator {
        case .grey: return Color(nsColor: .systemGray)
        case .blue: return .blue
        case .green: return .green
        case .red: return .red
        }
    }

    var syncStatusHelp: String {
        SyncStatusPresentation(syncStatus).help
    }

    // MARK: - Selection & navigation

    var activeSplit: SplitViewItem? {
        guard let id = store.selectedItemID else { return nil }
        return store.split(withID: id)
    }

    /// A sidebar click shows the item, closing the Library even when the
    /// item was already selected under it.
    func selectTab(_ id: Tab.ID) {
        PerfSignposts.interaction(.tabSwitch, "select")
        closeLibrary()
        store.selectTab(id)
        loadSelectedIfNeeded()
    }

    func selectSplit(_ splitID: SplitViewItem.ID, focusTabID: Tab.ID? = nil) {
        closeLibrary()
        store.selectSplit(splitID, focusTabID: focusTabID)
        loadSelectedIfNeeded()
    }

    func selectNextTab() {
        if let window = keyPrivateWindow { return window.selectTab(offset: 1) }
        store.selectNextTab()
        loadSelectedIfNeeded()
    }

    func selectPreviousTab() {
        if let window = keyPrivateWindow { return window.selectTab(offset: -1) }
        store.selectPreviousTab()
        loadSelectedIfNeeded()
    }

    /// Cmd+W / hover close. A favorite is unloaded (engine dropped, kept in
    /// the strip) and a pinned tab is unloaded back to its saved URL, as in
    /// Arc; anything else is closed and archived. The row's ✕ on an unloaded
    /// pinned tab removes it instead (`closeTabFromRow`).
    func closeTab(_ id: Tab.ID) {
        // A tab group's last tab: "Close tab and delete group?" first.
        confirmEmptyingTabGroups(byTaking: [id], closing: true) { [weak self] emptied in
            self?.closeTabWithoutAsking(id, leaving: emptied)
        }
    }

    /// `closeTab` once the question about the tab's group is answered, or
    /// for a caller that asked it for several tabs at once. The groups in
    /// `emptied` are deleted when the tab has gone and left them empty.
    func closeTabWithoutAsking(_ id: Tab.ID, leaving emptied: [TabGroup.ID] = []) {
        // The page may ask "Leave site?" first (Chromium beforeunload); Stay keeps the tab, and its group.
        closeThroughPage(id) { [weak self] in
            self?.closeTabNow(id)
            self?.deleteTabGroupsLeftEmpty(emptied)
        }
    }

    private func closeTabNow(_ id: Tab.ID) {
        guard store.tab(withID: id) != nil else { return }
        if store.kind(of: id) == .favorite {
            unloadFavorite(id)
            return
        }
        if store.kind(of: id) == .pinned, store.splitContaining(tabID: id) == nil {
            unloadPinnedTab(id)
            return
        }
        deleteTabNow(id)
    }

    /// Removes a tab from the sidebar (to the archive), pinned tabs included.
    func deleteTab(_ id: Tab.ID) {
        takingFromTabGroups([id], closing: true) { [weak self] in self?.deleteTabNow(id) }
    }

    /// The ordinary close of a tab, with nothing asked: its row goes to the archive, the
    /// selection moves by the usual rule and what is selected shows. `deleteTab` asks about
    /// a tab group first; a page that closed by itself has nobody to ask (`tabPageClosed`).
    func deleteTabNow(_ id: Tab.ID) {
        store.closeTab(id)
        tabOpeners.forget(id)
        pruneTabOpenedMarks()
        releaseEngine(for: id)
        TabThumbnails.shared.remove(id)
        loadSelectedIfNeeded()
    }

    /// Back to the saved URL, unloaded. A Chromium page still on its saved
    /// URL is discarded in place (history kept); otherwise the engine goes.
    func unloadPinnedTab(_ id: Tab.ID) {
        let atSavedURL = store.tab(withID: id).map { !$0.isAwayFromSavedURL } ?? false
        let engine = discardableEngine(for: id)
        guard store.unloadPinnedTab(id) else { return }
        finishUnload(id, discarding: atSavedURL ? engine : nil)
    }

    func unloadFavorite(_ id: Tab.ID) {
        let engine = discardableEngine(for: id)
        store.unloadFavorite(id)
        finishUnload(id, discarding: engine)
    }

    private func discardableEngine(for id: Tab.ID) -> (any WebEngine)? {
        guard let engine = liveEngine(for: id), engine is TabDiscarding else { return nil }
        return engine
    }

    private func finishUnload(_ id: Tab.ID, discarding engine: (any WebEngine)?) {
        if engine == nil {
            releaseEngine(for: id)
            unloadedTabIDs.insert(id)
            taskManager.noteTabControl(.unloaded, sidebarID: id.uuidString, cause: .sidebar)
        }
        // The selection moved; its page shows (and this one hides) before the discard.
        loadSelectedIfNeeded()
        if let engine { unloadEngine(engine, tabID: id, dropIfRefused: true, cause: .sidebar) }
    }

    /// Remove from Favorites: deletes the favorite.
    func removeFavorite(_ id: Tab.ID) {
        guard store.kind(of: id) == .favorite else { return }
        store.closeTab(id)
        releaseEngine(for: id)
        loadSelectedIfNeeded()
    }

    func releaseEngine(for id: Tab.ID) {
        // The tab is gone from the sidebar (closed, archived, cleared), not unloaded: the
        // Task Manager measures what the close frees and names a process it leaves running.
        if store.tab(withID: id) == nil { taskManager.noteTabControl(.closed, sidebarID: id.uuidString, cause: .closed) }
        reader.forget(tabID: id)
        endPageReturn(id)
        // What tab sleep noted of the page that is going, and of the tab if it left the sidebar.
        forgetTabSleepState(id)
        faviconObservedEngines[id] = nil
        faviconStore.forgetTab(id)
        titleObservedEngines[id] = nil
        observedPageTitles[id] = nil
        mediaSubscriptions[id] = nil
        mediaStateByTab[id] = nil
        // A Picture in Picture the shell started was that page's: a later engine of the tab
        // (a pinned tab chosen again after its page closed behind the shell) is not in one.
        autoPiPEnteredTabIDs.remove(id)
        captureSubscriptions[id] = nil
        captureStateByTab[id] = nil
        forgetScreenShares(of: id)
        tabMuteModel.markUserUnmuted(id)
        closeDevTools(for: id)
        engineHost.remove(id)
        refreshNowPlaying()
    }

    /// Close Split View. A tab group's only member asks first, as its last
    /// tab does ("Close tabs and delete group?"): the count is of tabs.
    func closeSplit(_ splitID: SplitViewItem.ID) {
        guard store.tabGroupID(holding: splitID) != nil else { return closeSplitNow(splitID) }
        takingFromTabGroups([splitID], closing: true) { [weak self] in self?.closeSplitNow(splitID) }
    }

    private func closeSplitNow(_ splitID: SplitViewItem.ID) {
        if let split = store.split(withID: splitID) {
            split.tabs.forEach { tab in
                engineHost.remove(tab.id)
                mediaSubscriptions[tab.id] = nil
                mediaStateByTab[tab.id] = nil
                captureSubscriptions[tab.id] = nil
                captureStateByTab[tab.id] = nil
                forgetScreenShares(of: tab.id)
            }
        }
        store.closeSplit(splitID)
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
    }

    func unsplit(_ splitID: SplitViewItem.ID) {
        store.unsplit(splitID)
        loadSelectedIfNeeded()
    }

    func unsplitTabIfInSplit(_ tabID: Tab.ID) {
        guard let location = store.splitContaining(tabID: tabID) else { return }
        if store.removeTabFromSplit(splitID: location.split.id, tabID: tabID) {
            loadSelectedIfNeeded()
        }
    }

    func addSplitView(orientation: SplitLayoutOrientation) {
        if store.selectedTab == nil {
            newTab()
        }
        // The person's own command: a blank pane that joins a split in an extension's tab
        // group is told to the engine as their edit (tab/116), as a drag into the group is.
        store.personsGroupEdit { addSplitViewNow(orientation: orientation) }
    }

    private func addSplitViewNow(orientation: SplitLayoutOrientation) {
        guard let anchorTab = store.selectedTab else { return }
        let sectionKind: Tab.Kind = anchorTab.kind == .pinned ? .pinned : .today
        if let existing = store.splitContaining(tabID: anchorTab.id)?.split {
            // Inside a split: add a blank pane, up to four.
            guard !existing.isFull else { return showSplitFullToast() }
            let pane = store.addTab(kind: sectionKind, title: "New Tab", url: URL(string: "about:blank")!)
            guard store.splitTab(pane.id, with: anchorTab.id) != nil else {
                store.closeTab(pane.id)
                engineHost.remove(pane.id)
                return
            }
            loadSelectedIfNeeded()
            return
        }
        let companion = store.addTab(
            kind: sectionKind,
            title: "New Tab",
            url: URL(string: "about:blank")!
        )
        // The tab on show is in a folder: the split is made there, with the blank pane beside it.
        if store.parent(of: companion.id) != store.parent(of: anchorTab.id) {
            store.moveItem(companion.id, relativeTo: anchorTab.id, after: true)
        }
        guard store.createSplit(tabIDs: [anchorTab.id, companion.id], orientation: orientation) != nil else {
            store.closeTab(companion.id)
            engineHost.remove(companion.id)
            return
        }
        loadSelectedIfNeeded()
    }

    /// ⌘W: the selection's rows, else the selected tab. In a browser window that shows
    /// nothing (a new window from ⌘N, a window left blank by an unload) it closes the
    /// window, as in Arc; until 1615 it did nothing there and only ⇧⌘W closed the window.
    func closeSelectedTab() {
        if let ids = keySelectionIDs { return closeItems(ids) }
        guard let id = store.selectedTabID else { return closeKeyWindowIfEmpty() }
        closeTab(id)
    }

    /// Whether ⌘W in browser window `window` closes the window: nothing is selected in it
    /// (no tab, split, Easel or note), and nothing else is on its card for ⌘W to be about
    /// (a Peek, the Library's page).
    ///
    /// The last browser window closes this way too, as Arc's does and as ⇧⌘W and the
    /// window's own close button do here: Darni keeps running, and its Dock icon or ⌘N
    /// opens a window again.
    func closeShortcutClosesWindow(in window: SidebarWindowID?) -> Bool {
        keyPrivateWindow == nil && keySelectionIDs == nil && selectedItemID(in: window) == nil
            && !showsPeek(in: window) && librarySection(in: window)?.coversPage != true
    }

    private func closeKeyWindowIfEmpty() {
        let window = store.keyWindowID
        guard closeShortcutClosesWindow(in: window) else { return }
        windowPresenter?.closeBrowserWindow(window)
    }

    func selectSpace(_ id: Space.ID) {
        PerfSignposts.interaction(.spaceSwitch, "select")
        store.selectSpace(id)
        loadSelectedIfNeeded()
    }

    func selectProfile(_ id: Profile.ID) {
        PerfSignposts.interaction(.profileSwitch, "select")
        guard store.profile(withID: id) != nil, id != store.activeProfileID else { return }
        store.selectProfile(id)
        loadSelectedIfNeeded()
    }

    /// Deletes a profile, with its containers, and drops engines that used
    /// them. Without `deletingSpaces` they must own no spaces.
    @discardableResult
    func deleteProfile(_ id: Profile.ID, deletingSpaces: Bool = false) -> ProfileMutationError? {
        let doomed = store.profilesDeleted(with: id)
        let littleArcs = Dictionary(grouping: store.littleArcLiveWindows.filter { doomed.contains($0.profileID) }, by: \.profileID)
        if let error = store.deleteProfile(id, deletingSpaces: deletingSpaces) { return error }
        doomed.forEach(engineHost.evictEngines(forProfileID:))
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        // Each one's engine data goes as a deleted container's does (S-07).
        for profileID in doomed { onProfileDeleted?(profileID, littleArcs[profileID]?.map(\.id) ?? []) }
        // The sites it had a dark mode choice for go with it.
        websiteDarkMode.profilesDeleted(doomed)
        return nil
    }

    func cycleSpace(forward: Bool = true) {
        PerfSignposts.interaction(.spaceSwitch, forward ? "next" : "previous")
        store.cycleSpace(forward: forward)
        loadSelectedIfNeeded()
    }

    /// Ctrl+1…9.
    func selectSpace(atIndex index: Int) {
        PerfSignposts.interaction(.spaceSwitch, "index \(index)")
        guard store.selectSpace(atIndex: index) else { return }
        loadSelectedIfNeeded()
    }

    /// Creates the suggested next space directly (no dialog).
    @discardableResult
    func addSpace() -> Space {
        let space = store.createSpace(from: SpaceDraft.suggested(in: store, containerPolicy: newSpaceContainerPolicy)) ?? store.activeSpace
        loadSelectedIfNeeded()
        return space
    }

    /// New Space: Create a Space opens as a page after the last space of
    /// the window's sidebar (name, icon, theme, profile). Arc starts it blank
    /// on its built-in theme (ARC-RECORDING-ANALYSIS.md §1, row 7) and fades
    /// to it; pulled past the last space it pops in at once.
    func beginSpaceCreation(profileID: Profile.ID? = nil, in window: SidebarWindowID? = nil,
                            origin: SpaceCreationSession.Origin = .command) {
        let window = window ?? store.keyWindowID
        if librarySection(in: window) != nil { closeLibrary(in: window) }
        let draft = SpaceDraft.blank(in: store, profileID: profileID, containerPolicy: newSpaceContainerPolicy)
        swapCreationPage(SpaceCreationSession(draft: draft, window: window, origin: origin), origin: origin)
    }

    /// Cancel: the page fades back to the space the window was on.
    func cancelSpaceCreation() {
        guard spaceCreation != nil else { return }
        swapCreationPage(nil, origin: nil)
    }

    private func swapCreationPage(_ session: SpaceCreationSession?, origin: SpaceCreationSession.Origin?) {
        var transaction = Transaction(animation: .easeOut(duration: max(SpaceCreationSession.fadeDuration(opening: origin), 0.12)))
        transaction.swapsCreationPage = true
        withTransaction(transaction) { spaceCreation = session }
    }

    /// A page's theme: a space's, or Create a Space's draft.
    func pageTheme(_ id: Space.ID) -> SpaceTheme? {
        id == SpaceCreationSession.pageID ? creationShell?.draft.theme : store.space(withID: id)?.theme
    }

    /// The window shows Create a Space's page.
    func isCreatingSpace(in window: SidebarWindowID?) -> Bool {
        creationShell?.isShown(in: window) ?? false
    }

    /// The theme a window wears: its space's, or the draft's while it
    /// shows Create a Space.
    func shownTheme(in window: SidebarWindowID?) -> SpaceTheme {
        if let session = creationShell, session.isShown(in: window) { return session.draft.theme }
        return space(in: window).theme
    }

    @discardableResult
    func createSpace(from draft: SpaceDraft) -> Space? {
        guard let space = store.createSpace(from: draft) else { return nil }
        spaceCreation = nil
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        return space
    }

    /// The bench's end event for shell animations (`--rearc-bench`).
    enum ShellAnimation { case sidebarToggle, sidebarPeek }
    @ObservationIgnored var onShellAnimationComplete: ((ShellAnimation) -> Void)?

    /// Arc's ⌘S has exactly one intermediate frame at 10 fps in 4 of 4
    /// events and never passes its end, so ≈ 100–150 ms with no overshoot.
    /// It replaces wave 30's inferred `spring(response: 0.35, dampingFraction: 0.85)`.
    static let sidebarAnimationDuration = 0.12
    static let sidebarAnimation = Animation.timingCurve(0.3, 0, 0.2, 1, duration: sidebarAnimationDuration)

    /// Loads the selected tab's URL into its engine if the engine isn't
    /// already showing it (fresh engine or URL changed in the model).
    func loadSelectedIfNeeded() {
        guard !startupDeferred else { return }
        scheduleTransientWarmup()
        library.closeStale { [unowned self] in selectedItemID(in: $0) }
        applyAutoPiPOnTabSwitch()
        let backFromUnload = noteVisibleTabsShown()
        TabThumbnails.shared.tabShown(in: self)
        shownPageFollowsSelection()
        if store.selectedEaselRef != nil { return }
        if let split = activeSplit {
            for tab in split.tabs {
                markTabOpened(tab.id)
                let pid = profileID(for: tab)
                let engine = engineHost.engine(for: tab, profileID: pid)
                configureLinkPeek(on: engine, tab: tab)
                loadStoredPageIfNeeded(engine, for: tab)
                wireMediaObserver(for: tab)
                syncBoosts(for: tab)
            }
            return
        }
        guard let tab = store.selectedTab else { return }
        markTabOpened(tab.id)
        let engine = engineHost.engine(for: tab, profileID: profileID(for: tab))
        configureLinkPeek(on: engine, tab: tab)
        loadStoredPageIfNeeded(engine, for: tab)
        // Its page comes back after an unload: not drawn until it has drawn something.
        if backFromUnload.contains(tab.id) { beginPageReturn(tab.id, engine: engine) }
        (engine as? PageZoomRefreshing)?.refreshZoomFactor()
        wireMediaObserver(for: tab)
        syncBoosts(for: tab)
    }

    /// Off the input turn. No URL is loaded, and the pool never contains
    /// visited pages, so history, callbacks and prompts cannot leak to a new UI.
    private func scheduleTransientWarmup() {
        #if REARC_CHROMIUM
        guard ChromiumRuntime.active != nil, !transientWarmupScheduled else { return }
        transientWarmupScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.transientWarmupScheduled = false
            self.engineHost.prepareTransientEngines(profileID: self.store.activeProfileID)
        }
        #endif
    }

    func syncAllTabBoosts() {
        ModelSignposts.measure(ModelSignposts.model, "SyncAllBoosts") { syncAllTabBoostsNow() }
    }

    /// After any store mutation: engine ownership and every engine's boosts,
    /// once per main-queue turn rather than once per mutation (a tab switch
    /// makes several). The paths that need either at once (closing tabs,
    /// spaces and profiles, boost library edits, a navigation commit) call
    /// them directly.
    private func scheduleMutationFollowUp() {
        guard !mutationFollowUpScheduled else { return }
        mutationFollowUpScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.mutationFollowUpScheduled = false
            self.reconcileEngineOwnership()
            // A tab that left the sidebar (closed, archived, deleted, here or by sync) takes its mark with it.
            self.pruneTabOpenedMarks()
            self.pruneIncomingLinkAddresses()
            // A boost that sync just brought, or one just switched on: a file's script boost
            // scoped to a public suffix does not stay on until the next launch (security BO-01).
            self.switchOffFileScriptBoostsScopedToASuffix()
            self.syncAllTabBoosts()
            self.contentBlockingSettingsChanged()
            self.websiteDarkModeProfilesChanged()
        }
    }

    /// The engine's site names have just arrived: every tab's engine may try a plan it gave
    /// up on, and every plan is made again with the names (a saved scope the engine names no
    /// site stays out, `BoostScopeMatcher.savedScopeRuns`; security, c4401b62d).
    func siteNamesArrived() {
        for (_, _, engine) in engineHost.allTabEngines() { engine.boostSiteNamesArrived() }
        syncAllTabBoostsNow()
    }

    private func syncAllTabBoostsNow() {
        for (tabID, profileID, engine) in engineHost.allTabEngines() {
            guard let tab = store.tab(withID: tabID) else { continue }
            let entries = store.activeBoostEntries(for: tab)
            engine.installBoosts(entries)
            wireNavigationCommit(for: tab, profileID: profileID)
        }
    }

    func syncBoosts(for tab: Tab) {
        let entries = store.activeBoostEntries(for: tab)
        let pid = profileID(for: tab)
        engineHost.syncBoosts(for: tab, profileID: pid, entries: entries)
        wireNavigationCommit(for: tab, profileID: pid)
    }

    private func wireNavigationCommit(for tab: Tab, profileID: Profile.ID) {
        wireMediaObserver(for: tab)
        observeFavicon(of: engineHost.engine(for: tab, profileID: profileID), tabID: tab.id)
        observePageTitle(of: engineHost.engine(for: tab, profileID: profileID), tabID: tab.id)
        guard let wk = engineHost.engine(for: tab, profileID: profileID) as? NavigationCommitReporting else { return }
        wk.onNavigationCommit = { [weak self] url, title in
            self?.handleTabNavigationCommit(tabID: tab.id, url: url, title: title)
        }
    }

    /// A new engine's first document is an empty about:blank, and its title
    /// ("about:blank") is still the page title when the tab's own page commits.
    /// The tab (its row, a rename's old name, the archive) keeps its own title
    /// until the page's arrives.
    static func isBlankDocumentTitle(_ title: String?, for url: URL) -> Bool {
        title == "about:blank" && url.absoluteString != "about:blank"
    }

    /// A new engine's empty first document (about:blank) committing in place
    /// of `intended`, the page it was made for: not that page. A tab and a
    /// Peek both ignore it.
    static func isEmptyFirstDocument(_ committed: URL?, standingInFor intended: URL) -> Bool {
        committed?.absoluteString == "about:blank" && intended.absoluteString != "about:blank"
    }

    func handleTabNavigationCommit(tabID: Tab.ID, url: URL?, title: String?) {
        boostSessionApplyByTab[tabID] = BoostSessionApplyMap()
        lastNavigationAt[tabID] = Date()
        // A link from another app: no address is saved until its page commits.
        guard incomingLinkCommitted(tabID, url: url) else { return }
        guard let url else { return }
        // That empty document commits before the tab's page: not the tab going
        // to about:blank, so its URL and title stay (break check 426).
        if let tab = store.tab(withID: tabID), Self.isEmptyFirstDocument(url, standingInFor: tab.url),
           engineHost.engine(forTabID: tabID, profileID: profileID(for: tab))?.canGoBack != true { return }
        let title = Self.isBlankDocumentTitle(title, for: url) ? nil : title
        if let tab = store.tab(withID: tabID) { websiteDarkModePageCommitted(.tab(tabID), profile: profileID(for: tab), url: url) }
        recordVisit(tabID: tabID, url: url, title: title)
        // A page loaded in the tab, shown or in the background: opened in Darni.
        markTabOpened(tabID)
        let resolvedTitle = (title?.isEmpty == false) ? title : nil
        let fallback = store.tab(withID: tabID)?.title ?? url.host() ?? "Page"
        store.updateTab(tabID, title: resolvedTitle ?? fallback, url: url)
        videoPageCommitted(tabID, url: url)
        noteTitleForTidy(tabID)
        // The new URL can change which boosts apply: this tab's now, the rest with the follow-up.
        if let tab = store.tab(withID: tabID) {
            engineHost.installBoosts(store.activeBoostEntries(for: tab), forTabID: tabID, profileID: profileID(for: tab))
        }
        // The tab on screen shows another page: its thumbnail follows.
        if store.selectedTabID == tabID { TabThumbnails.shared.tabShown(in: self) }
    }

    func handleLittleArcNavigationCommit(windowID: LittleArcWindow.ID, url: URL?, title: String?) {
        guard incomingLinkCommitted(windowID, url: url) else { return }
        guard let url else { return }
        if let window = store.littleArcWindow(withID: windowID) {
            websiteDarkModePageCommitted(.littleArc(windowID), profile: window.profileID, url: url)
        }
        let resolvedTitle = (title?.isEmpty == false) ? title : nil
        store.updateLittleArcWindow(id: windowID, title: resolvedTitle, url: url)
    }

    /// Subscribes to tabs that already have an engine. Creating one here would
    /// reload every sidebar tab's engine (a blank Chromium tab each) and undo
    /// unloading a favorite.
    private func wireMediaObserver(for tab: Tab) {
        guard mediaSubscriptions[tab.id] == nil,
              let engine = engineHost.engine(forTabID: tab.id, profileID: profileID(for: tab)) else { return }
        mediaSubscriptions[tab.id] = engine.mediaStatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.applyMediaState(state, tabID: tab.id, tab: tab)
            }
        if captureSubscriptions[tab.id] == nil, let capturing = engine as? MediaCaptureProviding {
            captureSubscriptions[tab.id] = capturing.mediaCapturePublisher
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    let wasInCall = self?.captureStateByTab[tab.id] != nil
                    self?.captureStateByTab[tab.id] = state.isInCall ? state : nil
                    // A call that starts is asked what a playback that starts is: did the person act on this page?
                    if state.isInCall, !wasInCall { self?.askWhetherPersonStarted(tab.id) }
                    self?.screenShareCaptureChanged(tab.id, live: state.isCapturingDisplay)
                }
        }
    }

    private func applyMediaState(_ state: WebMediaState, tabID: Tab.ID, tab: Tab) {
        if mediaStateByTab[tabID]?.isPictureInPicture == true, !state.isPictureInPicture {
            // Left PiP (its window closed, the page, back to tab): nothing to undo on return.
            autoPiPEnteredTabIDs.remove(tabID)
        }
        mediaStateByTab[tabID] = state
        if !state.isAudible, !tabMuteModel.userMutedTabIDs.contains(tabID) {
            tabMuteModel.markUserUnmuted(tabID)
        }
        if tabMuteModel.userMutedTabIDs.contains(tabID), state.isAudible {
            let pid = profileID(for: tab)
            engineHost.setMuted(true, forTabID: tabID, profileID: pid)
        }
        refreshNowPlaying()
        evaluateAutoPiPIfNeeded(for: tab)
    }

    func reconcileEngineOwnership() {
        ModelSignposts.measure(ModelSignposts.model, "ReconcileEngines") { reconcileEngineOwnershipNow() }
    }

    private func reconcileEngineOwnershipNow() {
        themeColors.retain(spaces: store.visibleSpaces)
        var tabKeys = Set<EngineHost.TabEngineKey>()
        // An archived space's pages close as a deleted space's do.
        for space in store.visibleSpaces {
            for tab in store.displayTabs(in: space.id) {
                tabKeys.insert(EngineHost.TabEngineKey(tabID: tab.id, profileID: profileID(for: tab)))
            }
        }
        engineHost.pruneTabEngines(retaining: tabKeys)

        var littleKeys = Set<EngineHost.LittleArcEngineKey>()
        for window in store.littleArcLiveWindows {
            littleKeys.insert(EngineHost.LittleArcEngineKey(id: window.id, profileID: window.profileID))
        }
        engineHost.pruneLittleArcEngines(retaining: littleKeys)

        if let session = peekSession {
            engineHost.pruneEphemeralEngines(retaining: [
                EngineHost.EphemeralEngineKey(id: session.engineID, profileID: session.profileID)
            ])
        } else {
            engineHost.pruneEphemeralEngines(retaining: [])
        }

        let liveTabIDs = Set(tabKeys.map(\.tabID))
        faviconObservedEngines = faviconObservedEngines.filter { liveTabIDs.contains($0.key) }
        faviconStore.forgetTabs(except: liveTabIDs)
        titleObservedEngines = titleObservedEngines.filter { liveTabIDs.contains($0.key) }
        for id in mediaSubscriptions.keys where !liveTabIDs.contains(id) {
            mediaSubscriptions[id] = nil
            mediaStateByTab[id] = nil
            tabMuteModel.markUserUnmuted(id)
        }
        for id in captureSubscriptions.keys where !liveTabIDs.contains(id) {
            captureSubscriptions[id] = nil
            captureStateByTab[id] = nil
            forgetScreenShares(of: id)
        }
    }

    private func evaluateAutoPiPIfNeeded(for tab: Tab? = nil) {
        let candidates: [Tab]
        if let tab {
            candidates = [tab]
        } else {
            candidates = store.visibleSpaces.flatMap { store.displayTabs(in: $0.id) }
        }
        for candidate in candidates {
            // A covered window only ever gets a floating window: its sidebar is covered too.
            guard effectiveVideoLeaveMode == .pictureInPicture else { return }
            let decision = AutoPiPPolicy.shouldAutoPiP(
                host: candidate.url.host(),
                occlusionState: windowOcclusionState,
                now: Date(),
                refusal: videoLeaveRefusal(for: candidate.id),
                settings: store.autoPiPPolicy
            )
            guard case .trigger = decision else { continue }
            guard autoPiPTriggeredThisOcclusion.insert(candidate.id).inserted else { continue }
            // The window is covered, so its sidebar cannot show the video: use the floating panel.
            if supportsSidebarVideo { livePlacementRequests[candidate.id] = .panel }
            engineHost.engine(for: candidate, profileID: profileID(for: candidate)).pictureInPicture()
        }
    }

    private func wireMediaKeyHandlers() {
        nowPlaying.onPlayPause = { [weak self] in self?.routeMediaKeyPlayPause() }
        nowPlaying.onNext = { [weak self] in self?.routeMediaKeySkipNext() }
        nowPlaying.onPrevious = { [weak self] in self?.routeMediaKeySkipPrevious() }
    }

    /// The tab the media keys and Now Playing act on (`MediaSessionRouting.primaryMediaTab`):
    /// the selected tab when it plays, else the strips' own order. One place, so the four
    /// callers can't drift apart.
    var primaryMediaTabID: Tab.ID? {
        MediaSessionRouting.primaryMediaTab(mediaByTab: mediaStateByTab, selectedTabID: store.selectedTabID,
                                            order: mediaControls.order)
    }

    private func routeMediaKeyPlayPause() {
        guard let tabID = primaryMediaTabID,
              let pid = profileID(forTabID: tabID),
              let engine = engineHost.engine(forTabID: tabID, profileID: pid) else { return }
        notePersonPressedPlay(tabID)
        engine.togglePlayPause()
    }

    private func routeMediaKeySkipNext() {
        guard let tabID = primaryMediaTabID,
              let pid = profileID(forTabID: tabID),
              let engine = engineHost.engine(forTabID: tabID, profileID: pid) else { return }
        engine.skipToNextTrack()
    }

    private func routeMediaKeySkipPrevious() {
        guard let tabID = primaryMediaTabID,
              let pid = profileID(forTabID: tabID),
              let engine = engineHost.engine(forTabID: tabID, profileID: pid) else { return }
        engine.skipToPreviousTrack()
    }

    private func refreshNowPlaying() {
        guard let tabID = primaryMediaTabID, let tab = store.tab(withID: tabID) else {
            nowPlaying.clearNowPlaying()
            return
        }
        let state = mediaState(for: tabID)
        guard state.isPlaying || state.isAudible else {
            nowPlaying.clearNowPlaying()
            return
        }
        nowPlaying.updateNowPlaying(state: state, tabTitle: tab.title)
    }

    var automaticPeekEnabled = UserDefaults.standard.object(forKey: "rearc.automaticPeek") as? Bool ?? true {
        didSet {
            externalLinkDefaults.set(automaticPeekEnabled, forKey: "rearc.automaticPeek")
            reconfigureLinkPeek()
        }
    }

    func configureLinkPeek(on engine: any WebEngine, tab: Tab? = nil) {
        engine.automaticPeekSourceURL = automaticPeekEnabled && tab?.kind != .today ? tab.map { $0.savedURL ?? $0.url } : nil
        let profileID = tab.map { self.profileID(for: $0) } ?? engine.pagePrompts.profileID ?? store.activeProfileID
        let sourceTabID = tab?.id
        engine.linkPeekHandler = { [weak self] url in
            guard let self else { return }
            self.showPeek(url: url, profileID: profileID, sourceTabID: sourceTabID, origin: self.peekPointerOrigin())
        }
        (engine as? ShiftClickPeekConfigurable)?.shiftClickPeekEnabled = peekOnShiftClick
        configureLittleArcClicks(on: engine, profileID: profileID)
    }

    /// After a Links setting changes: every tab's engine again.
    func reconfigureLinkPeek() {
        for (id, _, engine) in engineHost.allTabEngines() {
            configureLinkPeek(on: engine, tab: store.tab(withID: id))
        }
    }

    // MARK: - Peek

    func showPeek(url: URL, profileID: Profile.ID? = nil, sourceTabID: Tab.ID? = nil, origin: CGPoint? = nil) {
        PerfSignposts.interaction(.peekOpen)
        dismissPeek(animated: false)
        let originProfile = profileID ?? store.activeProfileID
        let (engineID, engine) = engineHost.ephemeralEngine(profileID: originProfile)
        engine.linkPeekHandler = nil
        engine.load(url)
        scheduleTransientWarmup()
        peekClosing = nil
        peekHostWindow = NSApp.keyWindow
        peekSession = PeekSession(
            url: url,
            title: url.host() ?? url.absoluteString,
            engineID: engineID,
            profileID: originProfile,
            sourceTabID: sourceTabID,
            windowID: store.keyWindowID,
            origin: origin
        )
        beginPeekCover(engineID: engineID, engine: engine)
        if let wk = engine as? NavigationCommitReporting {
            wk.onNavigationCommit = { [weak self, weak engine] navURL, title in
                guard let self, var session = self.peekSession, session.engineID == engineID else { return }
                if let navURL { session.url = navURL }
                if let title, !title.isEmpty { session.title = title }
                else if let navURL { session.title = navURL.host() ?? session.title }
                self.peekSession = session
                // A new engine's first document can be an empty about:blank: not the Peek's page.
                if !Self.isEmptyFirstDocument(navURL, standingInFor: url) {
                    self.peekPageNavigated(engineID: engineID, url: navURL, isLoading: engine?.isLoading ?? false)
                }
            }
        }
    }

    /// Closes the Peek and drops its page. `animated` shrinks the card back
    /// to its click (Close, Esc, a click outside); a Peek replaced by another
    /// or moved into a tab just goes.
    func dismissPeek(animated: Bool = true) {
        guard let session = peekSession else { return }
        // The card keeps its surface until the page is gone: the page stops being drawn
        // first, so no frame shows its view without its picture (`PageLeaveHiding`).
        (peekEngine as? PageLeaveHiding)?.hidePageBeforeItLeaves()
        endPeekCover()
        engineHost.removeEphemeral(id: session.engineID, profileID: session.profileID)
        peekSession = nil
        guard animated else { return }
        let closing = PeekClosing(windowID: session.windowID, origin: session.origin)
        peekClosing = closing
        DispatchQueue.main.asyncAfter(deadline: .now() + PeekMotion.closeDuration + 0.05) { [weak self] in
            if self?.peekClosing == closing { self?.peekClosing = nil }
        }
    }

    /// The pointer in the key window, top-left origin: a Peek a click opened grows from it.
    private func peekPointerOrigin() -> CGPoint? {
        guard let window = NSApp.keyWindow, let content = window.contentView else { return nil }
        let point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard content.bounds.contains(point) else { return nil }
        return CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
    }

    /// A new tab of `spaceID` (the active space when nil), its row where Settings › General ›
    /// New tabs open says (`SidebarStore.addNewTab`): the top of Today unless the person chose
    /// another place. `opener` is the tab whose page opened it, when one did. Not selected.
    ///
    /// `joinsGroup`: the tab is the person's own, with an address they typed or picked in
    /// Darni, so next to a tab of a tab group it becomes a member of that group. Never for a
    /// tab made for a page or a program (`addPageOpenedTab`; security NTP-01).
    ///
    /// A tab that is not in view afterwards (it opened behind the page, at the bottom of a
    /// long list) has its row scrolled into view; the selected one is by the list itself.
    /// At the top it is left alone, as before the setting.
    @discardableResult
    func addNewTab(title: String, url: URL, in spaceID: Space.ID? = nil, tabID: Tab.ID = UUID(), opener: Tab.ID? = nil,
                   joinsGroup: Bool = false) -> Tab {
        let tab = store.addNewTab(title: title, url: url, in: spaceID, tabID: tabID, opener: opener, joinsGroup: joinsGroup)
        if newTabPosition != .top {
            sidebarRowReveal = SidebarReveal(id: tab.id, serial: (sidebarRowReveal?.serial ?? 0) + 1)
        }
        return tab
    }

    /// The tab for contents the engine made or asked for on a page's or an extension's behalf:
    /// `window.open` and `target=_blank` (`adoptChromiumTab`), and a link opened in a new tab
    /// by ⌘-click, middle click or the page menu (the engine's link-open request). Its row goes
    /// where new tabs open, by `opener`, and it is never made a member of a tab group: the
    /// engine does not say who opened it, and a page or an extension chose its address
    /// (security NTP-01). Next to a group's tab it goes next to the group's row.
    @discardableResult
    func addPageOpenedTab(title: String, url: URL, in spaceID: Space.ID?, opener: Tab.ID?) -> Tab {
        addNewTab(title: title, url: url, in: spaceID, opener: opener, joinsGroup: false)
    }

    /// Opens `url` in a new tab of the active space and selects it: the person's own new tab
    /// (the command bar's, a row of Darni's they chose to open in a new tab).
    @discardableResult
    func openInNewTab(_ url: URL) -> Tab {
        let tab = addNewTab(title: url.host() ?? "New Tab", url: url, joinsGroup: true)
        joinCommandBarTabGroup(tab.id)
        store.selectTab(tab.id)
        engineHost.engine(for: tab, profileID: profileID(for: tab)).load(url)
        loadSelectedIfNeeded()
        return tab
    }

    /// Arc's expand button and ⌘O: the Peek becomes a tab of the current
    /// space, the page it already shows with its history (nothing reloads).
    func peekOpenInFullTab() {
        guard let session = peekSession else { return }
        let originProfile = session.profileID
        // The Peek's own session, never a container of its profile: a profile's remembered
        // space can be a container's, and the page would reload there (RC-0.1.0-726 W-01).
        store.selectSpace(usingStorageOf: originProfile)
        let sourceSpace = session.sourceTabID.flatMap(store.spaceContaining(tabID:))
            .flatMap { store.space(withID: $0)?.profileID == originProfile ? $0 : nil }
        let tab = adoptPeekAsTab(session, in: sourceSpace, asNewTab: true)
        store.selectTab(tab.id)
        loadSelectedIfNeeded()
    }

    /// The tab the Peek's Open in Split View would join, if it can join one.
    var peekSplitAnchor: Tab.ID? {
        store.peekSplitAnchor(sourceTabID: peekSession?.sourceTabID)
    }

    /// Arc's split button: the Peek becomes a pane beside the tab it was
    /// opened from, with its page as it is, and takes the focus.
    func peekOpenInSplitView() {
        guard let session = peekSession, let anchor = peekSplitAnchor,
              let space = store.spaceContaining(tabID: anchor) else { return }
        let tab = adoptPeekAsTab(session, in: space)
        if let split = store.personsGroupEdit({ store.splitTab(tab.id, with: anchor) }) {
            store.setSplitFocus(splitID: split.id, tabID: tab.id)
        } else {
            store.selectTab(tab.id)
        }
        loadSelectedIfNeeded()
    }

    /// The Peek's page becomes a Today tab with the Peek's id, which is its
    /// engine's shell identity, so the engine moves over as it is. A space in
    /// another container cannot take the page: it loads again there.
    /// `asNewTab`: its row goes where new tabs open, by the tab the Peek was opened from; a
    /// pane for that tab's split is made at the top of Today, as before, and joins the split.
    private func adoptPeekAsTab(_ session: PeekSession, in spaceID: Space.ID?, asNewTab: Bool = false) -> Tab {
        let engine = engineHost.ephemeralEngine(withID: session.engineID, profileID: session.profileID)
        let url = engine?.currentURL ?? session.url
        let title = engine?.pageTitle.flatMap { $0.isEmpty ? nil : $0 } ?? session.title
        endPeekCover()
        peekSession = nil
        peekClosing = nil
        let tab = asNewTab
            ? addNewTab(title: title, url: url, in: spaceID, tabID: session.engineID, opener: session.sourceTabID)
            : store.addTab(kind: .today, title: title, url: url, in: spaceID, tabID: session.engineID)
        if profileID(for: tab) != session.profileID
            || engineHost.promoteEphemeral(id: session.engineID, profileID: session.profileID, to: tab) == nil {
            engineHost.removeEphemeral(id: session.engineID, profileID: session.profileID)
        }
        return tab
    }

    func peekOpenInLittleArc() {
        guard let session = peekSession else { return }
        let url = session.url
        let originProfile = session.profileID
        dismissPeek(animated: false)
        openLittleArc(url: url, profileID: originProfile)
    }

    /// The page the Peek shows now (it may have followed a link since it opened).
    func peekCopyLink() {
        guard let url = peekPageURL else { return }
        copyLink(url)
    }

    /// The Peek over the key browser window, when one shows there: ⇧⌘C and the
    /// other Copy commands copy its page, which is the page in front.
    var keyWindowPeek: (session: PeekSession, engine: (any WebEngine)?)? {
        guard keyLittleArcID == nil, let session = peekSession, showsPeek(in: store.keyWindowID) else { return nil }
        return (session, peekEngine)
    }

    /// The open Peek's page, while there is one.
    var peekEngine: (any WebEngine)? {
        guard let session = peekSession else { return nil }
        return engineHost.ephemeralEngine(withID: session.engineID, profileID: session.profileID)
    }

    /// The address the open Peek shows now: its engine's, which follows a
    /// link clicked in the Peek, else the address it opened with.
    var peekPageURL: URL? {
        peekSession.map { peekEngine?.currentURL ?? $0.url }
    }

    func peekEngineView() -> AnyView? {
        peekEngine?.makeView()
    }

    func clearLittleArcOpenRequests() {
        littleArcOpenRequests = []
    }

    /// Shows a Little Darni window. `inFront` false is for a window a program
    /// made that may not take the keyboard (`presentExtensionLittleArc`): it
    /// opens behind the window in front. SwiftUI's scenes cannot open one that
    /// way; no engine that runs under them has extensions.
    func requestLittleArcWindow(_ id: LittleArcWindow.ID, inFront: Bool = true) {
        if let windowPresenter {
            windowPresenter.presentLittleArcWindow(id, inFront: inFront)
        } else {
            littleArcOpenRequests.append(id)
        }
    }

    // MARK: - Page zoom

    /// The engine of the selected tab (the focused pane in a split).
    var focusedEngine: (any WebEngine)? {
        guard store.selectedEaselRef == nil, let tab = store.selectedTab else { return nil }
        return engineHost.engine(forTabID: tab.id, profileID: profileID(for: tab))
    }

    /// Cmd+= / Cmd+- / Cmd+0 on the key window's page: a private window's,
    /// else the focused tab's.
    func zoom(_ step: PageZoom.Step) {
        guard let engine = keyPrivateWindow?.engine ?? focusedEngine else { return }
        stepZoom(step, on: engine)
    }

    /// One zoom step on `engine`'s page, told to that page's zoom button.
    /// Zoom stays per site: the engine keeps it for the page's host.
    func stepZoom(_ step: PageZoom.Step, on engine: any WebEngine) {
        engine.setZoomFactor(PageZoom.factor(after: step, from: engine.zoomFactor))
        pageZoomSerial += 1
        let change = PageZoomChange(serial: pageZoomSerial, engine: ObjectIdentifier(engine))
        pageZoomChange = change
        // A later zoom keeps the percent up for its own full time.
        DispatchQueue.main.asyncAfter(deadline: .now() + PageZoomIndicator.flashDuration) { [weak self] in
            if self?.pageZoomChange == change { self?.pageZoomChange = nil }
        }
    }

    // MARK: - Little Arc

    func restoreLittleArcWindowsIfNeeded() {
        guard !startupDeferred, !didRestoreLittleArcWindows else { return }
        didRestoreLittleArcWindows = true
        for window in store.littleArcLiveWindows {
            requestLittleArcWindow(window.id)
        }
    }

    /// `incomingLink`: a link from another app. The window is made with no page and a neutral
    /// title, and the link's address is shown and saved once its page commits (`IncomingLinkCommit`).
    @discardableResult
    func openLittleArc(url: URL, title: String? = nil, profileID: Profile.ID? = nil, pageLink: Bool = false,
                       incomingLink: URL? = nil) -> LittleArcWindow {
        PerfSignposts.interaction(.littleArcOpen)
        let originProfile = profileID ?? store.activeProfileID
        let preparedID = engineHost.takePreparedLittleArc(profileID: originProfile)
        let record = store.createLittleArcWindow(id: preparedID ?? UUID(), url: incomingLink == nil ? url : IncomingLinkCommit.noPageYet,
                                                 title: incomingLink == nil ? title : Self.blankLittleArcTitle, profileID: originProfile)
        if let incomingLink {
            incomingLinkAddresses[record.id] = incomingLink
            // Another app chose this page and Darni comes forward for it: its page waits for quiet input.
            littleDarniLinkArrivals[record.id] = LittleDarniLinkArrival(at: KeyRepeatGate.clock())
        }
        scheduleTransientWarmup()
        if pageLink { loadLittleArcIfNeeded(record.id, pageLink: true) }
        requestLittleArcWindow(record.id)
        if !pageLink { loadLittleArcIfNeeded(record.id) }
        if let incomingLink { littleArcEngine(for: record.id).loadIncomingLink(incomingLink) }
        return record
    }

    /// A Little Darni window with no page yet.
    static let blankLittleArcTitle = "Little Darni"

    func littleArcEngine(for id: LittleArcWindow.ID) -> any WebEngine {
        guard let record = store.littleArcWindow(withID: id) else {
            return engineHost.engine(forLittleArc: id, profileID: store.activeProfileID)
        }
        return engineHost.engine(forLittleArc: id, profileID: record.profileID)
    }

    func loadLittleArcIfNeeded(_ id: LittleArcWindow.ID, pageLink: Bool = false) {
        guard let record = store.littleArcWindow(withID: id) else { return }
        let engine = engineHost.engine(forLittleArc: id, profileID: record.profileID)
        engine.linkPeekHandler = nil
        // A window waiting for a link's page never loads its empty page over it (or over the link's error).
        if engine.currentURL != record.url, !incomingLinkWaits(id) {
            if pageLink { engine.loadPageLink(record.url) } else { engine.load(record.url) }
        }
        if let wk = engine as? NavigationCommitReporting {
            wk.onNavigationCommit = { [weak self] url, title in
                self?.handleLittleArcNavigationCommit(windowID: id, url: url, title: title)
            }
        }
    }

    func touchLittleArcIfNeeded(_ id: LittleArcWindow.ID) {
        store.touchLittleArcWindow(id: id)
    }

    func closeLittleArcWindow(_ id: LittleArcWindow.ID) {
        let profileID = store.littleArcWindow(withID: id)?.profileID ?? store.activeProfileID
        store.archiveLittleArcWindow(id: id, reason: .manual)
        engineHost.removeLittleArc(id, profileID: profileID)
        if focusedLittleArcID == id { focusedLittleArcID = nil }
        cancelLittleArcOpenIn(for: id)
        withdrawQuestions(closingLittleArc: id)
        littleDarniKeyboardAsks[id] = nil
        littleDarniLinkArrivals[id] = nil
    }

    /// The live Little Darni window whose page `engine` is, if any (an
    /// extension's request or a closed tab names the engine, not the window).
    func littleArcWindow(showing engine: AnyObject) -> LittleArcWindow? {
        store.littleArcLiveWindows.first { engineHost.existingLittleArcEngine($0.id, profileID: $0.profileID) === engine }
    }

    /// The page of Little Darni window `id` went away without the person: an
    /// extension's `tabs.remove`, or the page's own `window.close()`. The window
    /// has no other tab, so it closes as when the person closes it
    /// (`closeLittleArcWindow`); the notice of windows behind stops counting it
    /// with it. Nothing for a window that is already gone.
    func littleArcPageClosed(_ id: LittleArcWindow.ID) {
        guard store.littleArcWindow(withID: id) != nil else { return }
        closeLittleArcWindow(id)
    }

    func promoteLittleArcWindow(_ id: LittleArcWindow.ID, into spaceID: Space.ID? = nil) {
        let originProfile = store.littleArcWindow(withID: id)?.profileID
            ?? store.archivedLittleArcWindows.first(where: { $0.id == id })?.window.profileID
        // The last focused browser window: Little Arc never becomes it.
        let target = store.keyWindowID
        guard let originProfile, store.promoteLittleArcToTab(id: id, into: spaceID) != nil else { return }
        // The browser window comes forward: otherwise AppKit keys whichever window is next
        // when the Little Arc closes, and a browser window on another space would take over.
        littleArcLeftForTab(id, profileID: originProfile, to: target)
    }

    func promoteFocusedLittleArcToTab() {
        if let id = focusedLittleArcID {
            promoteLittleArcWindow(id)
            return
        }
        if let id = store.littleArcLiveWindows.last?.id {
            promoteLittleArcWindow(id)
        }
    }

    func openInLittleArcFromContext() {
        if peekSession != nil {
            peekOpenInLittleArc()
            return
        }
        guard let tab = store.selectedTab else { return }
        openLittleArc(url: tab.url, title: tab.title, profileID: profileID(for: tab))
    }

    func prepareForQuit() {
        autoArchiveTimer?.invalidate()
        stopTabSleepSystemWatch()
        onePasswordConnectionTimer?.invalidate()
        store.autoArchiveIdleLittleArcWindows(after: littleArcArchiveAfter, keeping: Set([keyLittleArcID].compactMap { $0 }))
        boostLiveDebounceWorkItem?.cancel()
        for (_, draft) in boostEditorDraftByTab {
            _ = store.updateBoostStyleCSS(packageID: draft.packageID, css: draft.draftCSS)
        }
        boostEditorDraftByTab.removeAll()
        easelStore.flushAllCachedDocuments()
        sweepCaptureShareFolders(waiting: true)
        // History.json encodes on its own queue while the sidebar and the
        // downloads save here; all three are on disk when this returns.
        startVisitHistorySave()
        startTabOpenedMarksSave()
        persistence.flush()
        downloads.save()
        historySaveQueue.sync {}
    }

    /// A quit that did not happen (a page's beforeunload kept it, or the
    /// engine refused it): what `prepareForQuit` stopped runs again.
    func resumeAfterCancelledQuit() {
        guard !startupDeferred else { return }
        startAutoArchiveTimer()
        startTabSleepSystemWatch()
    }

    // MARK: - Command bar

    /// Cmd+T: the field takes focus without mutating or replacing the page.
    /// Choosing a page creates its Today tab; Escape has nothing to undo.
    func newTab() {
        // A private window has its own tabs and a plain address field: nothing
        // typed there meets the profile's history, tabs or suggestions.
        if let window = keyPrivateWindow { return newPrivateTab(in: window) }
        PerfSignposts.interaction(.newTab)
        let previous = store.selectedTabID
        openCommandBar(target: nil, text: "")
        commandBarCreatesNewTab = true
        commandBarSplitAnchorID = previous
        commandBarFocusRequest += 1
    }

    /// Cmd+L: open the command bar aimed at the selected tab, its URL filled
    /// in and selected; pressed again it closes the bar (Arc's
    /// `toggleOpenOmnibox:`).
    func focusLocation() {
        // A private window's own address field, never the command bar.
        if let window = keyPrivateWindow {
            focusPrivateAddress(in: window)
            return
        }
        PerfSignposts.interaction(.commandBarOpen, isCommandBarPresented ? "close" : "open")
        if isCommandBarPresented {
            dismissCommandBar()
            return
        }
        if let id = keyLittleArcID, store.littleArcWindow(withID: id) != nil {
            littleArcFocusRequest = id
            return
        }
        guard let selected = store.selectedTab else {
            newTab()
            return
        }
        openCommandBar(target: selected.id, text: WelcomePageAddress.commandBarPrefill(for: selected.url))
    }

    func dismissCommandBar() {
        commandBarCreatesNewTab = false
        commandBarNewTabGroupID = nil
        commandBarTabGroupHighlight = nil
        isCommandBarPresented = false
        commandBarWindowID = nil
        commandBarMenuSnapshot = nil
        cancelCommandBarLive()
        resetCommandBarSiteSearch()
        commandBarTargetID = nil
        commandBarPrefill = nil
        commandBarText = ""
        commandBarHighlightedIndex = 0
        commandBarError = nil
        commandBarURLIntent = nil
        commandBarCopiedLink = nil
        restorePageFocus()
    }

    func moveCommandBarHighlight(by delta: Int) {
        let count = commandBarResults.count
        guard count > 0 else {
            commandBarHighlightedIndex = 0
            return
        }
        let next = commandBarHighlightedIndex + delta
        commandBarHighlightedIndex = min(max(next, 0), count - 1)
    }

    /// Return in the command bar; ⌘↩, ⌥↩ and ⇧↩ pick another destination
    /// for a page result (`CommandBarRoute`). Commands ignore the route.
    /// With Max › Instant Links on, ⇧↩ on a plain search opens its top result.
    func submitCommandBar(route: CommandBarRoute = .current) {
        if route == .littleArc, let query = instantLinksQuery {
            submitInstantLinks(query)
            return
        }
        if commandBarSiteSearch != nil {
            submitCommandBarSiteSearch(route: route)
            return
        }
        if commandBarURLIntent == .peek, submitCopiedLinkPeek() { return }
        if let intent = commandBarURLIntent {
            // A prompt wants an address, or to say there is none: `resolve`, not `commandBarTypedDestination`.
            guard let url = URLEntry.resolve(commandBarText, engine: engineHost.navigationSchemes, provider: searchProvider) else {
                commandBarError = "Enter a valid URL"
                return
            }
            switch intent {
            case .peek:
                showPeek(url: url)
            case .littleArc:
                openLittleArc(url: url)
            }
            dismissCommandBar()
            return
        }

        let results = commandBarResults
        if !results.isEmpty {
            let index = min(max(commandBarHighlightedIndex, 0), results.count - 1)
            let choice = results[index]
            switch choice.kind {
            case .openTab:
                if route != .current, let tabID = choice.tabID, let tab = store.tab(withID: tabID) {
                    routeCommandBar(to: tab.url, route)
                    return
                }
                if let tabID = choice.tabID {
                    store.focusTab(tabID)
                    loadSelectedIfNeeded()
                    dismissCommandBar()
                    return
                }
            case .command:
                if let id = choice.menuCommandID {
                    dismissCommandBar()
                    DispatchQueue.main.async { _ = MainMenuCommandIndex.perform(id) }
                    return
                }
                if let action = choice.commandAction {
                    if action == .peekAtURL || action == .openLittleArcWindow {
                        executeCommand(action, commandID: choice.commandID)
                        return
                    }
                    let error = executeCommand(action, commandID: choice.commandID)
                    if let error {
                        commandBarError = error
                    } else {
                        dismissCommandBar()
                    }
                    return
                }
            case .openURL, .history, .suggestion, .search:
                if let url = choice.destinationURL {
                    routeCommandBar(to: url, route)
                    return
                }
            case .refused:
                // An address Darni does not open, and the row says so: nothing is opened and
                // nothing is sent anywhere (security CB-01). The search for the text is the
                // row below, for the person to move to. The bar stays, for the text to be changed.
                return
            }
        }

        // No rows (nothing typed, or a ">" command nothing matches): the typed text itself,
        // by the rule its row would have had.
        switch commandBarTypedDestination {
        case .address(let url), .search(let url):
            routeCommandBar(to: url, route)
            if route == .current { loadSelectedIfNeeded() }
        case .refused:
            // Never a search (security CB-01). The bar stays, for the text to be changed.
            return
        case .nothing:
            dismissCommandBar()
        }
    }

    /// Opens a Chromium-owned page (settings, version, history, downloads,
    /// passwords, extensions) instead of a shell reimplementation, reusing a
    /// tab already showing that WebUI host. Pages the engine does not admit
    /// (no `webui_daily_pages` for the daily-use hosts) do nothing.
    func openBrowserPage(_ page: BrowserInternalPage) {
        guard page.isAvailable(engine: engineHost.navigationSchemes) else { return }
        let shown: Tab
        if let existing = store.displayTabs().first(where: { page.isShown(by: $0.url) }) {
            store.updateTab(existing.id, title: page.title, url: page.url)
            store.focusTab(existing.id)
            shown = existing
        } else {
            shown = addNewTab(title: page.title, url: page.url)
            store.selectTab(shown.id)
        }
        // About to clear the data of the profile the page opens in: Darni forgets what it keeps of
        // its own now (the engine doesn't say when, what or whether the page clears; security CL-01).
        if page == .clearBrowsingData {
            forgetClearedBrowsingData(.profile(profileID(for: shown)))
        }
        loadSelectedIfNeeded()
    }

    func viewSelectedPageSource() {
        guard let current = store.selectedTab,
              let url = NavigationURLPolicy.viewSourceURL(for: current.url, engine: engineHost.navigationSchemes)
        else { return }
        let tab = addNewTab(title: "Source: \(current.title)", url: url)
        store.selectTab(tab.id)
        loadSelectedIfNeeded()
    }

    func navigateCommandBar(to url: URL) {
        guard NavigationURLPolicy.allows(url, engine: engineHost.navigationSchemes) else {
            commandBarError = "That URL scheme is not allowed"
            return
        }
        if commandBarCreatesNewTab {
            openInNewTab(url)
            return
        }
        let targetID = commandBarTargetID ?? store.selectedTabID
        if let targetID, let existing = store.tab(withID: targetID) {
            if existing.kind == .favorite {
                let tab = addNewTab(title: url.host() ?? commandBarText, url: url, joinsGroup: true)
                store.selectTab(tab.id)
                engineHost.engine(for: tab, profileID: profileID(for: tab)).load(url)
            } else {
                store.updateTab(targetID, title: url.host() ?? existing.title, url: url)
                store.selectTab(targetID)
                if let tab = store.tab(withID: targetID) {
                    engineHost.engine(for: tab, profileID: profileID(for: tab)).load(url)
                }
            }
        }
    }

    /// The open bar turns to a mode where what is typed opens somewhere else
    /// (a Peek, a Little Darni window), with an empty field.
    func beginURLIntent(_ intent: CommandBarURLIntent) {
        commandBarURLIntent = intent
        commandBarText = ""
        commandBarHighlightedIndex = 0
        commandBarError = nil
    }

    func openCommandBar(target: Tab.ID?, text: String) {
        commandBarMenuSnapshot = nil
        commandBarCreatesNewTab = false
        commandBarNewTabGroupID = nil
        commandBarTabGroupHighlight = nil
        resetCommandBarSiteSearch()
        commandBarSplitAnchorID = nil
        commandBarTargetID = target
        // ⌘T over Peek at URL… is a plain bar again.
        commandBarURLIntent = nil
        commandBarCopiedLink = nil
        commandBarPrefill = text.isEmpty ? nil : text
        commandBarText = text
        commandBarHighlightedIndex = 0
        commandBarError = nil
        commandBarWindowID = store.keyWindowID
        isCommandBarPresented = true
        commandBarServices.commandBarWillOpen(profileID: activeSearchProfileID)
        // ⌘L's URL asks at once: its first frame already waits for the bar.
        refreshCommandBarLive(immediately: true)
        // The first keystroke then finds the menu read and the indexes built.
        commandBarAfterCommit.schedule { [weak self] in self?.prepareCommandBarIndexes() }
    }

    /// Reads the menu snapshot and builds the tab, command and menu indexes.
    func prepareCommandBarIndexes() {
        guard isCommandBarPresented else { return }
        _ = commandBarTabIndex
        _ = commandBarMenuIndex(registered: commandBarCommandIndex.catalog)
    }

    // MARK: - Command bar live results

    /// Every edit starts new lookups and cancels the last; only web input
    /// in an open bar asks (not commands, site-search pills or URL prompts).
    /// A keystroke's lookups start after its frame is committed: Chromium
    /// runs its synchronous omnibox providers inside the calls, on the main
    /// thread. Keys typed within one frame ask only for the newest text.
    func refreshCommandBarLive(immediately: Bool = false) {
        let text = commandBarText
        // A site search asks only when it is the default engine, whose own
        // suggestions the normal bar asks for anyway.
        let asks = commandBarSiteSearch.map { $0.suggestTemplate != nil } ?? true
        guard isCommandBarPresented, asks, commandBarURLIntent == nil, !text.hasPrefix(">"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cancelCommandBarLive()
            return
        }
        if let live = commandBarLive, !live.applies(to: text) {
            commandBarLiveCarry = live
            commandBarLive = nil
        }
        let generation = commandBarGate.begin(text)
        let waiting = pendingCommandBarQuery != nil
        pendingCommandBarQuery = (text, generation)
        if immediately {
            startPendingCommandBarQuery()
        } else if !waiting {
            commandBarAfterCommit.schedule { [weak self] in self?.startPendingCommandBarQuery() }
        }
    }

    /// Starts the engine lookups for the newest text, if it is still current.
    func startPendingCommandBarQuery() {
        guard let (text, generation) = pendingCommandBarQuery else { return }
        pendingCommandBarQuery = nil
        guard commandBarGate.isCurrent(generation) else { return }
        commandBarServices.query(text, profileID: store.activeProfileID, isPrivate: false,
                                 suggestionsFrom: commandBarSuggestionEngine) { [weak self] live in
            guard let self, self.commandBarGate.isCurrent(generation) else { return }
            self.commandBarLive = live
        }
    }

    /// The search engine the command bar asks for suggestions as the person types: the active
    /// profile's, while that profile's "Search suggestions" switch is on. Nil otherwise, and
    /// then nothing typed leaves the Mac before Return. A container follows its parent, as
    /// its search engine does. The bar never opens for a private window.
    var commandBarSuggestionEngine: SearchProvider? {
        guard !searchSuggestionsHeld, searchSuggestionsPreference.isOn(for: activeSearchProfileID) else { return nil }
        _ = searchProviderRevision
        return commandBarServices.suggestionEngine(for: activeSearchProfileID)
    }

    /// Settings › Profiles' "Search suggestions" switch of a profile (its parent's, for a container).
    func asksForSearchSuggestions(in profileID: Profile.ID) -> Bool {
        searchSuggestionsPreference.isOn(for: settingsProfileID(for: profileID))
    }

    func setAsksForSearchSuggestions(_ isOn: Bool, in profileID: Profile.ID) {
        searchSuggestionsPreference.set(isOn, for: settingsProfileID(for: profileID))
        // An open bar follows the switch at once.
        if isCommandBarPresented { refreshCommandBarLive() }
    }

    func cancelCommandBarLive() {
        commandBarGate.cancel()
        pendingCommandBarQuery = nil
        commandBarServices.cancel()
        commandBarLive = nil
        commandBarLiveCarry = nil
    }

    /// The WebKit search preference (provider and suggestions); nil on
    /// Chromium, whose default search is each profile's own (`searchEngineSettings`).
    var webKitSearchPreference: SearchProviderPreference? {
        get {
            _ = searchProviderRevision
            return (commandBarServices as? WebKitCommandBarServices)?.preference
        }
        set {
            guard let newValue, let services = commandBarServices as? WebKitCommandBarServices else { return }
            services.preference = newValue
        }
    }

    private func observeSearchProvider() {
        commandBarServices.onSearchProviderChange = { [weak self] in self?.searchProviderRevision += 1 }
        searchProviderRevision += 1
    }

    /// Copy URL / Remove from History / Set Shortcut… on a command-bar row.
    func performCommandBarRowAction(_ action: CommandBarRowAction, on result: CommandBarSearch.Result) {
        switch action {
        case .copyURL:
            if let url = result.destinationURL { copyLink(url) }
        case .deleteFromHistory:
            if let url = result.destinationURL { deleteFromHistory(url) }
        case .setShortcut:
            guard let id = result.shortcutID else { return }
            showShortcutSettings(for: id)
        }
    }

    /// Settings › Shortcuts with its search set to `bindingID`'s name, so
    /// that one row is listed, ready to record keys.
    func showShortcutSettings(for bindingID: String) {
        guard let binding = ArcShortcuts.binding(id: bindingID) else { return }
        dismissCommandBar()
        shortcutsPaneQuery = binding.title
        showSettings(.shortcuts)
    }

    /// Removes a page from the shell's visit store and from the engine's
    /// history (Chromium HistoryService), then asks again for the typed text.
    func deleteFromHistory(_ url: URL) {
        removeFromVisitHistory(url)
        if var live = commandBarLive, let history = live.history {
            let key = VisitHistory.key(for: url)
            live.history = history.filter { VisitHistory.key(for: $0.url) != key }
            commandBarLive = live
        }
        let profileID = store.activeProfileID
        _ = commandBarServices.deleteFromHistory(url, profileID: profileID) { [weak self] deleted in
            guard let self else { return }
            self.refreshCommandBarLive()
            // A third way history goes (security D-1): a site whose last visit this was
            // loses its dark mode choice, as after Clear Browsing Data.
            if deleted { self.checkWebsiteDarkModeSitesAgainstHistory(profile: profileID) }
        }
    }

    /// Shift+Delete on the highlighted row: remove it from history.
    @discardableResult
    func deleteHighlightedCommandBarHistoryRow() -> Bool {
        let results = commandBarResults
        guard results.indices.contains(commandBarHighlightedIndex) else { return false }
        let result = results[commandBarHighlightedIndex]
        guard CommandBarSearch.rowActions(for: result).contains(.deleteFromHistory) else { return false }
        performCommandBarRowAction(.deleteFromHistory, on: result)
        return true
    }

    func reopenClosedTab() {
        // Tabs closed together (a selection's ⌘W) come back together.
        let reopened = store.reopenMostRecentClosedBatch()
        guard !reopened.isEmpty else { return }
        for tab in reopened {
            // A reopened split brings back every pane; panes already open keep their pages.
            for pane in store.splitContaining(tabID: tab.id)?.split.tabs ?? [tab]
            where pane.id == tab.id || engineHost.engine(forTabID: pane.id, profileID: profileID(for: pane)) == nil {
                engineHost.engine(for: pane, profileID: profileID(for: pane)).load(pane.url)
            }
        }
        loadSelectedIfNeeded()
    }

    /// Runs a palette command. Returns an error message when the action could not complete.
    @discardableResult
    func executeCommand(_ action: AppCommandAction, commandID: String?) -> String? {
        if let commandID {
            store.bumpCommandUsage(commandID)
        }
        switch action {
        case .newTab:
            let tab = addNewTab(title: "New Tab", url: URL(string: "about:blank")!, joinsGroup: true)
            store.selectTab(tab.id)
            loadSelectedIfNeeded()
        case .closeTab:
            guard store.selectedTabID != nil else { return "No tab selected" }
            closeSelectedTab()
        case .reopenClosedTab:
            guard store.closedTabStack.canReopen else { return "No closed tabs to reopen" }
            reopenClosedTab()
        case .pinTab:
            if let id = store.selectedTabID, store.tabGroupID(holding: id) != nil {
                // Out of its group: asks first when it is the group's last tab.
                togglePin(id)
                return nil
            }
            guard let id = store.selectedTabID, store.pinTab(id) else { return "Cannot pin this tab" }
            tidyTitleIfNeeded(id)
            loadSelectedIfNeeded()
        case .unpinTab:
            guard let id = store.selectedTabID, store.unpinTab(id) else { return "Cannot unpin this tab" }
            loadSelectedIfNeeded()
        case .moveTabToSpace(let spaceID):
            guard let id = store.selectedTabID else { return "Cannot move this tab" }
            // Into or out of a container: another session, so it asks first.
            if store.crossesProfile([id], toSpace: spaceID) {
                requestProfileMove([id], toSpace: spaceID)
                return nil
            }
            if store.tabGroupID(holding: id) != nil {
                moveEntry(id, toSpace: spaceID)
                return nil
            }
            guard store.moveTab(id, toSpace: spaceID) else { return "Cannot move this tab" }
            loadSelectedIfNeeded()
        case .switchToSpace(let spaceID):
            selectSpace(spaceID)
        case .switchToProfile(let profileID):
            selectProfile(profileID)
        case .moveSpaceToProfile(let profileID):
            requestSpaceProfileChange(store.activeSpaceID, to: profileID)
        case .createProfile:
            beginProfileCreation()
        case .renameActiveProfile:
            pendingProfileRenameID = store.activeProfileID
            pendingProfileRenameName = store.activeProfile.name
        case .createSpace:
            beginSpaceCreation()
        case .toggleSidebar:
            toggleSidebar()
        case .toggleMiniSidebar:
            toggleMiniSidebar()
        case .addSplitRight:
            addSplitView(orientation: .horizontal)
        case .addSplitBottom:
            addSplitView(orientation: .vertical)
        case .separateFromSplit:
            guard let tab = store.selectedTab else { return "No tab selected" }
            guard store.splitContaining(tabID: tab.id) != nil else { return "Tab is not in a split" }
            unsplitTabIfInSplit(tab.id)
        case .moveSplitPane(let offset):
            guard moveFocusedSplitPane(by: offset) else { return "The pane cannot move that way" }
        case .nextTab:
            selectNextTab()
        case .previousTab:
            selectPreviousTab()
        case .peekAtURL:
            beginPeekAtURL()
        case .openLittleArcWindow:
            beginURLIntent(.littleArc)
        case .openInLittleArc:
            openInLittleArcFromContext()
        case .promoteLittleArcToTab:
            promoteFocusedLittleArcToTab()
        case .muteTab:
            guard let id = store.selectedTabID else { return "No tab selected" }
            muteTab(id)
        case .unmuteAllTabs:
            engineHost.unmuteAllTabs()
            tabMuteModel.clearAllUserMutes()
        case .pauseAllMedia:
            engineHost.pauseAllMedia()
        case .snoozeAutoPiPForSite:
            guard let host = store.selectedTab?.url.host() else { return "No site selected" }
            store.snoozeAutoPiP(forHost: host)
        case .togglePictureInPicture:
            dismissCommandBar()
            togglePictureInPicture()
        case .printPage:
            dismissCommandBar()
            printPage()
        case .exportPageAsPDF:
            dismissCommandBar()
            exportPageAsPDF()
        case .newBoostForSite:
            guard let tab = store.selectedTab else { return "No tab selected" }
            let host = tab.url.host() ?? "site"
            guard let created = store.createBoostForCurrentSite(
                name: "Boost for \(host)",
                css: BoostStarterCSS.text,
                pageURL: tab.url
            ) else {
                return "Cannot create boost for this page"
            }
            syncAllTabBoosts()
            openBoostEditor(packageID: created.manifest.id, startPicker: true)
        case .editBoost(let packageID):
            editBoost(packageID)
        case .newLegacyBoost:
            return newLegacyBoost()
        case .importBoosts:
            BoostFilePanels.importBoosts(model: self)
        case .importBookmarksFile:
            importBookmarksFile()
        case .importFromBrowser:
            showBrowserImport()
        case .showSettings(let pane):
            showSettings(pane)
        case .reinstallExtensions:
            startPendingExtensionReinstall()
        case .pickElementToEdit:
            if boostEditorDraft != nil {
                startBoostPicker()
            } else if let tab = store.selectedTab {
                let matches = store.boostsMatchingPage(tab.url)
                if let pkg = matches.first?.0 {
                    openBoostEditor(packageID: pkg.manifest.id, startPicker: true)
                }
            }
        case .manageBoosts:
            isBoostLibraryPresented = true
        case .setAsDefaultBrowser:
            setAsDefaultBrowser()
        case .setExternalLinkDestination(let destination):
            externalLinkDestination = destination
        case .showSiteControlCenter:
            dismissCommandBar()
            showSiteControlCenter()
        case .showAirTrafficControl:
            dismissCommandBar()
            showAirTrafficControl()
        case .toggleBoost(let packageID):
            let library = store.boostLibrary()
            guard let install = library.installation(for: packageID) else {
                return "Boost not found"
            }
            store.setBoostInstallationEnabled(packageID: packageID, enabled: !install.enabled)
            syncAllTabBoosts()
        case .newEasel:
            _ = createEasel()
        case .newNote:
            _ = createEasel(title: "Note", note: true)
        case .capturePage:
            Task { await performCapture(scope: .fullPage) }
        case .captureVisibleArea:
            Task { await performCapture(scope: .visible) }
        case .captureAreaOrElement:
            return beginPageCapture()
        case .capturePortrait:
            Task { await capturePortrait() }
        case .openCapturesGallery:
            openLibrary(.media)
        case .openLibrary(let section):
            openLibrary(section)
        case .openBrowserPage(let page):
            guard page.isAvailable(engine: engineHost.navigationSchemes) else {
                return engineHost.navigationSchemes.contains(.trustedWebUI)
                    ? "\(page.title) needs a newer Chromium engine"
                    : "\(page.title) needs the Chromium engine"
            }
            openBrowserPage(page)
        case .viewPageSource:
            guard let tab = store.selectedTab,
                  NavigationURLPolicy.viewSourceURL(for: tab.url, engine: engineHost.navigationSchemes) != nil else {
                return "Page source is not available for this tab"
            }
            viewSelectedPageSource()
        case .goBack:
            goBack()
        case .goForward:
            goForward()
        case .reloadPage:
            reload()
        case .reloadIgnoringCache:
            reload(ignoringCache: true)
        case .stopLoading:
            stopLoading()
        case .copyURL:
            copyURL()
        case .copyURLAsMarkdown:
            copyURL(format: .markdown)
        case .copyAsQuote:
            copyURL(format: .quote)
        case .flipSplitOrientation:
            flipSplitOrientation()
        case .expandSplitPane:
            toggleExpandedSplitPane()
        case .expandPinnedSection:
            setPinnedSectionCollapsed(false)
        case .collapsePinnedSection:
            setPinnedSectionCollapsed(true)
        case .nextSpace:
            cycleSpace(forward: true)
        case .previousSpace:
            cycleSpace(forward: false)
        case .renameSpace:
            beginRename(.space(store.activeSpaceID))
        case .editSpaceTheme:
            spaceEditorID = store.activeSpaceID
        case .setSpaceAppearance(let appearance):
            setSpaceAppearance(appearance)
        case .archiveSpace:
            if let blocker = store.archiveBlocker(forSpace: store.activeSpaceID) { return Self.archiveRefusal(blocker) }
            archiveSpace(store.activeSpaceID)
        case .deleteSpace:
            guard canDeleteSpaces else { return "The last space cannot be deleted" }
            pendingDeletion = .space(store.activeSpaceID)
        case .newFolder:
            newFolder()
        case .expandAllFolders:
            store.setAllFoldersExpanded(true)
        case .collapseAllFolders:
            store.setAllFoldersExpanded(false)
        case .addToFavorites:
            guard let id = store.selectedTabID, store.kind(of: id) != .favorite else { return "Cannot add this tab to Favorites" }
            addToFavorites(id)
        case .removeFromFavorites:
            guard let id = store.selectedTabID, store.kind(of: id) == .favorite else { return "Not a favorite" }
            removeFavorite(id)
        case .renameTab:
            guard let id = store.selectedTabID else { return "No tab selected" }
            beginRename(.tab(id))
        case .duplicateTab:
            duplicateTab()
        case .archiveTab:
            if let id = store.selectedTabID, store.tabGroupID(holding: id) != nil {
                archiveTab(id)
                return nil
            }
            guard let id = store.selectedTabID, store.archiveTab(id) != nil else { return "Cannot archive this tab" }
            releaseEngine(for: id)
            loadSelectedIfNeeded()
        case .keepFromAutoArchive, .allowAutoArchive:
            // The selected tab, not a sidebar selection: the row names one tab.
            guard let id = store.selectedTabID, let choice = store.autoArchiveKeepChoice(for: [id]),
                  choice.keeps == (action == .keepFromAutoArchive) else {
                return action == .keepFromAutoArchive ? "Only a Today tab can be kept from Auto-Archive" : "This tab is not kept from Auto-Archive"
            }
            store.setKeptFromAutoArchive(choice.keeps, for: choice.tabIDs)
        case .viewArchive:
            isArchivePresented = true
        case .resetTabToOriginalURL:
            resetTabToSavedURL()
        case .resetPinnedTabsInSpace:
            resetPinnedTabs()
        case .updatePinnedURL:
            updateSavedURLToCurrent()
        case .clearUnpinnedTabs:
            clearTodayTabs()
        case .tidyTabs:
            guard tidyTabs() else { return "No tabs to tidy" }
        case .findInPage:
            guard findTargetEngine != nil else { return "No page to search" }
            dismissCommandBar()
            showFindBar()
        case .showDownloads:
            dismissCommandBar()
            downloads.isTrayPresented = true
        case .clearCommandBarHistory:
            clearVisitHistory()
        }
        return nil
    }
}
