#if REARC_CHROMIUM
import AppKit
import Combine
import ReArcEngine
import SidebarModel
import SwiftUI

enum ChromiumEngineError: LocalizedError {
    case noTab
    case rejected(String, ReArcStatus)
    case failed(String, ReArcStatus)
    case staleContent

    var errorDescription: String? {
        switch self {
        // For logs. A failed capture tells the person `captureFailure`'s words, not these.
        case .noTab: return "The page is not available"
        case .rejected(let operation, let status): return "The engine refused \(operation): \(status.rearcName)"
        case .failed(let operation, let status): return "The engine’s \(operation) failed: \(status.rearcName)"
        case .staleContent: return "The page changed while capturing"
        }
    }
}

extension ChromiumEngineError: CaptureFailureReporting {
    var captureFailure: CaptureFailure {
        switch self {
        case .noTab: return .noPage
        case .staleContent: return .pageChanged
        case .rejected(_, let status), .failed(_, let status): return CaptureFailure(engineStatus: status)
        }
    }
}

/// Snapshot completion context; owns the continuation until the single callback.
private final class SnapshotRequest {
    let continuation: CheckedContinuation<Data, Error>
    let contentGeneration: UInt64

    init(continuation: CheckedContinuation<Data, Error>, contentGeneration: UInt64) {
        self.continuation = continuation
        self.contentGeneration = contentGeneration
    }
}

private let snapshotCallback: ReArcSnapshotCallback = { context, status, _, generation, data, size in
    let request = Unmanaged<SnapshotRequest>.fromOpaque(context!).takeRetainedValue()
    var png: Data?
    if let data {
        if status == .rearcOK, size > 0 { png = Data(bytes: data, count: size) }
        // Ownership transferred to the host even when the result is rejected.
        ReArcBufferFree(data)
    }
    if status != .rearcOK {
        request.continuation.resume(throwing: ChromiumEngineError.failed("snapshot", status))
    } else if generation != request.contentGeneration {
        request.continuation.resume(throwing: ChromiumEngineError.staleContent)
    } else if let png {
        request.continuation.resume(returning: png)
    } else {
        request.continuation.resume(throwing: ChromiumEngineError.failed("snapshot", ReArcStatus(REARC_INTERNAL)))
    }
}
/// `WebEngine` backed by one Chromium tab through the engine C ABI
/// (engine/docs/C-ABI.md). State is published from the ABI's main-thread
/// callbacks; commands are main-thread ABI calls. The tab is created once its
/// engine profile is open (named profiles open asynchronously); commands
/// issued earlier wait for it.
@Observable
final class ChromiumEngine: WebEngine, NavigationCommitReporting, FirstPaintReporting, TabDiscarding, TabDiscardAsking, TabFreezing, PageActivationReporting, PageCloseReporting, PageFullscreenControlling, LiveVideoProviding, MediaCaptureProviding, ScreenShareProviding, SiteAccessProviding {
    let profileContext: EngineProfileContext
    /// Only a Peek's changes, to `.tab`, when it is expanded (`retag(as:)`).
    @ObservationIgnored private(set) var role: EngineRole
    @ObservationIgnored let shellID: UUID
    /// Engine profile this tab lives in; fixed for the tab's lifetime (a profile
    /// change recreates the tab rather than relabeling it).
    @ObservationIgnored let profileKey: ChromiumProfileKey
    @ObservationIgnored private unowned let runtime: ChromiumRuntime

    /// Session-local engine tab ID; 0 until created, and again once the tab closed (`closedPage`).
    private(set) var tabID: UInt64 = 0
    /// Asked for once, live, then closed for good: a closed tab is never made again here.
    @ObservationIgnored private var tabLifetime = EngineTabLifetime()
    /// How the tab closed (`PageCloseReporting`); nil while it has, or may still get, one.
    var closedPage: PageClose? { tabLifetime.closedPage }
    /// Session-local engine profile ID of `tabID`; 0 without a tab.
    private(set) var engineProfileID: UInt64 = 0
    private(set) var contentGeneration: UInt64 = 0
    private(set) var currentURL: URL?
    private(set) var pageTitle: String?
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var loadProgress: Double = 0
    private(set) var isCrashed = false
    private(set) var isMuted = false
    /// ABI 1.25: logically discarded (kinds 5/6); the document comes back when shown.
    private(set) var isDiscarded = false
    /// ABI 1.27: the page is in HTML fullscreen.
    private(set) var isPageFullscreen = false
    /// ABI 1.30: this tab's video is in the Picture in Picture window (PiP events).
    private(set) var isPictureInPicture = false
    /// ABI 1.43: the engine overlay showing this tab's PiP video, while its session is shown.
    private(set) var videoOverlay: ChromiumVideoOverlay?
    /// Print requests the page made (ABI 1.28), for logs and the self-test.
    @ObservationIgnored private(set) var printRequestCount = 0
    /// 0 secure, 1 insecure, 2 dangerous, 3 none, 4 unknown (engine security_state).
    private(set) var securityLevel: UInt32 = 4
    /// The engine's immutable icon_ref for the current icon (favicon event).
    private(set) var faviconRef: String?
    /// PNG for `faviconRef`, read with `ReArcFaviconGet` when the event arrives.
    private(set) var faviconData: Data?
    /// Favicon reads the engine rejected (stale ref, closed tab).
    @ObservationIgnored private(set) var faviconFetchFailures = 0
    var securityState: WebSecurityState { WebSecurityState(chromiumLevel: securityLevel) }
    private(set) var lastError: String?
    private(set) var attachmentID: UInt64?
    /// Browser page zoom from Chromium's zoom events (1.0 = 100%).
    private(set) var zoomFactor: Double = 1.0
    /// The page's colour for the toolbar (ABI 1.51): its theme colour, else
    /// its sampled top edge; nil keeps the toolbar's own look.
    private(set) var pageColor: PageColor?
    @ObservationIgnored private lazy var colorTracker: PageColorTracker = {
        let tracker = PageColorTracker(
            capture: { [weak self] in await self?.captureTopEdge() },
            canSample: { [weak self] in self?.canSampleTopEdge ?? false }
        )
        tracker.onChange = { [weak self] in self?.pageColor = $0 }
        return tracker
    }()
    /// A snapshot is with the engine; later ones wait in `snapshotWaiters` (main thread).
    @ObservationIgnored private var snapshotInFlight = false
    @ObservationIgnored private var snapshotWaiters: [CheckedContinuation<Void, Never>] = []
    /// Counts primary documents; the tracker drops a sample of an older one.
    @ObservationIgnored private var documentCount: UInt64 = 0
    /// Completed boost plan installs; navigation waits for the in-flight one.
    private(set) var boostInstallCount = 0
    private(set) var navigationsDeferredForBoosts = 0
    @ObservationIgnored var onNavigationCommit: ((URL?, String?) -> Void)?
    /// A Peek's cover waits for it (`FirstPaintReporting`); while it is set,
    /// each committed document is asked for its first paint (`PagePaintProbe`).
    @ObservationIgnored var onFirstPaint: (() -> Void)? {
        didSet { startPaintProbe() }
    }
    @ObservationIgnored private var paintProbe: Task<Void, Never>?
    /// Times a document answered that it had painted, for the self-test.
    @ObservationIgnored private(set) var firstPaintsReported = 0
    @ObservationIgnored var automaticPeekSourceURL: URL? {
        didSet {
            guard oldValue != automaticPeekSourceURL else { return }
            if let automaticPeekSourceURL { automaticPeekScopeURL = automaticPeekSourceURL }
            automaticPeekUpdating = runtime.capabilities.isolatedPageMessages
            installBoosts(boostEntries)
        }
    }
    @ObservationIgnored private var automaticPeekScopeURL: URL?
    private(set) var automaticPeekUpdating = false
    @ObservationIgnored private var boostEntries: [BoostRuntimeEntry] = []
    @ObservationIgnored var linkPeekHandler: ((URL) -> Void)? {
        didSet { reconcileLinkPeek() }
    }
    /// Settings › Links: off stops Shift-click delivery; automatic Peek keeps the handler.
    @ObservationIgnored var shiftClickPeekEnabled = true {
        didSet { if shiftClickPeekEnabled != oldValue { reconcileLinkPeek() } }
    }
    /// Page messages from installed boost worlds (not the editor): untrusted data.
    @ObservationIgnored var onBoostPageMessage: ((ChromiumPageMessage) -> Void)?
    /// Editor-world messages that failed validation (wrong kind, stale document).
    @ObservationIgnored private(set) var droppedEditorMessages = 0
    /// Find results and terminals for this tab (ABI 1.16).
    @ObservationIgnored var onFindEvent: ((FindInPageEvent) -> Void)?
    /// The active find session, 0 when none (ended sessions report a terminal first).
    @ObservationIgnored private(set) var findSessionID: UInt64 = 0

    /// Dialogs, file choosers, permission and password prompts and the page menu (ABI 1.18–1.22).
    @ObservationIgnored let pagePrompts = PagePromptCenter()
    /// What the engine holds for this page's site (ABI 1.67); without the feature it reports nothing.
    @ObservationIgnored private(set) lazy var siteAccess: SiteAccessModel = makeSiteAccessModel()
    /// A normal close (beforeunload) is in flight.
    var pageCloseRequested: Bool { pageClose.isRequested }
    /// The close in flight: the person's, or the automatic unload's, whose "Leave site?"
    /// is answered Stay with nothing shown (`PageCloseInFlight`).
    @ObservationIgnored private var pageClose = PageCloseInFlight()
    /// The last committed main-frame URL (`currentURL` runs ahead while a navigation is pending).
    @ObservationIgnored private(set) var committedURL: URL?
    /// The context menu request awaiting its command; every menu ends with one (dismiss included).
    @ObservationIgnored private(set) var contextMenuRequestID: UInt64?

    @ObservationIgnored private let mediaStateSubject = CurrentValueSubject<WebMediaState, Never>(.silent)
    /// Camera and microphone use for the call card (ABI 1.46 `media_capture`; idle without it).
    @ObservationIgnored let mediaCaptureSubject = CurrentValueSubject<MediaCaptureState, Never>(.idle)
    /// The host holding this tab's single attachment lease.
    @ObservationIgnored private weak var host: ChromiumHostView?
    /// The focus the tab's next host owes its page (`owePageFocus`).
    @ObservationIgnored private var owedPageFocus: OwedPageFocus?
    /// Every host currently showing this tab (windows, panes); only `host` is attached.
    @ObservationIgnored private var displayHosts: [WeakHost] = []

