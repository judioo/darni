import Combine
import SidebarModel
import SwiftUI

/// Connection security shown by the sidebar URL field (Arc command-bar
/// placeholder lock icons). Chromium reports it through `security_state`
/// events; WebKit derives it from the URL scheme and `hasOnlySecureContent`.
enum WebSecurityState: Equatable {
    case secure
    /// http, or https with mixed content.
    case insecure
    /// Safe Browsing or certificate trouble (Chromium only).
    case dangerous
    /// Not a network page (about:, data:, file:, WebUI).
    case none
    case unknown

    /// Engine security_state level: 0 secure, 1 insecure, 2 dangerous, 3 none, 4 unknown.
    init(chromiumLevel level: UInt32) {
        switch level {
        case 0: self = .secure
        case 1: self = .insecure
        case 2: self = .dangerous
        case 3: self = .none
        default: self = .unknown
        }
    }

    static func webKit(url: URL?, hasOnlySecureContent: Bool) -> WebSecurityState {
        switch url?.scheme?.lowercased() {
        case nil: return .unknown
        case "https": return hasOnlySecureContent ? .secure : .insecure
        case "http": return .insecure
        default: return .none
        }
    }
}

/// Abstraction over the web content engine: `WKEngine` (WKWebView, the
/// default `swift run` path) or `ChromiumEngine` (the engine C ABI, in the
/// `REARC_CHROMIUM` bundle). `EngineHost` picks one at runtime.
///
/// One engine instance exists per tab, so navigation state survives tab
/// switches. Navigation state is observable on both engines so the sidebar's
/// back/forward/reload controls follow it.
protocol WebEngine: AnyObject {
    var currentURL: URL? { get }
    var pageTitle: String? { get }
    var isLoading: Bool { get }
    /// Main-frame load progress 0…1 while loading (Chromium `load_progress`,
    /// WebKit `estimatedProgress`).
    var loadProgress: Double { get }
    /// The page's renderer is gone (Chromium `is_crashed`, WebKit web content
    /// process terminated). The tab stays; Reload brings the page back.
    var isCrashed: Bool { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    var securityState: WebSecurityState { get }
    /// Site icon image bytes (Chromium: PNG from `ReArcFaviconGet`; WebKit:
    /// the page's `<link rel=icon>` or /favicon.ico). Nil until one arrives.
    var faviconData: Data? { get }
    /// The page's colour for the card toolbar and a split pane's row (its
    /// theme colour, else its top edge); nil keeps the toolbar's own look.
    /// Changes only when the colour does.
    var pageColor: PageColor? { get }

    /// Latest media snapshot from the in-page probe.
    var mediaState: WebMediaState { get }
    /// Poll-free media updates (MutationObserver + media element events).
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { get }

    /// Shift-click on in-page links posts the anchor href (nil disables delivery).
    var linkPeekHandler: ((URL) -> Void)? { get set }
    var automaticPeekSourceURL: URL? { get set }

    func load(_ url: URL)
    /// A load this engine was asked for (`load`, `loadPageLink`) that has not committed or ended
    /// yet. It is newer than the tab's stored page, so showing the tab never replaces it
    /// (`BrowserViewModel.loadStoredPageIfNeeded`).
    var hasPendingLoad: Bool { get }
    /// A page-sourced context-menu navigation, never a typed visit.
    func loadPageLink(_ url: URL)
    /// A link from another app, in the tab or Little Darni window made for it. Its address is not
    /// shown until its page commits (security, 2026-12-05: it is neither the person's choice nor a
    /// page seen to answer): the engine's address stays the empty page's meanwhile, and a load that
    /// ends with no page leaves it so (`IncomingLinkCommit`).
    func loadIncomingLink(_ url: URL)
    /// The page committed last is the engine's error page for an address that failed (Chromium
    /// commits one at that address). A link from another app saves no address from it.
    var showsErrorPage: Bool { get }
    /// `ignoringCache` is the hard reload (Shift+Cmd+R).
    func reload(ignoringCache: Bool)
    func stopLoading()
    func goBack()
    func goForward()

    func setMuted(_ muted: Bool)
    func togglePlayPause()
    func skipToNextTrack()
    func skipToPreviousTrack()
    func pauseAllMedia()
    /// Puts the page's playing video in Picture in Picture (true) or brings
    /// it back (false). Chromium (ABI 1.30) uses its media session and its own
    /// floating window; WKWebView the standard PiP API, which may want a
    /// recent user gesture (WK-LIMIT).
    func setPictureInPicture(_ active: Bool)

    /// Browser page zoom, 1.0 = 100% (`PageZoom.range`).
    var zoomFactor: Double { get }
    /// Requests a zoom factor; `zoomFactor` follows when the engine applies it.
    func setZoomFactor(_ factor: Double)

    /// The SwiftUI view rendering this engine's web content, with its page prompts over it.
    func makeView() -> AnyView

    /// JavaScript dialogs, file choosers, permission and password prompts and
    /// the page menu this page raised (shown over this page only).
    var pagePrompts: PagePromptCenter { get }

    /// Replace installed boost scripts/CSS plan for this tab's web view.
    func installBoosts(_ entries: [BoostRuntimeEntry])
    /// Re-apply boost CSS on the open document (SPA / pageshow path).
    func refreshBoostsOnPage()
    /// The engine's site names have just arrived: a boost plan given up on
    /// before is tried again with the next `installBoosts`.
    func boostSiteNamesArrived()

    /// Page screenshot for capture (visible viewport or full scrollable page).
    func captureSnapshot(scope: CaptureScope) async throws -> Data
}

extension WebEngine {
    /// Engines with no plan to try again (WebKit, test engines).
    func boostSiteNamesArrived() {}
    /// Engines that do not track it (test engines): none pending.
    var hasPendingLoad: Bool { false }
    func loadPageLink(_ url: URL) { load(url) }
    /// Test engines: a plain load (both real engines keep the address back).
    func loadIncomingLink(_ url: URL) { load(url) }
    var showsErrorPage: Bool { false }
    func reload() { reload(ignoringCache: false) }

