import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// A Peek's engine that reports its page's first paint when the test says, as Chromium's does.
final class PaintingEngine: WebEngine, FirstPaintReporting {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = true
    var loadProgress = 0.3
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

    var onFirstPaint: (() -> Void)?
    var reportsPaint = true
    func reportsFirstPaint(of url: URL?) -> Bool { reportsPaint }

    func load(_ url: URL) { currentURL = url }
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
    /// The page's view; a test that draws the Peek gives it one.
    var view = AnyView(EmptyView())
    func makeView() -> AnyView { view }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

/// The Peek's cover in the shell (`PeekPageCover`): the card keeps its own
/// surface over its page until the page has drawn something, so a loading
/// Peek never shows a blank white page.
final class PeekCoverShellTests: XCTestCase {
    private var now: TimeInterval = 100

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-peek-cover-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.peekCoverClock = { [unowned self] in self.now }
        return model
    }

    private let link = URL(string: "https://peek.test/page")!

    /// An open Peek whose engine is one the test drives.
    private func openPeek(_ model: BrowserViewModel) throws -> (id: UUID, engine: PaintingEngine) {
        model.showPeek(url: link)
        let session = try XCTUnwrap(model.peekSession)
        let engine = PaintingEngine()
        engine.currentURL = link
        model.engineHost.adoptEphemeral(engine, id: session.engineID, profileID: session.profileID)
        model.beginPeekCover(engineID: session.engineID, engine: engine)
        XCTAssertTrue(model.peekEngine === engine)
        return (session.engineID, engine)
    }

    private func pass(_ seconds: TimeInterval, _ model: BrowserViewModel) {
        now += seconds
        model.refreshPeekCover()
    }

    func testAnOpenedPeekIsCoveredUntilItsPageFirstPaints() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        XCTAssertEqual(model.peekCoverPhase, .plain, "covered from the start")
        XCTAssertNotNil(engine.onFirstPaint, "the engine is asked for the first paint")

        model.peekPageShown(engineID: id)
        XCTAssertEqual(model.peekCoverPhase, .plain)
        pass(PeekPageCover.indicatorDelay, model)
        XCTAssertEqual(model.peekCoverPhase, .loading, "the load bar after a moment")

        model.peekPageNavigated(engineID: id, url: link, isLoading: true)
        pass(1, model)
        XCTAssertEqual(model.peekCoverPhase, .loading, "committed, nothing drawn yet: the view is still blank")