    @ObservationIgnored private var tabWaiters: [CheckedContinuation<Bool, Never>] = []
    @ObservationIgnored private var desiredPlan: [ChromiumBoostPlan.Entry] = []
    @ObservationIgnored private var appliedPlan: [ChromiumBoostPlan.Entry] = []
    /// The desired plan this tab is done trying (`ChromiumBoostPlan.Settled`): taken whole,
    /// taken in part after a refusal, or refused on every try.
    @ObservationIgnored private var settledPlan = ChromiumBoostPlan.Settled()
    @ObservationIgnored private var installInFlight = false
    /// Full replacements left after a failed install; reset by a success.
    @ObservationIgnored private var installRetriesLeft = ChromiumEngine.installRetryLimit
    /// A failed install waits for the tab to settle before replacing again.
    @ObservationIgnored private var installRetryPending = false
    @ObservationIgnored private var reloadAfterInstall = false
    @ObservationIgnored private var pendingNavigations: [() -> Void] = []
    @ObservationIgnored private var navigationFlushScheduled = false
    @ObservationIgnored private var linkPeekApplied = false
    @ObservationIgnored private var linkPeekInFlight = false
    /// A zoom request made before the tab had a live render frame (invalid_state).
    @ObservationIgnored private var pendingZoomFactor: Double?

    @ObservationIgnored private var commitWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// The ABI allows one pending evaluation per tab; later callers queue here.
    @ObservationIgnored private var evaluationBusy = false
    @ObservationIgnored private var evaluationWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private(set) var evaluationInFlight = false
    /// Evaluations requested and not yet finished, including queued ones.
    @ObservationIgnored private(set) var evaluationsOutstanding = 0
    /// Results discarded because the document identity no longer matched.
    @ObservationIgnored private(set) var staleResultsDiscarded = 0

    @ObservationIgnored var onBoostEditorPick: ((PickedElementSnapshot) -> Void)?
    @ObservationIgnored var onBoostEditorCancel: (() -> Void)?
    @ObservationIgnored private(set) var pickerActive = false
    /// The document the picker was started on; picks from any other are dropped.
    @ObservationIgnored private var pickerDocument: ChromiumDocumentIdentity?
    @ObservationIgnored private var hoverInFlight = false
    @ObservationIgnored private var pendingHover: CGPoint?

    var mediaState: WebMediaState { mediaStateSubject.value }
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { mediaStateSubject.eraseToAnyPublisher() }

    /// `privateSession` groups the tabs of one private window into one
    /// off-the-record profile; it applies only to ephemeral contexts.
    init(
        runtime: ChromiumRuntime,
        context: EngineProfileContext,
        role: EngineRole,
        shellID: UUID,
        privateSession: UUID? = nil
    ) {
        self.runtime = runtime
        self.profileContext = context
        self.role = role
        self.shellID = shellID
        self.profileKey = ChromiumProfileKey(context: context, privateSession: privateSession ?? shellID)
        ensureTab()
    }

    /// Wraps a tab Chromium created (popup / target=_blank); the engine already
    /// owns it, in the opener's BrowserContext (`profileKey`).
    /// `initialURL` must equal the sidebar tab's URL so selection doesn't navigate over the adopted contents.
    init(
        runtime: ChromiumRuntime,
        adopting event: ChromiumTabEvent,
        initialURL: URL,
        context: EngineProfileContext,
        profileKey: ChromiumProfileKey,
        shellID: UUID,
        role: EngineRole = .tab
    ) {
        self.runtime = runtime
        self.profileContext = context
        self.role = role
        self.shellID = shellID
        self.profileKey = profileKey
        tabID = event.tabID
        tabLifetime.adopted()
        engineProfileID = event.profileID
        contentGeneration = event.contentGeneration
        currentURL = initialURL
        runtime.register(self, tabID: event.tabID)
    }

    deinit {
        runtime.releaseTab(tabID, shellID: shellID)
    }

    /// Starts tab creation if needed. True only when the tab already exists;
    /// otherwise it is created once the profile opens.
    ///
    /// A tab that closed stays closed (`EngineTabLifetime`): whoever asks (a
    /// view's reconcile, a command, a queued load) gets false and no tab is
    /// made. Until 1741 this made a new one in the same profile, so a closed
    /// private tab came back blank (PK-01). The model drops a closed engine,
    /// and a fresh page is a fresh engine.
    @discardableResult
    func ensureTab() -> Bool {
        if tabID != 0 { return true }
        guard tabLifetime.shouldCreate() else { return false }
        runtime.createTab(for: self) { [weak self] id in
            guard let self else { return }
            self.tabLifetime.created(id != nil)
            if let id {
                self.tabCreated(id)
            } else {
                self.lastError = "Chromium tab unavailable (\(self.profileKey))"
                self.resumeTabWaiters(false)
            }
        }
        return tabID != 0
    }

    private func tabCreated(_ id: UInt64) {
        tabID = id
        engineProfileID = runtime.engineProfileID(for: profileKey) ?? 0
        appliedPlan = []
        settledPlan.forget()
        linkPeekApplied = false
        submitPlanIfNeeded()
        reconcileLinkPeek()
        if !pendingNavigations.isEmpty, !navigationFlushScheduled { flushNavigations() }
        // Hosts that appeared while the profile was opening could not attach yet.
        if let next = host ?? preferredDisplayHost() { DispatchQueue.main.async { next.reconcile() } }
        resumeTabWaiters(true)
    }

    /// Waits until the tab exists (or creation failed).
    @MainActor
    func waitForTab() async -> Bool {
        if tabID != 0 { return true }
        ensureTab()
        guard tabLifetime.isCreating else { return tabID != 0 }
        return await withCheckedContinuation { tabWaiters.append($0) }
    }

    private func resumeTabWaiters(_ created: Bool) {
        let waiters = tabWaiters
        tabWaiters = []
        waiters.forEach { $0.resume(returning: created) }
    }

    // MARK: Events

    func handle(_ event: ChromiumTabEvent) {
        guard event.tabID == tabID else { return }
        refuseAIPageIfReported(event)
        if event.contentGeneration != 0 { contentGeneration = event.contentGeneration }
        if event.profileID != 0 { engineProfileID = event.profileID }
        switch event.kind {
        case .created:
            break
        case .updated:
            let changes = event.changes
            // The engine's visible URL: taken only by a tab that shows a page, and not while a page's
            // link the shell asked for is on its way (`PendingLoadTracker.takesEngineAddress`).
            if changes.contains(.url), pendingLoads.takesEngineAddress(committed: committedURL),
               let url = event.url.flatMap(URL.init(string:)) { currentURL = url }
            if changes.contains(.title) { pageTitle = event.title }
            if changes.contains(.progress) { loadProgress = event.loadProgress }
            if changes.contains(.crashed) {
                isCrashed = event.isCrashed
                if isCrashed { isLoading = false }
            }
            if changes.contains(.canGoBack) { canGoBack = event.canGoBack }
            if changes.contains(.canGoForward) { canGoForward = event.canGoForward }
            if changes.contains(.loading) {
                let finished = isLoading && !event.isLoading
                isLoading = event.isLoading
                // Loading ended with no commit since the latest load was at work: it ended with no
                // page (a redirect to a download or a 204), so the address goes back to the page shown.
                if pendingLoads.loading(event.isLoading) == .withoutPage { showCommittedAddress() }
                if finished {
                    retryInstallIfSettled()
                    onNavigationCommit?(currentURL, pageTitle)
                    if runtime.capabilities.pageThemeColor { colorTracker.pageSettled() }
                }
            }
        case .committed:
            guard event.isMainFrame else { return }
            if let url = event.url.flatMap(URL.init(string:)) {
                currentURL = url
                committedURL = url
            }
            _ = pendingLoads.committed(at: event.url.flatMap(URL.init(string:)), sameDocument: event.isSameDocument)
            lastError = nil
            if !event.isSameDocument {
                showsErrorPage = event.isErrorPage
                // A new document means a live renderer: the crash is over
                // (the engine reports the crash, not the recovery).
                isCrashed = false
                resumeCommitWaiters(throwing: nil)
                applyPendingZoom()
                pagePrompts.documentChanged()
                siteAccess.documentChanged()
                onNavigationCommit?(currentURL, pageTitle)
                startPaintProbe()
                if runtime.capabilities.pageThemeColor {
                    documentCount += 1
                    colorTracker.documentChanged(to: documentCount, isWebPage: ToolbarPageColorPreference.pageHasColor(currentURL))
                }
            }
        case .failed:
            guard event.isMainFrame else { return }
            resumeCommitWaiters(throwing: nil)
            // The pending load ended here when the failure is at its own address (no redirect);
            // after a redirect, loading's end tells (PendingLoadTracker). Ended with no page
            // (stopped, a download, a 204): the address goes back to the page still shown. Another
            // failure commits an error page for the address next.
            if pendingLoads.failed(at: event.url.flatMap(URL.init(string:))) == .withoutPage,
               event.errorCode == ChromiumTabEvent.netErrorAborted {
                showCommittedAddress()
            }
            guard event.errorCode != ChromiumTabEvent.netErrorAborted else { return }
            lastError = "\(event.errorText ?? "net error") (\(event.errorCode))"
        case .discarded, .discardCleared:
            // Hosts without the feature ignore these kinds (C-ABI.md S7).
            guard runtime.capabilities.tabDiscard else { return }
            isDiscarded = event.kind == .discarded
            if isDiscarded { isLoading = false }
        case .closed:
            // The shell's own closes are marked here, while what it asked for is still known:
            // this page's close (with "Leave site?" or forced), its profile's, a quit. Reason 0
            // alone is also an extension's tabs.remove (`PageClose`).
            let close = PageClose(reason: event.closedReason,
                                  requestedByShell: pageCloseRequested || runtime.shellAskedToClose(tab: tabID, of: profileKey))
            ChromiumLog.info("tab \(tabID) closed (reason \(event.closedReason)) by \(close.who); "
                + "\(role) page \(shellID.uuidString.prefix(8)) stays closed")
            tabLifetime.closed(close)
            // Loads still queued were for the page that is gone.
            pendingNavigations = []
            _ = pendingLoads.cancelled()
            isDiscarded = false
            isCrashed = false
            isPageFullscreen = false
            isPictureInPicture = false
            videoOverlay = nil
            tabID = 0
            engineProfileID = 0
            resumeCommitWaiters(throwing: ChromiumScriptError.noTab)
            paintProbe?.cancel()
            paintProbe = nil
            isLoading = false
            installInFlight = false
            installRetryPending = false
            linkPeekInFlight = false
            appliedPlan = []
            settledPlan.forget()
            linkPeekApplied = false
            pickerDocument = nil
            contextMenuRequestID = nil
            // The engine retired every request of the closed tab.
            pagePrompts.withdrawAll()
            // tab.closed is final: no later media event will report the session ended.
            if mediaState != .silent { mediaStateSubject.send(.silent) }
            if mediaCaptureSubject.value != .idle { mediaCaptureSubject.send(.idle) }
            siteAccess.clear()
            if runtime.capabilities.pageThemeColor { colorTracker.reset() }
        }
    }