    /// Loading or crashed, for the sidebar row and the content bar.
    var activity: TabActivity {
        TabActivity(
            isLoading: isLoading,
            progress: loadProgress,
            isCrashed: isCrashed,
            isDiscarded: (self as? TabDiscarding)?.isDiscarded ?? false
        )
    }
    func pictureInPicture() { setPictureInPicture(true) }
}

/// Engines that close a page through its beforeunload handler ("Leave
/// site?") before the shell drops the tab.
protocol PageClosing: AnyObject {
    /// Starts a normal close. False when the engine cannot (the shell then
    /// closes right away); otherwise `completion` runs once: true when the
    /// page closed, false when it stays.
    ///
    /// `askingThePerson` false is the automatic unload's close of a hidden
    /// page (`BrowserViewModel.unloadThroughItsPage`): nobody is at the page,
    /// so a page that would ask "Leave site?" is answered Stay at once, with
    /// nothing shown, and stays. An engine that has such a close waiting on
    /// its page answers false to another one.
    func requestPageClose(askingThePerson: Bool, _ completion: @escaping (Bool) -> Void) -> Bool
}

extension PageClosing {
    /// The person's close: "Leave site?" is theirs to answer.
    func requestPageClose(_ completion: @escaping (Bool) -> Void) -> Bool {
        requestPageClose(askingThePerson: true, completion)
    }
}

/// Engines whose zoom can change outside the shell (Chromium shares zoom per
/// host within a profile) re-read it when their tab is selected.
protocol PageZoomRefreshing: AnyObject {
    @discardableResult
    func refreshZoomFactor() -> Double?
}

/// Opens and closes Little Arc and private windows on behalf of the view
/// model when the app runs without SwiftUI scenes (the Chromium path owns its
/// NSWindows).
protocol BrowserWindowPresenting: AnyObject {
    /// `inFront`: key and frontmost. Otherwise the window opens behind the
    /// one in front and takes neither the keyboard nor the app forward; one
    /// that is open already stays where it is (`LittleArcWindowOrdering`).
    func presentLittleArcWindow(_ id: LittleArcWindow.ID, inFront: Bool)
    func dismissLittleArcWindow(_ id: LittleArcWindow.ID)
    func presentPrivateWindow(_ window: PrivateWindowModel)
    /// A tab's DevTools in their own window (popped out from the docked pane).
    func presentDevToolsWindow(for tabID: Tab.ID)
    func dismissDevToolsWindow(for tabID: Tab.ID)
    /// Brings a browser window forward and makes it key (Little Arc's Open in
    /// <Space> lands in the last focused browser window, not whichever comes next).
    func focusBrowserWindow(_ id: SidebarWindowID)
    /// File › New Window: another browser window, key, on the key window's space.
    func presentBrowserWindow()
    /// Closes a browser window as File › Close Window does: ⌘W in a window with nothing
    /// selected. Nil: the key browser window, or the only one.
    func closeBrowserWindow(_ id: SidebarWindowID?)
    /// A page asks "Leave site?": windows a quit hid come back to show it.
    func revealForPagePrompt()
    /// The app's window in front of its others, as the presenter orders them. Nil: this
    /// presenter cannot say (SwiftUI's scenes).
    func frontWindow() -> FrontWindow?
    /// The NSWindow of Little Darni window `id`, while it is open.
    func window(forLittleArc id: LittleArcWindow.ID) -> NSWindow?
}

/// The app's frontmost ordinary window (`BrowserWindowPresenting.frontWindow`): what a
/// question another app asked goes by (`BrowserViewModel.heldLinksAsked`).
enum FrontWindow: Equatable {
    case browser(SidebarWindowID)
    case littleArc(LittleArcWindow.ID)
    /// Another window (Settings, a private window, the Task Manager), or none on screen.
    case other
}

extension BrowserWindowPresenting {
    func frontWindow() -> FrontWindow? { nil }
    func window(forLittleArc id: LittleArcWindow.ID) -> NSWindow? { nil }
    func presentDevToolsWindow(for tabID: Tab.ID) {}
    func dismissDevToolsWindow(for tabID: Tab.ID) {}
    func focusBrowserWindow(_ id: SidebarWindowID) {}
    func presentBrowserWindow() {}
    func closeBrowserWindow(_ id: SidebarWindowID?) {}
    func revealForPagePrompt() {}
}

/// What an unload request did.
enum DiscardOutcome: Equatable {
    case discarded
    /// The page is visible, loading, playing or guarded; it can be tried again later.
    case refusedForNow
    /// The engine cannot discard this page (no `tab_discard`, no tab).
    case unsupported
}

/// Engines that can unload a hidden page and keep its tab, history and
/// scripts (Chromium `tab_discard`, ABI 1.25). The page reloads when it is
/// shown again. WebKit has no such call: the shell drops its engine instead.
protocol TabDiscarding: AnyObject {
    var isDiscarded: Bool { get }
    func discard() -> DiscardOutcome
}

/// What became of a discard that asked the page first.
enum AskedDiscardOutcome: Equatable {
    /// Discarded in place: the tab keeps its back and forward history.
    case discarded
    /// The page has unsaved input and asked to stay (or gave no answer in time): it stays loaded.
    case askedToStay
    /// The tab changed meanwhile (shown, loading, another page, closing): the next check decides.
    case changed
}

/// Engines that can discard a hidden page that has a handler for leaving it,
/// after asking it (Chromium `tab_discard_asking`, ABI 1.84). A page that
/// would ask "Leave site?" is answered Stay by the engine, with nothing shown,
/// and stays. The automatic unload uses it for a page `discard()` keeps
/// refusing, so the tab keeps its back and forward history; without it the
/// page is asked to close (`PageClosing`) and its history goes.
protocol TabDiscardAsking: AnyObject {
    /// This engine has the call for this tab now.
    var canDiscardAskingPage: Bool { get }
    /// Starts it. False when the engine refused at once (nothing follows);
    /// otherwise `completion` runs once, on a later turn of the main queue.
    func discardAskingPage(_ completion: @escaping (AskedDiscardOutcome) -> Void) -> Bool
}

/// What a freeze request did.
enum FreezeOutcome: Equatable {
    /// The engine holds the request: the page is frozen, or will be when the
    /// engine's own rules allow (Chromium waits five minutes after a tab was
    /// last on screen or heard; for the person's Sleep, `freezeNow`, only
    /// after it was heard).
    case requested
    /// The page is visible, playing, shared, loading, or has something open; it can be asked again later.
    case refusedForNow
    /// The engine cannot freeze this page (no `tab_freeze`, no tab).
    case unsupported
}

/// Engines that can freeze a hidden page: it stays in memory, runs no script
/// and no timer, and goes on at once when the tab is shown, with nothing
/// loaded again (Chromium `tab_freeze`, ABI 1.71). The engine ends the request
/// itself when the tab is shown or used. WebKit has no such call: its pages
/// run until they are unloaded.
protocol TabFreezing: AnyObject {
    /// The engine holds a freeze request for the page.
    var isFreezeRequested: Bool { get }
    /// Tab sleep's rule: the engine freezes the page when its own rules allow.
    func freeze() -> FreezeOutcome
    /// The person's Sleep: the same request, and the page stops at once
    /// instead of after the engine's wait since the tab was last on screen
    /// (Chromium `tab_freeze_now`, ABI 1.74). Everything else that keeps a
    /// page awake still does, and the request ends as `freeze`'s does.
    func freezeNow() -> FreezeOutcome
    /// Ends the request: the page runs again. Nothing is loaded.
    func unfreeze()
    /// Whether the page's renderer reports it frozen; nil when the engine cannot say.
    var isPageFrozen: Bool? { get }
}

extension TabFreezing {
    var isPageFrozen: Bool? { nil }
    /// An engine with no faster path asks as the rule does.
    func freezeNow() -> FreezeOutcome { freeze() }
}

/// Engines whose pages can ask for fullscreen through the shell window
/// (Chromium `html_fullscreen`, ABI 1.27; WKWebView runs its own fullscreen window).
protocol PageFullscreenControlling: AnyObject {
    var isPageFullscreen: Bool { get }
    /// The host left fullscreen: ask the page to leave too.
    func exitPageFullscreen()
}