        engine.onFirstPaint?()
        XCTAssertEqual(model.peekCoverPhase, .clear)
        XCTAssertEqual(model.peekCoverShown, .clear)
        XCTAssertEqual(model.peekCover.lift, .painted)
        XCTAssertNil(engine.onFirstPaint, "the engine stops looking")
        XCTAssertNil(model.peekCoverTimer)
    }

    func testTheCoverLiftsAtItsLimitSoASlowPageStillShows() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        model.peekPageShown(engineID: id)
        pass(PeekPageCover.limit - 0.1, model)
        XCTAssertEqual(model.peekCoverPhase, .loading)
        pass(0.1, model)
        XCTAssertEqual(model.peekCoverPhase, .clear)
        XCTAssertEqual(model.peekCover.lift, .limit)
        XCTAssertNil(engine.onFirstPaint)
    }

    func testACommittedPageThatNeverReportsAPaintShowsAfterTheGrace() throws {
        let model = makeModel()
        let (id, _) = try openPeek(model)
        model.peekPageShown(engineID: id)
        model.peekPageNavigated(engineID: id, url: link, isLoading: true)
        pass(PeekPageCover.paintGrace - 0.1, model)
        XCTAssertEqual(model.peekCoverPhase, .loading)
        pass(0.1, model)
        XCTAssertEqual(model.peekCoverPhase, .clear)
        XCTAssertEqual(model.peekCover.lift, .paintGrace)
    }

    func testAnEngineThatCannotReportAPaintShowsItsPageSoonAfterTheCommit() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        engine.reportsPaint = false
        model.peekPageShown(engineID: id)
        model.peekPageNavigated(engineID: id, url: URL(string: "file:///tmp/a.html"), isLoading: true)
        XCTAssertFalse(model.peekCover.reportsPaint)
        pass(PeekPageCover.unreportedPaintGrace, model)
        XCTAssertEqual(model.peekCoverPhase, .clear)
    }

    func testTheEndOfTheLoadShowsAPageThatDrewNothing() throws {
        let model = makeModel()
        let (id, _) = try openPeek(model)
        model.peekPageShown(engineID: id)
        model.peekPageNavigated(engineID: id, url: link, isLoading: true)
        pass(0.5, model)
        model.peekPageNavigated(engineID: id, url: link, isLoading: false)
        XCTAssertEqual(model.peekCoverPhase, .loading)
        pass(PeekPageCover.settledGrace, model)
        XCTAssertEqual(model.peekCoverPhase, .clear)
        XCTAssertEqual(model.peekCover.lift, .loadEnded)
    }

    func testAPageThatPaintsAtOnceShowsWithNoCover() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        model.peekPageNavigated(engineID: id, url: link, isLoading: true)
        engine.onFirstPaint?()
        model.peekPageShown(engineID: id)
        XCTAssertEqual(model.peekCoverPhase, .clear, "a cached page is there when the card is full size")
        XCTAssertNil(model.peekCoverTimer)
    }

    func testAPromptOfThePeeksPageIsNeverCovered() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        model.peekPageShown(engineID: id)
        pass(PeekPageCover.indicatorDelay, model)
        XCTAssertEqual(model.peekCoverShown, .loading)

        engine.pagePrompts.presentDialog(
            JavaScriptDialogRequest(id: 1, kind: .confirm, message: "Sign in first?", origin: "https://peek.test")
        ) { _ in }
        XCTAssertTrue(engine.pagePrompts.hasPendingPrompt)
        XCTAssertEqual(model.peekCoverShown, .clear, "the prompt is drawn on the page and must be seen")
        XCTAssertEqual(model.peekCoverPhase, .loading)

        engine.pagePrompts.answerDialog(accept: true)
        XCTAssertEqual(model.peekCoverShown, .loading, "answered with nothing drawn yet: covered again")
    }

    func testAnotherPeeksEventsDoNotTouchThisCover() throws {
        let model = makeModel()
        let (id, _) = try openPeek(model)
        model.peekPageShown(engineID: id)
        let stale = UUID()
        model.peekPagePainted(engineID: stale)
        model.peekPageNavigated(engineID: stale, url: link, isLoading: false)
        model.peekPageShown(engineID: stale)
        XCTAssertEqual(model.peekCoverPhase, .plain)
        XCTAssertNil(model.peekCover.loadEndedAt)
        XCTAssertFalse(model.peekCover.isLifted)
    }

    func testClosingThePeekEndsItsCover() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        model.peekPageShown(engineID: id)
        XCTAssertNotNil(model.peekCoverTimer)

        model.dismissPeek()

        XCTAssertNil(engine.onFirstPaint, "a closed Peek's engine is not asked any more")
        XCTAssertNil(model.peekCoverTimer)
        XCTAssertEqual(model.peekCoverPhase, .clear)
        XCTAssertEqual(model.peekCover, PeekPageCover())
        // A late report from the closed Peek changes nothing.
        model.peekPagePainted(engineID: id)
        model.refreshPeekCover()
        XCTAssertEqual(model.peekCover, PeekPageCover())
    }

    func testAPeekMovedIntoATabStopsItsCover() throws {
        let model = makeModel()
        model.showPeek(url: link)
        let session = try XCTUnwrap(model.peekSession)
        model.peekPageShown(engineID: session.engineID)
        XCTAssertEqual(model.peekCoverPhase, .plain)

        XCTAssertTrue(model.performPeekAction(.expandToTab))

        XCTAssertNil(model.peekCoverTimer)
        XCTAssertEqual(model.peekCoverPhase, .clear)
    }

    func testEachNewPeekStartsCovered() throws {
        let model = makeModel()
        let (id, engine) = try openPeek(model)
        model.peekPageShown(engineID: id)
        engine.onFirstPaint?()
        XCTAssertEqual(model.peekCoverPhase, .clear)

        let (second, _) = try openPeek(model)
        XCTAssertNotEqual(second, id)
        XCTAssertEqual(model.peekCoverPhase, .plain)
        XCTAssertFalse(model.peekCover.isLifted)
        XCTAssertNil(model.peekCover.shownAt)
    }

    func testTheShellWiresTheEnginesCommitsToTheCover() throws {
        let model = makeModel()
        model.showPeek(url: link)
        let session = try XCTUnwrap(model.peekSession)
        XCTAssertEqual(model.peekCoverPhase, .plain, "showPeek starts the cover")
        let reporting = try XCTUnwrap(model.peekEngine as? NavigationCommitReporting)

        // A new engine's empty first document is not the Peek's page.
        reporting.onNavigationCommit?(URL(string: "about:blank"), "about:blank")
        XCTAssertNil(model.peekCover.committedAt)
        XCTAssertNil(model.peekCover.loadEndedAt)

        reporting.onNavigationCommit?(link, "Page")
        XCTAssertTrue(model.peekCover.committedAt != nil || model.peekCover.loadEndedAt != nil,
                      "the page's commit or the end of its load reaches the cover")
    }

    func testTheCoverWakesItselfForTheIndicator() throws {
        let model = makeModel()
        let (id, _) = try openPeek(model)
        model.peekPageShown(engineID: id)
        XCTAssertEqual(model.peekCoverPhase, .plain)
        XCTAssertNotNil(model.peekCoverTimer)
        // The timer the model set for the indicator's delay fires by itself.
        now += PeekPageCover.indicatorDelay
        let shown = expectation(description: "the indicator shows with no event")
        func poll() {
            if model.peekCoverPhase == .loading { shown.fulfill() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll) }
        }
        poll()
        wait(for: [shown], timeout: 10)
        XCTAssertNotNil(model.peekCoverTimer, "and the next wake-up is set for the cover's lift")
    }
}