    func handle(_ event: ChromiumServiceEvent) {
        guard event.tabID == tabID else { return }
        switch event.kind {
        case .favicon:
            if event.faviconCleared || (event.iconRef ?? "").isEmpty {
                faviconRef = nil
                faviconData = nil
            } else if let ref = event.iconRef, ref != faviconRef {
                faviconRef = ref
                let (status, png) = fetchFavicon(ref: ref)
                if let png {
                    faviconData = png
                } else {
                    faviconFetchFailures += 1
                    ChromiumLog.info("tab \(tabID) favicon \(ref) unavailable: \(status.rearcName)")
                }
            }
        case .media:
            isMuted = event.muted
            var snapshot = event.mediaSnapshot
            if !runtime.capabilities.pictureInPicture {
                snapshot.pipAvailable = false
                snapshot.pipActive = false
            }
            if runtime.capabilities.pipEmbedded {
                var actions: UInt32 = 0
                if ReArcTabGetMediaActions(tabID, &actions) == .rearcOK { snapshot.actions = actions }
            }
            var state = ChromiumMediaMapping.apply(snapshot, to: mediaState)
            // The PiP event is authoritative; a media event can lag it.
            if runtime.capabilities.pictureInPicture { state.isPictureInPicture = isPictureInPicture || snapshot.pipActive }
            state.hasLiveVideo = videoOverlay != nil
            if state != mediaState { mediaStateSubject.send(state) }
        case .security:
            securityLevel = event.security
        case .linkPeek:
            if let href = event.href, let url = URL(string: href) { linkPeekHandler?(url) }
        }
    }

    // MARK: Discard (ABI 1.25) and fullscreen (ABI 1.27)

    /// `ReArcTabDiscard`: only a hidden, idle page with a committed entry.
    func discard() -> DiscardOutcome {
        guard runtime.capabilities.tabDiscard, tabID != 0 else { return .unsupported }
        if isDiscarded { return .discarded }
        let status = ReArcTabDiscard(tabID)
        ChromiumLog.info("tab \(tabID) discard -> \(status.rearcName)")
        switch status {
        case .rearcOK:
            // The kind 5 event follows; the shell shows the state right away.
            isDiscarded = true
            isLoading = false
            return .discarded
        case ReArcStatus(REARC_INVALID_STATE), ReArcStatus(REARC_BUSY):
            return .refusedForNow
        default:
            return .unsupported
        }
    }

    // MARK: Discard asking the page (ABI 1.84, `TabDiscardAsking`)

    var canDiscardAskingPage: Bool {
        runtime.capabilities.tabDiscardAsking && tabID != 0 && runtime.isReady && !runtime.isStopping
            && ChromiumTabDiscardAskingCalls.shared != nil
    }

    /// The page is asked as for a discard: Chromium answers Stay for a page
    /// that wants "Leave site?" and shows nothing. On leave it is discarded as
    /// `discard()` does, and the kind 5 event follows.
    func discardAskingPage(_ completion: @escaping (AskedDiscardOutcome) -> Void) -> Bool {
        guard canDiscardAskingPage, !isDiscarded, let calls = ChromiumTabDiscardAskingCalls.shared else { return false }
        let tab = tabID
        let receiver = Unmanaged.passRetained(ChromiumDiscardAskingReceiver { [weak self] status in
            ChromiumLog.info("tab \(tab) discard asking the page -> \(status.rearcName)")
            let outcome = ChromiumTabDiscardAskingCalls.outcome(status)
            if outcome == .discarded, let self, self.tabID == tab {
                // As `discard()`: the shell shows the state right away.
                self.isDiscarded = true
                self.isLoading = false
            }
            completion(outcome)
        })
        let status = calls.discardAskingPage(tab, chromiumDiscardAskingAnswered, receiver.toOpaque())
        guard status == .rearcOK else {
            // Refused: no completion will come.
            receiver.release()
            ChromiumLog.info("tab \(tab) discard asking the page refused: \(status.rearcName)")
            return false
        }
        return true
    }

    // MARK: Freeze (ABI 1.71)

    /// `ReArcTabFreeze`: the engine holds the request and freezes the page
    /// when nothing of its own speaks against it; it refuses a page that is
    /// on screen, playing, shared, loading, or has a request or download open.
    func freeze() -> FreezeOutcome {
        guard let calls = freezeCalls, !isDiscarded else { return .unsupported }
        let status = calls.freeze(tabID)
        ChromiumLog.info("tab \(tabID) freeze -> \(status.rearcName)")
        return Self.freezeOutcome(status)
    }

    /// `ReArcTabFreezeNow` (ABI 1.74): the person's Sleep. The same refusals,
    /// and the page is frozen at once instead of five minutes after the tab
    /// was last on screen. An engine without it asks as `freeze` does.
    func freezeNow() -> FreezeOutcome {
        guard let calls = freezeCalls, !isDiscarded else { return .unsupported }
        guard runtime.capabilities.tabFreezeNow, let now = calls.freezeNow else { return freeze() }
        let status = now(tabID)
        ChromiumLog.info("tab \(tabID) freeze now -> \(status.rearcName)")
        return Self.freezeOutcome(status)
    }

    private static func freezeOutcome(_ status: ReArcStatus) -> FreezeOutcome {
        switch status {
        case .rearcOK: return .requested
        case ReArcStatus(REARC_INVALID_STATE), ReArcStatus(REARC_BUSY): return .refusedForNow
        default: return .unsupported
        }
    }

    /// `ReArcTabUnfreeze`: the page runs again; nothing is loaded.
    func unfreeze() {
        guard let calls = freezeCalls else { return }
        let status = calls.unfreeze(tabID)
        ChromiumLog.info("tab \(tabID) unfreeze -> \(status.rearcName)")
    }

    var isFreezeRequested: Bool { queryFreezeState()?.requested ?? false }

    var isPageFrozen: Bool? { queryFreezeState()?.frozen }

    /// `ReArcTabGetFreezeState`: whether a request is held, and whether the
    /// page's renderer has reported it frozen. nil when the engine cannot say.
    func queryFreezeState() -> (requested: Bool, frozen: Bool)? {
        guard let calls = freezeCalls else { return nil }
        var requested = false
        var frozen = false
        return calls.state(tabID, &requested, &frozen) == .rearcOK ? (requested, frozen) : nil
    }

    /// The freeze calls, for an engine that has them and a tab that exists.
    private var freezeCalls: ChromiumTabFreezeCalls? {
        runtime.capabilities.tabFreeze && tabID != 0 ? ChromiumTabFreezeCalls.shared : nil
    }

    /// `ReArcTabGetDiscardState`, nil when the engine cannot say.
    func queryDiscardState() -> Bool? {
        guard runtime.capabilities.tabDiscard, tabID != 0 else { return nil }
        var discarded = false
        return ReArcTabGetDiscardState(tabID, &discarded) == .rearcOK ? discarded : nil
    }

    func handleFullscreen(_ event: ChromiumFullscreenEvent) {
        guard event.tabID == tabID else { return }
        isPageFullscreen = event.entered
    }

    func exitPageFullscreen() {
        guard runtime.capabilities.htmlFullscreen, tabID != 0, isPageFullscreen else { return }
        let status = ReArcTabExitFullscreen(tabID)
        ChromiumLog.info("tab \(tabID) exit fullscreen (host) -> \(status.rearcName)")
        if status == ReArcStatus(REARC_INVALID_STATE) { isPageFullscreen = false }
    }

    /// `ReArcTabGetFullscreenState`, nil when the engine cannot say.
    func queryFullscreenState() -> Bool? {
        guard runtime.capabilities.htmlFullscreen, tabID != 0 else { return nil }
        var fullscreen = false
        return ReArcTabGetFullscreenState(tabID, &fullscreen) == .rearcOK ? fullscreen : nil
    }

    // MARK: Navigation

    /// The load asked for last, until its main frame commits, it fails, or a "Leave site?" keeps
    /// the page (`hasPendingLoad`).
    private var pendingLoads = PendingLoadTracker()
    /// Chromium's AI pages reached without the shell (an extension, a WebUI link): stopped (NA-01).
    private var aiPageGuard = AIPageGuard()
    var pendingLoad: URL? { pendingLoads.url }
    var hasPendingLoad: Bool { pendingLoads.isPending }
    /// The document committed last is Chromium's error page (the bridge's `is_error_page`).
    private(set) var showsErrorPage = false

    func load(_ url: URL) {
        guard takesNavigations else { return }
        currentURL = url
        let generation = pendingLoads.asked(url)
        enqueueNavigation { [weak self] in self?.handOver(generation, self?.navigateNow(url)) }
    }

    /// False once the tab closed: it takes no navigation, none is kept for a tab that will
    /// not come, and its address stays the closed page's. The model drops a closed engine;
    /// a load that still reaches one (the turn between the close and the model's answer)
    /// ends here, so a page that closed itself is not loaded again.
    private var takesNavigations: Bool {
        guard closedPage != nil else { return true }
        ChromiumLog.info("\(role) page \(shellID.uuidString.prefix(8)): navigation dropped, its tab closed")
        return false
    }

    /// A link the page gave, loaded by the shell (a link clicked in the reader, the page menu's
    /// items). A tab that shows a page keeps that page's address until the link's page commits
    /// (`PendingLoadTracker.showsAPage`); a tab made for the link shows it at once.
    func loadPageLink(_ url: URL) {
        guard takesNavigations else { return }
        let waits = PendingLoadTracker.showsAPage(committedURL)
        if !waits { currentURL = url }
        let generation = pendingLoads.asked(url, keepingShownAddress: waits)
        enqueueNavigation { [weak self] in self?.handOver(generation, self?.navigateNow(url, transition: 1)) }
    }

    /// A link from another app (`WebEngine.loadIncomingLink`): the address is not set here, and the
    /// engine's addresses are not taken until the link's page commits, as for a page's link in a tab
    /// that shows a page (`PendingLoadTracker.keepsShownAddress`). Chromium's visible URL is the
    /// link's at once (the load is the browser's own), so this is what keeps it out of the bar.
    func loadIncomingLink(_ url: URL) {
        guard takesNavigations else { return }
        let generation = pendingLoads.asked(url, keepingShownAddress: true)
        enqueueNavigation { [weak self] in self?.handOver(generation, self?.navigateNow(url)) }
    }

    /// The engine reports one of Chromium's AI pages for this tab (its address, a main-frame
    /// commit or failure), or the AI Mode page it redirects one to: stop, then go blank
    /// (`AIPageGuard`). The blank load waits a turn, so it comes after the engine's own posted load.
    private func refuseAIPageIfReported(_ event: ChromiumTabEvent) {
        let reported: String?
        switch event.kind {
        case .updated: reported = event.changes.contains(.url) ? event.url : nil
        case .committed, .failed: reported = event.isMainFrame ? event.url : nil
        default: reported = nil
        }
        guard aiPageGuard.engineReported(reported.flatMap(URL.init(string:))) == .stopAndBlank else { return }
        ChromiumLog.info("tab \(tabID): stopped an AI page Darni does not open; the tab goes blank")
        stopLoading()
        DispatchQueue.main.async { [weak self] in self?.load(BlankTab.url) }
    }

