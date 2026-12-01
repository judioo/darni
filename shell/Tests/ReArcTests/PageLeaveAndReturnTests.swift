import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// No white page when a page leaves its window or comes back to it (1615
/// clips, points 5 and 6): one white card frame when a Peek closed, two white
/// frames before an unloaded tab's window went blank, and about 0.1 s of white
/// before the page came back.
///
/// Leaving: the page stops being drawn before anything takes it out of its
/// window (`PageLeaveHiding`). Coming back: its view is in the window but not
/// drawn until the page has drawn something (`BrowserViewModel+PageReturn`).
/// What is on screen in between is checked by the self-test; here, the order
/// of the shell's own steps and the waits.
final class PageLeaveAndReturnTests: XCTestCase {
    /// An engine as Chromium's is for these checks: it can be discarded, says when its
    /// page has drawn, and records when it is told to stop drawing its page.
    private final class VeilEngine: WebEngine, TabDiscarding, FirstPaintReporting, PageLeaveHiding {
        var currentURL: URL?
        var pageTitle: String?
        var isLoading = false
        var loadProgress = 1.0
        var isCrashed = false
        var canGoBack = false
        var canGoForward = false
        var securityState = WebSecurityState.secure
        var faviconData: Data?
        var pageColor: PageColor?
        var mediaState = WebMediaState.silent
        var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
        var linkPeekHandler: ((URL) -> Void)?
        var automaticPeekSourceURL: URL?
        var zoomFactor = 1.0
        let pagePrompts = PagePromptCenter()

        /// Everything the shell did to the page, in order.
        var calls: [String] = []
        var isDiscarded = false
        var discardAnswer = DiscardOutcome.discarded
        var onFirstPaint: (() -> Void)?
        var reportsPaint = true
        /// Runs when the page is told to stop being drawn: the test reads what the shell still shows then.
        var whenHidden: (() -> Void)?

        init(url: URL) { currentURL = url }

        func reportsFirstPaint(of url: URL?) -> Bool { reportsPaint }
        func hidePageBeforeItLeaves() {
            calls.append("hide")
            whenHidden?()
        }

        func discard() -> DiscardOutcome {
            calls.append("discard")
            if discardAnswer == .discarded { isDiscarded = true }
            return discardAnswer
        }

        func load(_ url: URL) { calls.append("load"); currentURL = url }
        func reload(ignoringCache: Bool) {}
        func stopLoading() {}
        func goBack() {}
        func goForward() {}
        func setMuted(_ muted: Bool) {}
        func togglePlayPause() {}
        func skipToNextTrack() {}
        func skipToPreviousTrack() {}
        func pauseAllMedia() {}
        func setPictureInPicture(_ active: Bool) {}
        func setZoomFactor(_ factor: Double) {}
        func makeView() -> AnyView { AnyView(EmptyView()) }
        func installBoosts(_ entries: [BoostRuntimeEntry]) {}
        func refreshBoostsOnPage() {}
        func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }

        func count(_ call: String) -> Int { calls.filter { $0 == call }.count }
    }

    private var now: TimeInterval = 100

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-page-leave-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-page-leave-\(UUID().uuidString)")!
        model.peekCoverClock = { [unowned self] in self.now }
        return model
    }

    @discardableResult
    private func addTab(_ model: BrowserViewModel, _ name: String, loaded: Bool = true) -> (tab: Tab, engine: VeilEngine) {
        let tab = model.store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
        let engine = VeilEngine(url: tab.url)
        if loaded { model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab)) }
        return (tab, engine)
    }

    private func pass(_ seconds: TimeInterval, _ model: BrowserViewModel, _ tab: Tab) {
        now += seconds
        model.refreshPageReturn(tab.id)
    }

    private let link = URL(string: "https://peek.test/page")!

    private func openPeek(_ model: BrowserViewModel) throws -> VeilEngine {
        model.showPeek(url: link)
        let session = try XCTUnwrap(model.peekSession)
        let engine = VeilEngine(url: link)
        model.engineHost.adoptEphemeral(engine, id: session.engineID, profileID: session.profileID)
        XCTAssertTrue(model.peekEngine === engine)
        return engine
    }

    // MARK: A Peek closes

    /// Close, Esc and a click outside all end here: the page stops being drawn while the
    /// Peek is still open, then the Peek closes and its card shrinks away.
    func testAClosingPeeksPageStopsBeingDrawnBeforeThePeekCloses() throws {
        let model = makeModel()
        let engine = try openPeek(model)
        var openWhenHidden: Bool?
        engine.whenHidden = { openWhenHidden = model.peekSession != nil && model.peekEngine != nil }
        XCTAssertTrue(model.performPeekAction(.close))
        XCTAssertEqual(engine.count("hide"), 1)
        XCTAssertEqual(openWhenHidden, true, "the page was taken out before it stopped being drawn")
        XCTAssertNil(model.peekSession)
        XCTAssertNotNil(model.peekClosing, "the card's surface shrinks away after the page")
    }

    /// A Peek replaced by another goes without its closing card, and its page is not left to flash either.
    func testAReplacedPeeksPageStopsBeingDrawnToo() throws {
        let model = makeModel()
        let first = try openPeek(model)
        model.showPeek(url: URL(string: "https://peek.test/other")!)
        XCTAssertEqual(first.count("hide"), 1)
    }

    /// A Peek opened as a tab keeps its page: nothing is hidden, the page moves.
    func testAPeekOpenedAsATabKeepsItsPageDrawn() throws {
        let model = makeModel()
        let engine = try openPeek(model)
        model.peekOpenInFullTab()
        XCTAssertNil(model.peekSession)
        XCTAssertEqual(engine.count("hide"), 0)
    }

    // MARK: A tab is unloaded

    func testAnUnloadedTabsPageStopsBeingDrawnBeforeItsWindowGoesBlank() {
        let model = makeModel()
        let (tab, engine) = addTab(model, "shown")
        model.selectTab(tab.id)
        engine.calls = []
        var selectedWhenHidden: UUID?
        engine.whenHidden = { selectedWhenHidden = model.store.selectedItemID }
        model.unloadTab(tab.id)
        XCTAssertEqual(selectedWhenHidden, tab.id, "the window went blank before the page stopped being drawn")
        XCTAssertNil(model.store.selectedItemID, "the window is blank")
        XCTAssertEqual(Array(engine.calls.prefix(2)), ["hide", "discard"])
        XCTAssertEqual(engine.count("hide"), 1)
    }

    /// A tab that is not on screen has nothing to hide.
    func testATabOffScreenIsUnloadedWithNothingToHide() {
        let model = makeModel()
        let (shown, shownEngine) = addTab(model, "shown")
        let (other, otherEngine) = addTab(model, "other")
        model.selectTab(shown.id)
        model.unloadTab(other.id)
        XCTAssertEqual(otherEngine.count("hide"), 0)
        XCTAssertEqual(shownEngine.count("hide"), 0)
        XCTAssertEqual(model.store.selectedItemID, shown.id)
        XCTAssertTrue(model.isTabUnloaded(other.id))
    }

    /// A pane of a split on screen takes the whole split off screen: every pane's page stops being drawn.
    func testEveryPaneOfAnUnloadedSplitStopsBeingDrawn() throws {
        let model = makeModel()
        let (left, leftEngine) = addTab(model, "left")
        let (right, rightEngine) = addTab(model, "right")
        let split = try XCTUnwrap(model.store.splitTab(left.id, with: right.id))
        model.selectSplit(split.id)
        model.unloadTab(left.id)
        XCTAssertEqual(leftEngine.count("hide"), 1)
        XCTAssertEqual(rightEngine.count("hide"), 1)
    }

    // MARK: The page comes back

    /// The unloaded tab, chosen again.
    private func unloadedAndChosen(reportsPaint: Bool = true) -> (model: BrowserViewModel, tab: Tab, engine: VeilEngine) {
        let model = makeModel()
        let (tab, engine) = addTab(model, "shown")
        engine.reportsPaint = reportsPaint
        model.selectTab(tab.id)
        XCTAssertFalse(model.isPageReturning(tab.id), "a tab that was never unloaded is drawn as it loads")
        model.unloadTab(tab.id)
        XCTAssertTrue(model.isTabUnloaded(tab.id))
        // Chromium reloads a discarded page when it is shown.
        engine.isLoading = true
        model.selectTab(tab.id)
        engine.isDiscarded = false
        return (model, tab, engine)
    }

    func testAPageComingBackIsNotDrawnUntilItHasDrawnSomething() {
        let (model, tab, engine) = unloadedAndChosen()
        XCTAssertTrue(model.isPageReturning(tab.id), "the returning page is drawn while it is still the engine's blank white")
        XCTAssertNotNil(engine.onFirstPaint, "the engine is asked for the first paint")
        XCTAssertEqual(model.store.selectedItemID, tab.id)
        pass(1, model, tab)
        XCTAssertTrue(model.isPageReturning(tab.id))

        engine.onFirstPaint?()
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertEqual(model.pageReturnLifts[tab.id], .painted)
        XCTAssertNil(engine.onFirstPaint, "the engine stops looking")
        XCTAssertTrue(model.pageReturns.isEmpty)
    }

    func testAReturningPageThatNeverReportsAPaintShowsSoonAfterItsLoadEnds() {
        let (model, tab, engine) = unloadedAndChosen()
        engine.isLoading = false
        model.pageReturnLoadChanged(tab.id, engine: engine)
        pass(PeekPageCover.settledGrace - 0.1, model, tab)
        XCTAssertTrue(model.isPageReturning(tab.id))
        pass(0.1, model, tab)
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertEqual(model.pageReturnLifts[tab.id], .loadEnded)
    }

    /// A discarded page is "not loading" until its reload starts: that is not the end of a load.
    func testNotLoadingBeforeTheReloadStartsIsNotTheEndOfALoad() {
        let model = makeModel()
        let (tab, engine) = addTab(model, "shown")
        model.selectTab(tab.id)
        model.unloadTab(tab.id)
        model.selectTab(tab.id)
        engine.isDiscarded = false
        XCTAssertTrue(model.isPageReturning(tab.id))
        model.pageReturnLoadChanged(tab.id, engine: engine)
        pass(PeekPageCover.settledGrace + 0.1, model, tab)
        XCTAssertTrue(model.isPageReturning(tab.id), "shown before its reload had begun")
        engine.isLoading = true
        model.pageReturnLoadChanged(tab.id, engine: engine)
        engine.isLoading = false
        model.pageReturnLoadChanged(tab.id, engine: engine)
        pass(PeekPageCover.settledGrace, model, tab)
        XCTAssertFalse(model.isPageReturning(tab.id))
    }

    func testAReturningPageShowsAtTheLimitWhateverHappens() {
        let (model, tab, engine) = unloadedAndChosen()
        pass(PeekPageCover.limit - 0.1, model, tab)
        XCTAssertTrue(model.isPageReturning(tab.id))
        pass(0.1, model, tab)
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertEqual(model.pageReturnLifts[tab.id], .limit)
        XCTAssertNil(engine.onFirstPaint)
    }

    /// A crashed page has its own notice to show, and will draw nothing.
    func testACrashedReturningPageShowsAtOnce() {
        let (model, tab, engine) = unloadedAndChosen()
        engine.isCrashed = true
        model.pageReturnLoadChanged(tab.id, engine: engine)
        XCTAssertFalse(model.isPageReturning(tab.id))
    }

    /// An engine that cannot say when its page has drawn is never held back: its page shows as it loads, as before.
    func testAnEngineThatCannotReportAPaintIsNotHeldBack() {
        let (model, tab, engine) = unloadedAndChosen(reportsPaint: false)
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertNil(engine.onFirstPaint)
    }

    func testAReturningPageUnloadedAgainOrClosedLeavesNothingBehind() {
        let (model, tab, engine) = unloadedAndChosen()
        XCTAssertTrue(model.isPageReturning(tab.id))
        model.unloadTab(tab.id)
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertNil(engine.onFirstPaint)
        XCTAssertTrue(model.pageReturns.isEmpty)

        engine.isLoading = true
        model.selectTab(tab.id)
        engine.isDiscarded = false
        XCTAssertTrue(model.isPageReturning(tab.id), "chosen again: held back again")
        model.releaseEngine(for: tab.id)
        XCTAssertFalse(model.isPageReturning(tab.id))
        XCTAssertTrue(model.pageReturns.isEmpty)
    }

    /// A tab whose engine was dropped (a discard refused for good) comes back with a new engine, held back the same way.
    func testATabWhoseEngineWasDroppedIsHeldBackOnItsNewEngine() {
        let model = makeModel()
        let (tab, engine) = addTab(model, "shown")
        engine.discardAnswer = .unsupported
        model.selectTab(tab.id)
        model.unloadTab(tab.id)
        XCTAssertNil(model.liveEngine(for: tab.id))
        XCTAssertTrue(model.isTabUnloaded(tab.id))
        let next = VeilEngine(url: tab.url)
        next.isLoading = true
        model.engineHost.adopt(next, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        XCTAssertTrue(model.isPageReturning(tab.id))
        next.onFirstPaint?()
        XCTAssertFalse(model.isPageReturning(tab.id))
    }

    /// Tabs that were not unloaded are never held back by showing them.
    func testShowingATabThatWasNotUnloadedHoldsNothingBack() {
        let model = makeModel()
        let (a, _) = addTab(model, "a")
        let (b, _) = addTab(model, "b")
        model.selectTab(a.id)
        model.selectTab(b.id)
        model.selectTab(a.id)
        XCTAssertTrue(model.pagesReturning.isEmpty)
        XCTAssertEqual(model.noteVisibleTabsShown(), [])
    }
}