    /// The engine took the load (or refused it at once: it ends there, with no page).
    private func handOver(_ generation: Int, _ status: ReArcStatus?) {
        if pendingLoads.handedOver(generation, accepted: status == .rearcOK) == .withoutPage { showCommittedAddress() }
    }

    func reload(ignoringCache: Bool) {
        let name = ignoringCache ? "reload ignoring cache" : "reload"
        enqueueNavigation { [weak self] in self?.command(name) { ReArcTabReload($0, ignoringCache) } }
    }

    /// Immediate (not queued behind boost installs): stop must not wait.
    func stopLoading() {
        guard tabID != 0 else { return }
        command("stop") { ReArcTabStop($0) }
        // The load asked for ends with no page: the address goes back to the page still shown.
        if pendingLoads.cancelled() == .withoutPage { showCommittedAddress() }
    }

    func goBack() {
        enqueueNavigation { [weak self] in self?.command("back") { ReArcTabGoBack($0) } }
    }

    func goForward() {
        enqueueNavigation { [weak self] in self?.command("forward") { ReArcTabGoForward($0) } }
    }

    /// Immediate typed navigation (no boost barrier). ABI 1.5 admits http(s), data, file,
    /// chrome://settings, chrome://version, exact about:blank and view-source of http(s)/file;
    /// older engines admit http(s) and about:blank only. Other URLs return invalid_url.
    /// Before the tab exists this is engine_not_ready; `load` waits instead.
    @discardableResult
    func navigateNow(_ url: URL, transition: UInt32 = 0) -> ReArcStatus {
        command("navigate \(url.absoluteString)") { tab in
            PerfSignposts.engineCall("TabLoad") { url.absoluteString.withCString { ReArcTabNavigate(tab, $0, transition) } }
        }
    }

    /// Navigations wait one main-loop turn so a boost install requested in the
    /// same turn (load then syncBoosts) is submitted first, then wait for its
    /// completion: C-ABI.md requires install acknowledgement before navigating.
    /// They also wait for the tab itself while its profile opens.
    private func enqueueNavigation(_ operation: @escaping () -> Void) {
        guard takesNavigations else { return }
        pendingNavigations.append(operation)
        guard !navigationFlushScheduled else { return }
        navigationFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.navigationFlushScheduled = false
            self.flushNavigations()
        }
    }

    private func flushNavigations() {
        guard !pendingNavigations.isEmpty else { return }
        guard ensureTab() else { return }
        if installInFlight {
            navigationsDeferredForBoosts += 1
            return
        }
        let operations = pendingNavigations
        pendingNavigations = []
        operations.forEach { $0() }
    }

    @discardableResult
    private func command(_ name: String, _ call: (UInt64) -> ReArcStatus) -> ReArcStatus {
        guard ensureTab() else { return ReArcStatus(REARC_ENGINE_NOT_READY) }
        let status = call(tabID)
        ChromiumLog.trace("tab \(tabID) \(name) -> \(status.rearcName)")
        if status != .rearcOK {
            lastError = "\(name): \(status.rearcName)"
            ChromiumLog.info("tab \(tabID) \(name) rejected: \(status.rearcName)")
        }
        return status
    }

    // MARK: Favicon

    /// Reads a cached favicon PNG (C-ABI.md: +1 malloc buffer, freed here; a
    /// stale ref is not_found). Main thread, no network.
    func fetchFavicon(ref: String) -> (ReArcStatus, Data?) {
        guard tabID != 0 else { return (ReArcStatus(REARC_ENGINE_NOT_READY), nil) }
        var bytes: UnsafeMutablePointer<UInt8>?
        var size = 0
        let status = ref.withCString { ReArcFaviconGet(tabID, $0, &bytes, &size) }
        defer { if let bytes { ReArcBufferFree(bytes) } }
        guard status == .rearcOK, let bytes, size > 0 else { return (status, nil) }
        return (status, Data(bytes: bytes, count: size))
    }

    // MARK: Media capture (ABI 1.46)

    var mediaCapture: MediaCaptureState { mediaCaptureSubject.value }
    var mediaCapturePublisher: AnyPublisher<MediaCaptureState, Never> { mediaCaptureSubject.eraseToAnyPublisher() }

    func handleMediaCapture(_ event: ChromiumMediaCaptureEvent) {
        guard event.tabID == tabID, event.state != mediaCapture else { return }
        mediaCaptureSubject.send(event.state)
        // The bar over the page while it shares, for every kind of page (a tab, a peek, a small window).
        pagePrompts.stopScreenShareAction = { [weak self] in self?.stopScreenShare() }
        pagePrompts.screenShareCaptureChanged(event.state.isCapturingDisplay)
        // Camera, microphone and screen use change here, not on the site permission channel.
        siteAccess.refresh()
    }

    // MARK: Screen sharing (ABI 1.70)

    var screenShareTargetID: UInt64? {
        tabID != 0 && !isDiscarded && !isCrashed ? tabID : nil
    }

    /// `ReArcTabStopDisplayCapture`: the page's shares end and its tracks
    /// fire "ended"; `media_capture` then reports the stream gone.
    @discardableResult
    func stopScreenShare() -> Bool {
        guard tabID != 0 else { return false }
        return ChromiumScreenShareChannel.stop(tab: tabID) == .rearcOK
    }

    /// `ReArcTabSetCaptureMuted`: asks the page to turn its camera or microphone
    /// off (or on) through its media session action. The page decides; the new
    /// state comes back as an event. False when the engine refused: no
    /// handler (unsupported) or no reported state (invalid_state).
    @discardableResult
    func setCaptureMuted(_ device: MediaCaptureState.Device, muted: Bool) -> Bool {
        guard runtime.capabilities.mediaCapture, tabID != 0 else { return false }
        let status = ReArcTabSetCaptureMuted(tabID, device.rawValue, muted)
        ChromiumLog.info("tab \(tabID) capture \(device) muted \(muted) -> \(status.rearcName)")
        return status == .rearcOK
    }

    /// The call card's toggle: flips what the card shows, when the page lets it.
    @discardableResult
    func toggleCapture(_ device: MediaCaptureState.Device) -> Bool {
        guard let muted = mediaCapture.toggleRequest(device) else { return false }
        return setCaptureMuted(device, muted: muted)
    }

    // MARK: Media

    func setMuted(_ muted: Bool) {
        command("mute") { ReArcTabSetMuted($0, muted) }
    }

    func togglePlayPause() { mediaAction(2) }
    func skipToNextTrack() { mediaAction(3) }
    func skipToPreviousTrack() { mediaAction(4) }
    func pauseAllMedia() { mediaAction(5) }

    private func mediaAction(_ action: UInt32) {
        guard ensureTab() else { return }
        let status = ReArcTabMediaAction(tabID, action)
        // invalid_state = no controllable session; unsupported = action not advertised.
        if status != .rearcOK, status != ReArcStatus(REARC_INVALID_STATE), status != ReArcStatus(REARC_UNSUPPORTED) {
            ChromiumLog.info("tab \(tabID) media action \(action) rejected: \(status.rearcName)")
        }
    }

    /// `ReArcTabSetPictureInPicture`: unsupported before ABI 1.30 (or without the
    /// PiP callback); invalid_state when Chromium offers no eligible video.
    @discardableResult
    func requestPictureInPicture(_ active: Bool = true) -> ReArcStatus {
        guard ensureTab() else { return ReArcStatus(REARC_ENGINE_NOT_READY) }
        let status = ReArcTabSetPictureInPicture(tabID, active)
        ChromiumLog.info("tab \(tabID) picture in picture \(active ? "enter" : "exit") -> \(status.rearcName)")
        return status
    }

    func setPictureInPicture(_ active: Bool) {
        let status = requestPictureInPicture(active)
        if status != .rearcOK {
            lastError = "Picture in Picture: \(status.rearcName)"
        }
    }

    func handlePictureInPicture(_ event: ChromiumPictureInPictureEvent) {
        guard event.tabID == tabID else { return }
        switch event.phase {
        case .entered, .exited:
            isPictureInPicture = event.phase == .entered
            var state = mediaState
            state.isPictureInPicture = isPictureInPicture
            if state != mediaState { mediaStateSubject.send(state) }
        case .backToTab:
            break
        }
    }

    // MARK: The person's activation of the page (`PageActivationReporting`)

    /// The page's sticky user activation, read in the shell's isolated world. No
    /// answer (no script evaluation, no tab, an error) is "no": the video stays with its strip.
    func hasPersonActivation(_ completion: @escaping (Bool) -> Void) {
        Task { @MainActor in
            let result = try? await evaluate(PageActivationScript.source, in: .editor, timeoutMS: 2000)
            completion(PageActivationScript.isTrue(result))
        }
    }

    // MARK: Live video (ABI 1.43)

    var liveVideo: (any LiveVideoHandle)? { videoOverlay }

    /// An overlay event for this tab (nil: the overlay closed).
    func videoOverlayChanged(_ overlay: ChromiumVideoOverlay?) {
        let shown = overlay?.isShown == true ? overlay : nil
        if shown !== videoOverlay { videoOverlay = shown }
        // Ended media leaves the player: the session closes (a looping video never ends).
        if let shown, shown.hasEnded { shown.perform(.close) }
        var state = mediaState
        state.hasLiveVideo = shown != nil
        if state != mediaState { mediaStateSubject.send(state) }
    }

    // MARK: Printing (ABI 1.28)

    /// The page called window.print() (or asked otherwise): the shell's print panel.
    func handlePrintRequest(_ event: ChromiumPrintRequestEvent) {
        guard event.tabID == tabID else { return }
        printRequestCount += 1
        PagePrinter.shared.print(self)
    }

    /// `ReArcTabPrintToPDF` on the current document; one job per tab (busy).
    /// Main actor: every ABI call is main-thread-only.
    @MainActor
    func printToPDF(paper: PrintPaperSetup?, pageRanges: String? = nil) async -> (ReArcStatus, Data?) {
        guard runtime.capabilities.printing else { return (ReArcStatus(REARC_UNSUPPORTED), nil) }
        guard await waitForTab() else { return (ReArcStatus(REARC_ENGINE_NOT_READY), nil) }
        let tab = tabID
        return await withCheckedContinuation { continuation in
            let box = PrintToPDFBox { status, _, data in continuation.resume(returning: (status, data)) }
            let context = Unmanaged.passRetained(box).toOpaque()
            var options = ReArcPrintOptions()
            options.scale = 0
            options.margin_top_in = -1
            options.margin_bottom_in = -1
            options.margin_left_in = -1
            options.margin_right_in = -1
            if let paper {
                options.landscape = paper.landscape
                options.paper_width_in = paper.widthInches
                options.paper_height_in = paper.heightInches
            }
            let status: ReArcStatus = Self.withOptionalCString(pageRanges) { ranges in
                options.page_ranges = ranges
                return ReArcTabPrintToPDF(tab, &options, printToPDFCallback, context)
            }
            ChromiumLog.info("tab \(tab) print to PDF \(paper.map { "\($0.widthInches)x\($0.heightInches)in\($0.landscape ? " landscape" : "")" } ?? "default")"
                + "\(pageRanges.map { " pages \($0)" } ?? "") -> \(status.rearcName)")
            if status != .rearcOK {
                Unmanaged<PrintToPDFBox>.fromOpaque(context).release()
                continuation.resume(returning: (status, nil))
            }
        }
    }

    private static func withOptionalCString<R>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let string else { return body(nil) }
        return string.withCString { body($0) }
    }

    // MARK: Zoom (ABI 1.8)

    var supportsZoom: Bool { runtime.capabilities.pageZoom }

    /// Sets browser page zoom. Chromium applies it to every tab of this host in
    /// the profile and reports each through zoom events; `zoomFactor` follows them.
    @discardableResult
    func requestZoomFactor(_ factor: Double) -> ReArcStatus {
        guard supportsZoom else { return ReArcStatus(REARC_UNSUPPORTED) }
        guard PageZoom.isValid(factor) else { return ReArcStatus(REARC_INVALID_ARGUMENT) }
        guard tabID != 0 else {
            pendingZoomFactor = factor
            return ReArcStatus(REARC_ENGINE_NOT_READY)
        }
        let status = ReArcTabSetZoomFactor(tabID, factor)
        ChromiumLog.trace("tab \(tabID) set zoom \(factor) -> \(status.rearcName)")
        if status == ReArcStatus(REARC_INVALID_STATE) {
            // No live render frame yet: apply after the next commit.
            pendingZoomFactor = factor
        } else if status != .rearcOK {
            ChromiumLog.info("tab \(tabID) zoom \(factor) rejected: \(status.rearcName)")
        }
        return status
    }

    func setZoomFactor(_ factor: Double) {
        requestZoomFactor(factor)
    }

    /// Re-reads the factor from Chromium (on tab selection).
    @discardableResult
    func refreshZoomFactor() -> Double? {
        guard supportsZoom, tabID != 0 else { return nil }
        var factor = 0.0
        guard ReArcTabGetZoomFactor(tabID, &factor) == .rearcOK, PageZoom.isValid(factor) else { return nil }
        zoomFactor = factor
        return factor
    }

    func handleZoom(document: ChromiumDocumentIdentity, factor: Double) {
        guard document.tabID == tabID, document.contentGeneration == contentGeneration || contentGeneration == 0,
              PageZoom.isValid(factor) else { return }
        zoomFactor = factor
    }

    private func applyPendingZoom() {
        guard let factor = pendingZoomFactor else { return }
        pendingZoomFactor = nil
        requestZoomFactor(factor)
    }

    // MARK: Page messages (ABI 1.9)

    var supportsPageMessages: Bool { runtime.capabilities.isolatedPageMessages }

    /// Page messages are untrusted data. Editor-world messages must belong to
    /// the document currently shown and be a known picker kind.
    func handlePageMessage(_ message: ChromiumPageMessage) {
        guard message.document.tabID == tabID, message.document.contentGeneration == contentGeneration else { return }
        if message.boostID == AutomaticPeekScript.worldID {
            guard let current = runtime.documentIdentity(tab: tabID), current.isSameDocument(as: message.document),
                  let source = automaticPeekSourceURL,
                  let data = message.json.data(using: .utf8),
                  let payload = try? JSONDecoder().decode([String: String].self, from: data),
                  let href = payload["href"], let destination = URL(string: href),
                  AutomaticPeek.shouldOpen(kind: .pinned, source: source, destination: destination) else { return }
            linkPeekHandler?(destination)
            return
        }
        guard message.boostID == ChromiumScriptWorld.editorWorldID else {
            onBoostPageMessage?(message)
            return
        }
        if let current = runtime.documentIdentity(tab: tabID), !current.isSameDocument(as: message.document) {
            droppedEditorMessages += 1
            ChromiumLog.info("tab \(tabID) dropped editor message for an old document (\(message.document) vs \(current))")
            return
        }
        guard let decoded = BoostEditorPageMessage.decode(json: message.json) else {
            droppedEditorMessages += 1
            ChromiumLog.info("tab \(tabID) dropped an unrecognized editor message (\(message.json.utf8.count) bytes)")
            return
        }
        switch decoded {
        case .pick(let snapshot):
            guard pickerActive, pickerDocument.map({ $0.isSameDocument(as: message.document) }) ?? true else {
                droppedEditorMessages += 1
                return
            }
            onBoostEditorPick?(snapshot)
        case .cancel:
            guard pickerActive else { return }
            onBoostEditorCancel?()
        }
    }

    // MARK: Boosts

    func installBoosts(_ entries: [BoostRuntimeEntry]) {
        boostEntries = entries
        var plan = ChromiumBoostPlan.entries(from: entries)
        if runtime.capabilities.isolatedPageMessages, var entry = AutomaticPeekScript.entry(for: automaticPeekScopeURL, documentURL: currentURL) {
            entry.source = AutomaticPeekScript.source(for: automaticPeekSourceURL)
            plan.append(entry)
        }
        let removedScripts = !ChromiumBoostPlan.scriptIDs(in: desiredPlan)
            .subtracting(ChromiumBoostPlan.scriptIDs(in: plan)).isEmpty
        // Removed JS is never undone in the current document; reload like WKEngine.
        if removedScripts, currentURL != nil { reloadAfterInstall = true }
        desiredPlan = plan
        submitPlanIfNeeded()
    }

    func boostSiteNamesArrived() {
        settledPlan.forget()
    }

    func refreshBoostsOnPage() {
        guard tabID != 0, !installInFlight else { return }
        let status = ReArcTabRefreshStyles(tabID)
        if status != .rearcOK, status != ReArcStatus(REARC_BUSY) {
            ChromiumLog.info("tab \(tabID) refresh styles rejected: \(status.rearcName)")
        }
    }

    private func submitPlanIfNeeded(force: Bool = false) {
        guard tabID != 0, !installInFlight else { return }
        guard force || (desiredPlan != appliedPlan && settledPlan.needsSubmit(desiredPlan)) else {
            finishInstallCycle()
            return
        }
        let desired = desiredPlan
        let tab = tabID
        installInFlight = true
        // A plan the engine refuses outright is tried smaller (`ChromiumBoostPlan.tries`), at
        // most three sends; the refusal is logged with its status and try, no address and no
        // boost content (security, c4401b62d).
        let tries = ChromiumBoostPlan.tries(for: desired, keep: [AutomaticPeekScript.worldID],
                                            confirmed: { ChromiumBoostPlan.confirmedByEngine($0) })
        var lastStatus = ReArcStatus.rearcOK
        let outcome = ChromiumBoostPlan.send(tries) { plan in
            let status = ChromiumBoostPlan.withCScripts(plan) { scripts, count in
                runtime.callAsync({ [weak self] status, _ in
                    self?.planInstalled(plan, tab: tab, status: status)
                }) { ReArcTabSetScripts(tab, scripts, count, $1, $0) }
            }
            lastStatus = status
            if status == .rearcOK { return .accepted }
            let next = status == ReArcStatus(REARC_INVALID_ARGUMENT) || status == ReArcStatus(REARC_TOO_LARGE)
            ChromiumLog.info("tab \(tab) boost plan rejected: \(status.rearcName) (\(plan.count) of \(desired.count) entries)")
            return next ? .refused : .failed
        }
        settledPlan.settle(desired)
        if outcome.plan == nil {
            installInFlight = false
            lastError = "boosts: \(lastStatus.rearcName)"
            ChromiumLog.info("tab \(tab) boost plan refused on \(outcome.sent) tries: none sent again until it changes")
            // Nothing was set: the engine keeps what it had (`appliedPlan`).
            finishInstallCycle()
        }
    }

    private func planInstalled(_ plan: [ChromiumBoostPlan.Entry], tab: UInt64, status: ReArcStatus) {
        if tab == tabID, status == .rearcOK, plan.contains(where: { $0.id == AutomaticPeekScript.worldID }) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.automaticPeekUpdating = false }
                _ = try? await self.evaluate(AutomaticPeekScript.source(for: self.automaticPeekSourceURL),
                                            in: .boost(AutomaticPeekScript.id))
            }
        }
        guard tab == tabID else { return }
        installInFlight = false
        if status == .rearcOK {
            appliedPlan = plan
            boostInstallCount += 1
            installRetriesLeft = Self.installRetryLimit
            installRetryPending = false
            submitPlanIfNeeded()
            return
        }
        lastError = "boosts: \(status.rearcName)"
        ChromiumLog.info("tab \(tab) boost install failed: \(status.rearcName) (\(installRetriesLeft) retries left)")
        // A replacement sent while a navigation replaces the document can fail
        // (unsupported: the engine's protocol call errored) and leaves the old
        // registrations in place, kept by the engine for a later replacement.
        // Retrying at once lands in the same navigation, and recording the plan
        // as applied would keep a removed boost on every later page. So the
        // plan stays unapplied and the complete replacement is retried once the
        // tab settles, a few times; then stop so a persistent failure can't loop.
        guard installRetriesLeft > 0 else {
            appliedPlan = plan
            submitPlanIfNeeded()
            return
        }
        installRetriesLeft -= 1
        installRetryPending = true
        // Deferred navigations and reloads go ahead; the retry follows them.
        finishInstallCycle()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.installRetryDelay) { [weak self] in
            self?.retryInstallIfSettled()
        }
    }

    static let installRetryLimit = 3
    static let installRetryDelay: TimeInterval = 0.3

    /// After the retry delay, or when a load finishes: replace the plan again
    /// unless a load is still running (its end retries) or an install is in flight.
    private func retryInstallIfSettled() {
        guard installRetryPending, tabID != 0, !installInFlight, !isLoading else { return }
        installRetryPending = false
        submitPlanIfNeeded(force: true)
    }

    /// Runs once no install is in flight: optional reload, deferred navigations, CSS refresh.
    private func finishInstallCycle() {
        if reloadAfterInstall, pendingNavigations.isEmpty, tabID != 0 {
            reloadAfterInstall = false
            command("reload") { ReArcTabReload($0, false) }
            return
        }
        reloadAfterInstall = false
        if pendingNavigations.isEmpty {
            refreshBoostsOnPage()
        } else {
            flushNavigations()
        }
    }

    // MARK: Link peek

    private func reconcileLinkPeek() {
        let desired = linkPeekHandler != nil && shiftClickPeekEnabled
        guard tabID != 0, !linkPeekInFlight, desired != linkPeekApplied else { return }
        let tab = tabID
        linkPeekInFlight = true
        let status = runtime.callAsync({ [weak self] status, _ in
            guard let self, self.tabID == tab else { return }
            self.linkPeekInFlight = false
            if status == .rearcOK {
                self.linkPeekApplied = desired
                self.reconcileLinkPeek()
            } else {
                ChromiumLog.info("tab \(tab) link peek failed: \(status.rearcName)")
            }
        }) { ReArcTabSetLinkPeek(tab, desired, $1, $0) }
        if status != .rearcOK {
            linkPeekInFlight = false
            ChromiumLog.info("tab \(tab) link peek rejected: \(status.rearcName)")
        }
    }

    // MARK: View

    func makeView() -> AnyView {
        AnyView(ChromiumWebView(engine: self).pagePrompts(pagePrompts))
    }

    /// The host currently holding the lease.
    var leaseHolder: ChromiumHostView? { host }

    /// One live attachment per tab: a new host takes the lease, and the
    /// previous host detaches before the new one attaches.
    func claimLease(for newHost: ChromiumHostView) {
        hostAppeared(newHost)
        if let previous = host, previous !== newHost {
            previous.setPickerOverlay(nil)
            previous.releaseLease(detach: true)
        }
        host = newHost
        newHost.setPickerOverlay(usesPickerOverlay ? self : nil)
    }

    func leaseChanged(_ attachmentID: UInt64?, host changedHost: ChromiumHostView) {
        guard host === changedHost else { return }
        self.attachmentID = attachmentID
        for display in displayHosts.compactMap(\.value) { display.updatePlaceholder() }
        if attachmentID != nil, runtime.capabilities.pageThemeColor {
            PageScrollSettleWatcher.shared.watch(changedHost) { [weak self] in self?.colorTracker.pageSettled() }
            colorTracker.pageShown()
        }
    }

    func hostAppeared(_ newHost: ChromiumHostView) {
        displayHosts.removeAll { $0.value == nil }
        if !displayHosts.contains(where: { $0.value === newHost }) {
            displayHosts.append(WeakHost(value: newHost))
        }
    }

    /// A host left (dismantled or its window closed). If it held the lease,
    /// another host still showing this tab takes it, preferring the key window.
    func hostDisappeared(_ oldHost: ChromiumHostView) {
        PageScrollSettleWatcher.shared.unwatch(oldHost)
        displayHosts.removeAll { $0.value == nil || $0.value === oldHost }
        guard host === oldHost else { return }
        host = nil
        attachmentID = nil
        guard let next = preferredDisplayHost() else { return }
        DispatchQueue.main.async { next.reconcile() }
    }

    /// The holder is out of its window, or its window has closed
    /// (`ChromiumHostView.reconcile`). It may come back, so it stays a
    /// display host; it holds nothing meanwhile. Another host still showing
    /// the tab takes the lease, unless one has it by then (this host back in
    /// a window, for one).
    func hostLeftItsWindow(_ oldHost: ChromiumHostView) {
        guard host === oldHost else { return }
        PageScrollSettleWatcher.shared.unwatch(oldHost)
        host = nil
        attachmentID = nil
        guard let next = preferredDisplayHost(), next !== oldHost else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.host == nil else { return }
            next.reconcile()
        }
    }

    /// The showing host that should hold the lease: the key window's, else the newest.
    private func preferredDisplayHost() -> ChromiumHostView? {
        let candidates = displayHosts.compactMap(\.value).filter { $0.canAttach }
        return candidates.first(where: { $0.window?.isKeyWindow == true }) ?? candidates.last
    }

    // MARK: Capture

    func captureSnapshot(scope: CaptureScope) async throws -> Data {
        try await captureSnapshotOnMainActor(scope: scope)
    }

    @MainActor
    private func captureSnapshotOnMainActor(scope: CaptureScope) async throws -> Data {
        try await takeSnapshot(scope: scope == .visible ? 0 : 1)
    }

    /// The engine takes one snapshot per tab at a time and refuses a second
    /// with REARC_BUSY, so a capture and the toolbar's top-edge sample take turns.
    @MainActor
    private func takeSnapshot(scope: UInt32) async throws -> Data {
        while snapshotInFlight {
            await withCheckedContinuation { snapshotWaiters.append($0) }
        }
        snapshotInFlight = true
        defer {
            snapshotInFlight = false
            if !snapshotWaiters.isEmpty { snapshotWaiters.removeFirst().resume() }
        }
        guard tabID != 0 else { throw ChromiumEngineError.noTab }
        let tab = tabID
        let generation = contentGeneration
        return try await withCheckedThrowingContinuation { continuation in
            let request = SnapshotRequest(continuation: continuation, contentGeneration: generation)
            let context = Unmanaged.passRetained(request).toOpaque()
            let status = ReArcTabCaptureSnapshot(tab, scope, snapshotCallback, context)
            if status != .rearcOK {
                Unmanaged<SnapshotRequest>.fromOpaque(context).release()
                continuation.resume(throwing: ChromiumEngineError.rejected("snapshot", status))
            }
        }
    }

    // MARK: Toolbar colour (ABI 1.51)

    func handleThemeColor(document: ChromiumDocumentIdentity, color: PageColor?) {
        guard document.tabID == tabID, document.contentGeneration == contentGeneration || contentGeneration == 0 else { return }
        colorTracker.themeColorChanged(ToolbarPageColorPreference.pageHasColor(currentURL) ? color : nil)
    }

    /// Shown in a window, on a web page: a hidden page's capture would wait for a frame.
    private var canSampleTopEdge: Bool {
        runtime.capabilities.pageThemeColor && tabID != 0 && attachmentID != nil && !isDiscarded && !isCrashed
            && host?.window?.isVisible == true && ToolbarPageColorPreference.pageHasColor(currentURL)
    }

    /// The viewport's top 4 CSS px (snapshot scope 2); nil when busy or refused.
    /// Main actor: the engine CHECKs the snapshot call is on the main thread.
    @MainActor
    private func captureTopEdge() async -> Data? {
        try? await takeSnapshot(scope: 2)
    }

    // MARK: First paint (`FirstPaintReporting`)

    func reportsFirstPaint(of url: URL?) -> Bool {
        supportsScriptEvaluation && PagePaintProbe.canAsk(url)
    }

    /// Asks the committed document for its first paint until it has one, the
    /// next document commits, or nobody waits any more. Asking again restarts.
    private func startPaintProbe() {
        paintProbe?.cancel()
        paintProbe = nil
        guard onFirstPaint != nil, tabID != 0, reportsFirstPaint(of: committedURL) else { return }
        paintProbe = Task { @MainActor [weak self] in
            for _ in 0..<PagePaintProbe.maximumAsks {
                guard let self, !Task.isCancelled, self.onFirstPaint != nil else { return }
                // A result from a document that has gone is thrown away by `evaluate`.
                let answer = try? await self.evaluate(PagePaintProbe.source, in: .editor,
                                                      timeoutMS: PagePaintProbe.evaluationTimeoutMS)
                guard !Task.isCancelled else { return }
                if let answer, PagePaintProbe.hasPainted(answer) {
                    self.firstPaintsReported += 1
                    self.onFirstPaint?()
                    return
                }
                try? await Task.sleep(for: PagePaintProbe.interval)
            }
        }
    }

    // MARK: Script evaluation (ABI 1.5, identity 1.7)

    var supportsScriptEvaluation: Bool { runtime.capabilities.scriptEvaluation }

    /// Identity of the document the tab shows now (`ReArcTabGetDocumentIdentity`).
    var currentDocumentIdentity: ChromiumDocumentIdentity? { runtime.documentIdentity(tab: tabID) }

    /// Evaluates a JavaScript expression in the current primary document and
    /// returns its JSON-decoded value (a JS string decodes to String, undefined
    /// to NSNull). Wrap statements in an IIFE. One evaluation runs at a time.
    ///
    /// The result is applied only if the document the engine evaluated in is
    /// still the tab's current document (a fresh identity query), and, when
    /// `expected` is given, is that document. `sameNavigation` also requires
    /// the same navigation ID (for results tied to one URL/navigation).
    @MainActor
    func evaluate(
        _ source: String,
        in world: ChromiumScriptWorld,
        timeoutMS: UInt32 = ChromiumScriptOutcome.defaultTimeoutMS,
        expecting expected: ChromiumDocumentIdentity? = nil,
        sameNavigation: Bool = false
    ) async throws -> Any {
        guard supportsScriptEvaluation else { throw ChromiumScriptError.unsupported }
        let range = ChromiumScriptOutcome.timeoutRangeMS
        let timeout = min(max(timeoutMS, range.lowerBound), range.upperBound)
        evaluationsOutstanding += 1
        defer { evaluationsOutstanding -= 1 }
        guard await waitForTab() else { throw ChromiumScriptError.noTab }
        await acquireEvaluationSlot()
        defer { releaseEvaluationSlot() }
        do {
            return try await evaluateOnce(source, in: world, timeoutMS: timeout, expected: expected, sameNavigation: sameNavigation)
        } catch ChromiumScriptError.rejected(let status) where status == ChromiumStatusCode.invalidState {
            // invalid_state: a primary navigation is pending. Retry once after it commits.
            try await waitForPrimaryCommit(timeoutMS: timeout)
            return try await evaluateOnce(source, in: world, timeoutMS: timeout, expected: expected, sameNavigation: sameNavigation)
        }
    }

    @MainActor
    private func evaluateOnce(
        _ source: String,
        in world: ChromiumScriptWorld,
        timeoutMS: UInt32,
        expected: ChromiumDocumentIdentity?,
        sameNavigation: Bool
    ) async throws -> Any {
        guard tabID != 0 else { throw ChromiumScriptError.noTab }
        let tab = tabID
        evaluationInFlight = true
        defer { evaluationInFlight = false }
        let result: ChromiumScriptResult = try await withCheckedThrowingContinuation { continuation in
            let status = runtime.evaluateScript(tab: tab, source: source, world: world, timeoutMS: timeoutMS) {
                continuation.resume(returning: $0)
            }
            if status != .rearcOK {
                continuation.resume(throwing: ChromiumScriptError.rejected(status))
            }
        }
        ChromiumLog.trace("tab \(tab) evaluate \(world) -> \(result.status.rearcName) document \(result.document)")
        if result.status == ReArcStatus(REARC_CANCELLED) { throw ChromiumScriptError.cancelled }
        guard result.document.tabID == tab, tabID == tab, result.document.contentGeneration == contentGeneration else {
            staleResultsDiscarded += 1
            throw ChromiumScriptError.staleDocument
        }
        if runtime.capabilities.scriptEvaluationIdentity {
            guard let current = runtime.documentIdentity(tab: tab),
                  current.isSameDocument(as: result.document, sameNavigation: sameNavigation) else {
                staleResultsDiscarded += 1
                ChromiumLog.info("tab \(tab) discarded an evaluation result: evaluated in [\(result.document)], "
                    + "tab now shows [\(runtime.documentIdentity(tab: tab).map(String.init(describing:)) ?? "unknown")]")
                throw ChromiumScriptError.staleDocument
            }
            if let expected, !expected.isSameDocument(as: result.document, sameNavigation: sameNavigation) {
                staleResultsDiscarded += 1
                ChromiumLog.info("tab \(tab) discarded an evaluation result: required [\(expected)], evaluated in [\(result.document)]")
                throw ChromiumScriptError.staleDocument
            }
        }
        return try ChromiumScriptOutcome.decode(status: result.status, json: result.json, errorJSON: result.errorJSON).get()
    }

    @MainActor
    private func acquireEvaluationSlot() async {
        guard evaluationBusy else {
            evaluationBusy = true
            return
        }
        await withCheckedContinuation { evaluationWaiters.append($0) }
    }

    private func releaseEvaluationSlot() {
        if evaluationWaiters.isEmpty {
            evaluationBusy = false
        } else {
            evaluationWaiters.removeFirst().resume()
        }
    }

    @MainActor
    private func waitForPrimaryCommit(timeoutMS: UInt32) async throws {
        let key = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            commitWaiters[key] = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(timeoutMS))) { [weak self] in
                self?.commitWaiters.removeValue(forKey: key)?
                    .resume(throwing: ChromiumScriptError.rejected(ChromiumStatusCode.invalidState))
            }
        }
    }

    private func resumeCommitWaiters(throwing error: Error?) {
        let waiters = commitWaiters
        commitWaiters = [:]
        for waiter in waiters.values {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    // MARK: Boost picker

    /// Picking runs on the page's own input events in the editor world, which
    /// posts picks through the isolated message channel (http(s) documents
    /// only). Elsewhere, or on engines without it, a native overlay takes the
    /// input and evaluates the picker at the pointer.
    var usesPickerOverlay: Bool {
        guard pickerActive else { return false }
        let scheme = currentURL?.scheme?.lowercased()
        return !(supportsPageMessages && (scheme == "http" || scheme == "https"))
    }

    /// Overlay hover: highlights the element under the pointer; at most one
    /// hover evaluation is in flight. `point` is in view points.
    func pickerHover(at point: CGPoint) {
        guard pickerActive else { return }
        if hoverInFlight {
            pendingHover = point
            return
        }
        hoverInFlight = true
        let css = PageZoom.cssPoint(fromViewPoint: point, zoom: zoomFactor)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.evaluate(BoostEditorScripts.snapshotAt(x: css.x, y: css.y), in: .editor, timeoutMS: 1000)
            self.hoverInFlight = false
            if let next = self.pendingHover {
                self.pendingHover = nil
                self.pickerHover(at: next)
            }
        }
    }

    func pickerClick(at point: CGPoint) {
        guard pickerActive else { return }
        let tab = tabID
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let snapshot = try await self.pickElement(atViewPoint: point) {
                    self.onBoostEditorPick?(snapshot)
                }
            } catch {
                ChromiumLog.info("tab \(tab) picker pick failed: \(error)")
            }
        }
    }

    func pickerCancel() {
        onBoostEditorCancel?()
    }

    /// Picker descriptor of the element at a view point (top-left origin),
    /// corrected by the page zoom factor to viewport CSS pixels.
    @MainActor
    func pickElement(atViewPoint point: CGPoint) async throws -> PickedElementSnapshot? {
        let css = PageZoom.cssPoint(fromViewPoint: point, zoom: zoomFactor)
        let value = try await evaluate(BoostEditorScripts.snapshotAt(x: css.x, y: css.y), in: .editor, expecting: pickerDocument)
        guard let object = value as? [String: Any] else { return nil }
        return BoostEditorMessageHandler.decodePick(object)
    }

    fileprivate func runEditorScript(_ source: String, _ label: String) {
        guard supportsScriptEvaluation, tabID != 0 else { return }
        let tab = tabID
        Task { @MainActor [weak self] in
            do {
                _ = try await self?.evaluate(source, in: .editor)
            } catch ChromiumScriptError.cancelled, ChromiumScriptError.staleDocument {
                // The document went away; the editor reapplies on its next change.
            } catch {
                ChromiumLog.info("tab \(tab) editor \(label) failed: \(error)")
            }
        }
    }

    fileprivate func setPickerActive(_ active: Bool) {
        pickerActive = active
        pickerDocument = active ? currentDocumentIdentity : nil
        if !active { pendingHover = nil }
        host?.setPickerOverlay(usesPickerOverlay ? self : nil)
    }
}

extension ChromiumEngine: PageZoomRefreshing {}

/// Find in page over Chromium's FindTabHelper (ABI 1.16, C-ABI.md "Find in
/// page"). Find needs laid-out content: the tab must be attached at a real
/// size, which the bar guarantees by searching only the tab it is shown on.
extension ChromiumEngine: FindInPageEngine {
    var supportsFindInPage: Bool { runtime.capabilities.findInPage }

    func startFind(_ text: String, matchCase: Bool, forward: Bool) -> UInt64? {
        guard supportsFindInPage, tabID != 0, !text.isEmpty else { return nil }
        var options = UInt32(0)
        if forward { options |= UInt32(REARC_FIND_FORWARD) }
        if matchCase { options |= UInt32(REARC_FIND_MATCH_CASE) }
        var session: UInt64 = 0
        // At most 16384 bytes of UTF-8; longer queries are cut at a character boundary.
        var query = text
        while query.utf8.count > 16_384 { query.removeLast() }
        let status = query.withCString { ReArcTabFindStart(tabID, $0, options, &session) }
        ChromiumLog.trace("tab \(tabID) find start (\(query.utf8.count) bytes, options \(options)) -> \(status.rearcName) session \(session)")
        guard status == .rearcOK, session != 0 else {
            ChromiumLog.info("tab \(tabID) find start rejected: \(status.rearcName)")
            return nil
        }
        findSessionID = session
        return session
    }

    @discardableResult
    func findNext(forward: Bool) -> Bool {
        guard supportsFindInPage, tabID != 0, findSessionID != 0 else { return false }
        let status = ReArcTabFindNext(tabID, forward)
        ChromiumLog.trace("tab \(tabID) find \(forward ? "next" : "previous") -> \(status.rearcName)")
        // invalid_state: the session already ended (its terminal is on the way).
        return status == .rearcOK
    }

    func stopFind(_ action: FindStopAction) {
        guard supportsFindInPage, tabID != 0, findSessionID != 0 else { return }
        let status = ReArcTabFindStop(tabID, action.rawValue)
        ChromiumLog.trace("tab \(tabID) find stop \(action) -> \(status.rearcName)")
    }

    func handleFind(_ event: FindInPageEvent) {
        if event.reason != .result, event.sessionID == findSessionID { findSessionID = 0 }
        onFindEvent?(event)
    }
}

private struct WeakHost {
    weak var value: ChromiumHostView?
}

/// The boost editor and picker on Chromium: editor-world evaluation, page
/// input picked up in the editor world and posted back through the isolated
/// page-message channel (WebKit message handlers do not exist here).
extension ChromiumEngine: BoostEditorEngine {
    var supportsBoostEditor: Bool { supportsScriptEvaluation }

    func setBoostEditorOpen(_ open: Bool) {
        if open {
            runEditorScript(BoostEditorScripts.withPicker("null"), "bootstrap")
        } else {
            setBoostPickerMode(false)
        }
    }

    func setBoostPickerMode(_ active: Bool) {
        setPickerActive(active)
        runEditorScript(BoostEditorScripts.setPickMode(active), "pick mode")
    }

    func highlightBoostSelector(_ css: String) {
        runEditorScript(BoostEditorScripts.highlight(selector: css), "highlight")
    }

    func applyEditorLiveCSS(_ css: String) {
        guard let source = BoostEditorScripts.liveStylesheet(css) else { return }
        runEditorScript(source, "live CSS")
    }

    func clearEditorLiveCSS() {
        applyEditorLiveCSS("")
        runEditorScript(BoostEditorScripts.hideOverlay, "hide overlay")
    }

    func fetchRepairScan(completion: @escaping ([PickedElementSnapshot]) -> Void) {
        Task { @MainActor [weak self] in
            let value = try? await self?.evaluate(BoostEditorScripts.scanRepairCandidates, in: .editor)
            let objects = value as? [[String: Any]] ?? []
            completion(objects.compactMap(BoostEditorMessageHandler.decodePick))
        }
    }
}

extension ChromiumBoostPlan {
    /// Borrowed C view of a plan for the duration of `body` (the ABI copies inputs).
    static func withCScripts<R>(_ plan: [Entry], _ body: (UnsafePointer<ReArcScript>?, Int) -> R) -> R {
        var strings: [UnsafeMutablePointer<CChar>] = []
        var scopeBuffers: [UnsafeMutablePointer<ReArcScriptScope>] = []
        defer {
            strings.forEach { free($0) }
            scopeBuffers.forEach { $0.deallocate() }
        }
        func borrow(_ value: String) -> UnsafePointer<CChar> {
            let copy = strdup(value)!
            strings.append(copy)
            return UnsafePointer(copy)
        }
        let scripts: [ReArcScript] = plan.map { entry in
            let scopes = UnsafeMutablePointer<ReArcScriptScope>.allocate(capacity: max(entry.scopes.count, 1))
            scopeBuffers.append(scopes)
            for (index, scope) in entry.scopes.enumerated() {
                scopes[index] = ReArcScriptScope(
                    host: borrow(scope.host),
                    path_prefix: borrow(scope.pathPrefix),
                    include_subdomains: scope.includeSubdomains,
                    scheme_mask: scope.schemeMask
                )
            }
            return ReArcScript(
                id: borrow(entry.id),
                scopes: UnsafePointer(scopes),
                scope_count: entry.scopes.count,
                run_at: entry.runAt,
                source: borrow(entry.source),
                css: borrow(entry.css)
            )
        }
        return scripts.withUnsafeBufferPointer { body($0.isEmpty ? nil : $0.baseAddress, $0.count) }
    }
}
// MARK: - Host prompt channels (ABI 1.18–1.22)

extension ChromiumEngine: PageClosing {
    func handleDialog(_ event: ChromiumDialogEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelDialog(id: id) }
        let leaving = event.request.kind == .beforeUnload
        if leaving, pageClose.answersLeaveSiteWithStay {
            // The automatic unload asked the page to close, and the page has something unsaved.
            // Nobody is at it to answer: it stays, and no question shows or brings its window forward.
            ChromiumLog.info("tab \(tabID) asks \"Leave site?\" at the automatic unload: it stays loaded")
            runtime.respondDialog(id, JavaScriptDialogReply(accept: false))
            return
        }
        pagePrompts.presentDialog(event.request) { [weak self, weak runtime] reply in
            runtime?.respondDialog(id, reply)
            if leaving, !reply.accept { self?.navigationVetoed() }
        }
    }

    func handleFileChooser(_ event: ChromiumFileChooserEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelFileChooser(id: id) }
        pagePrompts.chooseFiles(event.request) { [weak runtime] paths in
            runtime?.respondFileChooser(id, paths: paths)
        }
    }

    func handlePermission(_ event: ChromiumPermissionEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelPermission(id: id) }
        let types = event.request.types
        pagePrompts.presentPermission(event.request) { [weak runtime] decision, persist in
            // Security N1: a notifications Allow reaches the engine (which asks macOS) only in
            // the person's own run.
            let reply = EnginePermissionReply.reply(decision, persist: persist, types: types)
            if reply.withheld {
                ChromiumLog.info("permission \(id): notifications allowed in Darni's prompt, sent to the engine as dismiss: "
                    + "this run is not the person's, so macOS is never asked for notification authorization")
            }
            runtime?.respondPermission(id, reply.decision, persist: reply.persist)
        }
    }

    func handlePassword(_ event: ChromiumPasswordEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelPassword(id: id) }
        pagePrompts.presentPassword(event.prompt) { [weak runtime] action in
            runtime?.respondPassword(id, action)
        }
    }

    // MARK: Wave 27: autofill (ABI 1.34), save offers (1.37), HTTP auth (1.38)

    func handleAutofill(_ event: ChromiumAutofillEvent) {
        switch event.phase {
        case .shown:
            pagePrompts.showAutofill(event.popup, actions: PagePromptCenter.AutofillActions(
                accept: { [weak runtime] request, row in
                    guard let runtime else { return .gone }
                    let status = runtime.acceptAutofill(request, index: row)
                    if status == .rearcOK { return .accepted }
                    return status == ReArcStatus(REARC_BUSY) ? .busy : .gone
                },
                select: { [weak runtime] request, row in runtime?.selectAutofill(request, index: row) },
                dismiss: { [weak runtime] request in runtime?.dismissAutofill(request) }
            ))
        case .selection:
            pagePrompts.selectAutofillRow(requestID: event.requestID, row: event.popup.selected)
        case .hidden:
            pagePrompts.hideAutofill(requestID: event.requestID)
        case .openSettings:
            break
        }
    }

    func handleAutofillSave(_ event: ChromiumAutofillSaveEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelAutofillSave(id: id) }
        pagePrompts.presentAutofillSave(event.offer) { [weak runtime] action in
            runtime?.respondAutofillSave(id, action)
        }
    }

    func handleClientCertificate(_ event: ChromiumClientCertificateEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelClientCertificate(id: id) }
        pagePrompts.presentClientCertificate(event.request) { [weak runtime] fingerprint in
            runtime?.respondClientCertificate(id, fingerprint: fingerprint)
        }
    }

    func handleHTTPAuth(_ event: ChromiumHTTPAuthEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation { return pagePrompts.cancelHTTPAuth(id: id) }
        pagePrompts.presentHTTPAuth(event.challenge) { [weak runtime] credentials in
            runtime?.respondHTTPAuth(id, credentials: credentials)
        }
    }

    /// The menu Chromium asked for, built from the event. Engine items run as
    /// `ReArcContextMenuCommand`; Arc items run in the shell and dismiss the
    /// request. A refused command (disabled, unsupported Inspect) leaves the
    /// request pending, so it is dismissed too.
    func handleContextMenu(_ event: ChromiumContextMenuEvent) {
        let id = event.identity.requestID
        if event.identity.isCancellation {
            if contextMenuRequestID == id { contextMenuRequestID = nil }
            return
        }
        contextMenuRequestID = id
        let capabilities = runtime.capabilities
        let options = pagePrompts.contextMenuOptions(
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            canViewSource: capabilities.navigationExtended,
            canInspect: capabilities.canInspect,
            canSaveLink: ReArcEngineHasFeature("context_menu_save_link")
        )
        let plan = PageContextMenuPlan.plan(for: event.params, options: options)
        pagePrompts.engineOpensLinks = capabilities.linkOpenRequests && ReArcEngineHasFeature("context_menu_link_open")
        pagePrompts.showContextMenu(plan, params: event.params, at: event.point) { [weak self] item in
            guard let self else { return }
            if item == .inspect, capabilities.devTools {
                // Inspect stays an unsupported engine command: dismiss, then open the shell's frontend (ABI 1.40).
                finishContextMenu(id, item: nil)
                runtime.onInspectRequested?(self)
                return
            }
            let status = finishContextMenu(id, item: item)
            if status == ReArcStatus(REARC_UNSUPPORTED), let item, ChromiumContextCommand(item)?.rawValue ?? 0 >= 13 {
                pagePrompts.performShellItem(item, params: event.params, engineDeclined: true)
            } else if status == .rearcOK, item == .openLinkInNewWindow {
                // The engine opens the link in front (a link-open request); the new window shows it.
                pagePrompts.router?.openBrowserWindow(from: pagePrompts)
            }
        }
    }

    @discardableResult
    func finishContextMenu(_ id: UInt64, item: PageContextMenuItem?) -> ReArcStatus {
        if contextMenuRequestID == id { contextMenuRequestID = nil }
        let command = item.flatMap(ChromiumContextCommand.init) ?? .dismiss
        let status = runtime.contextCommand(id, command)
        if status != .rearcOK, command != .dismiss, status != ReArcStatus(REARC_NOT_FOUND) {
            runtime.contextCommand(id, .dismiss)
        }
        return status
    }

    /// Stay on a navigation's "Leave site?": the page never left, so the URL
    /// (set when the navigation was requested) and the sidebar tab go back to it.
    private func navigationVetoed() {
        _ = pendingLoads.cancelled()
        showCommittedAddress()
    }

    /// The address back on the page shown (the last committed), and the sidebar tab with it.
    private func showCommittedAddress() {
        guard let committed = committedURL, currentURL != committed else { return }
        currentURL = committed
        onNavigationCommit?(committed, pageTitle)
    }

    /// `ReArcTabClose(tab, false)`: Chromium runs beforeunload, which may ask
    /// "Leave site?" through the dialog channel; Stay vetoes (OK, cancelled).
    /// The engine thaws a frozen page before it asks it.
    ///
    /// `askingThePerson` false (the automatic unload): the question is
    /// answered Stay here (`handleDialog`), and the page stays.
    func requestPageClose(askingThePerson: Bool, _ completion: @escaping (Bool) -> Void) -> Bool {
        guard runtime.capabilities.javascriptDialogs, tabID != 0, runtime.isReady, !runtime.isStopping else { return false }
        switch pageClose.start(askingThePerson: askingThePerson, completion) {
        case .waits: return true
        case .refused: return false
        case .ask: break
        }
        let tab = tabID
        let status = runtime.callAsync({ [weak self] status, cancelled in
            ChromiumLog.trace("tab \(tab) normal close -> \(status.rearcName) vetoed \(cancelled)")
            // A failed close (tab already gone) still lets the shell drop the tab.
            let closed = status != .rearcOK || !cancelled
            for heard in self?.pageClose.finished() ?? [completion] { heard(closed) }
        }) { ReArcTabClose(tab, false, $1, $0) }
        if status != .rearcOK {
            pageClose.rejected()
            ChromiumLog.info("tab \(tab) normal close rejected: \(status.rearcName)")
            return false
        }
        return true
    }
}

extension ChromiumEngine: LeftoverPageClosing {
    var pageShellID: UUID { shellID }

    var hasOpenPage: Bool { tabID != 0 && closedPage == nil }

    /// A host view holds the page's lease in a visible window, not hidden: someone may be looking at it.
    var isShownInAWindow: Bool {
        guard let host = leaseHolder, let window = host.window else { return false }
        return window.isVisible && !host.isHiddenOrHasHiddenAncestor
    }

    /// What the shell's release of the engine does (`ChromiumRuntime.releaseTab`):
    /// `ReArcTabClose` forced, no "Leave site?". The close is the shell's own, so
    /// its `tab.closed` settles nothing in the model (`PageClose.requestedByShell`).
    @discardableResult
    func closeLeftoverPage() -> Bool {
        guard hasOpenPage, runtime.isReady, !runtime.isStopping else { return false }
        ChromiumLog.info("tab \(tabID) closed as a leftover page: \(role) page \(shellID.uuidString.prefix(8)), held by nothing of Darni's")
        runtime.forceCloseTab(tabID)
        return true
    }
}

extension ChromiumEngine: PageSelectionReading {
    /// The DOM selection is shared by every world, so the editor world reads it.
    func selectedText() async -> String? {
        guard supportsScriptEvaluation else { return nil }
        return try? await evaluate("String(window.getSelection ? window.getSelection() : '')", in: .editor) as? String
    }

    func scrollSelectionIntoView() async -> Bool {
        guard supportsScriptEvaluation else { return false }
        return (try? await evaluate(PageSelectionScripts.scrollIntoView, in: .editor) as? Bool) ?? false
    }
}

extension ChromiumEngine: PageFocusing {
    /// The page's render widget view becomes first responder in its window.
    @discardableResult
    func focusPage() -> Bool {
        leaseHolder?.focusPage() ?? false
    }

    /// The page had the keyboard when its host in `window` let the lease go
    /// (one page becoming a split pane): the tab's next host there owes it
    /// the focus, for a short while.
    func owePageFocus(in window: NSWindow) {
        owedPageFocus = OwedPageFocus(window: window, until: Date().addingTimeInterval(OwedPageFocus.lifetime))
    }

    /// Pays `owePageFocus`: once a host in that window holds the lease and
    /// its page view is up, the page is first responder again. Asked a turn
    /// after the old host let go and again when a host attaches. Nothing is
    /// owed any more when something else took the focus, the window went or
    /// the time passed.
    func returnOwedPageFocus() {
        guard let owed = owedPageFocus else { return }
        guard let window = owed.window, Date() < owed.until, window.firstResponder === window else {
            owedPageFocus = nil
            return
        }
        guard leaseHolder?.window === window, focusPage() else {
            ChromiumLog.trace("tab \(tabID) page focus still owed: \(leaseHolder?.window === window ? "its page view is not up" : "no host in the window yet")")
            return
        }
        owedPageFocus = nil
    }
}

/// See `ChromiumEngine.owePageFocus`.
struct OwedPageFocus {
    /// Long enough for the next host of a busy Mac, short enough that a tab
    /// shown again later does not take the keyboard by itself.
    static let lifetime: TimeInterval = 2

    weak var window: NSWindow?
    var until: Date
}

extension ChromiumEngine: PageElementLocating {
    /// The DOM is shared by every world, so the editor world measures it.
    func captureElementBounds(atFractionX x: Double, y: Double) async -> PageElementRect? {
        guard supportsScriptEvaluation else { return nil }
        let value = try? await evaluate(PageCaptureScripts.elementRect(fractionX: x, y: y), in: .editor, timeoutMS: 1000)
        return PageElementRect(value)
    }
}

extension ChromiumEngine: ShiftClickPeekConfigurable {}

/// The engine's own role label (`ReArcTabCreate`'s `space_id`) stays what it was
/// made with; only the shell's routing (fullscreen, DevTools, side panels) reads `role`.
extension ChromiumEngine: EngineRoleRetagging {
    func retag(as role: EngineRole) {
        self.role = role
    }
}
#endif
