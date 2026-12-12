import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

private let saysArticle = "{\"article\":true}"

/// The reader button after a reload, after an unload and a reopening, and on a
/// page too busy to answer (1615 clips, point 2: the button was missing on an
/// article whose tab had been unloaded and opened again, ⌘R did not bring it
/// back, and View › Show Reader did).
///
/// An address used to be asked once for as long as its tab showed it, by a look
/// nobody waited for. Now every load is looked at afresh, a look that learned
/// nothing is repeated, and a look that belongs to a document that has gone
/// notes nothing.
@MainActor
final class ReaderLookAgainTests: XCTestCase {
    private static let yes = saysArticle, no = "{\"article\":false}"

    /// A tab's engine that answers the reader's question from a list, one answer for each
    /// ask: text is the script's answer, nil a time-out. With the list empty it gives
    /// `then`. It can be loading, reloaded and discarded, as Chromium's is.
    private final class LookEngine: WebEngine, TabDiscarding, ReaderScriptEvaluating {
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
        var isDiscarded = false
        var discardAnswer = DiscardOutcome.discarded
        /// A load asked for that has not committed: the address is the new one, the document the old.
        var hasPendingLoad = false

        var answers: [String?]
        var then: String?
        private(set) var asked = 0
        /// Set: every ask waits here until `release` is called.
        var holds = false
        private var held: [CheckedContinuation<Void, Never>] = []
        struct TimedOut: Error {}

        init(url: URL, answers: [String?] = [], then: String? = saysArticle) {
            currentURL = url
            self.answers = answers
            self.then = then
        }

        func load(_ url: URL) { currentURL = url; isDiscarded = false }
        func reload(ignoringCache: Bool) { isLoading = true }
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
        func discard() -> DiscardOutcome {
            if discardAnswer == .discarded { isDiscarded = true }
            return discardAnswer
        }

        @MainActor
        func evaluateReaderScript(_ source: String, timeoutMS: UInt32) async throws -> String {
            asked += 1
            let answer = answers.isEmpty ? then : answers.removeFirst()
            if holds { await withCheckedContinuation { held.append($0) } }
            guard let answer else { throw TimedOut() }
            return answer
        }

        var waiting: Int { held.count }

        func release() {
            let all = held
            held = []
            for one in all { one.resume() }
        }
    }

    private let url = URL(string: "https://news.example/features/the-tide-mill/")!

    private func makeCenter() -> ReaderCenter {
        ReaderCenter(defaults: UserDefaults(suiteName: "darni-reader-look-\(UUID().uuidString)")!)
    }

    private func makeModel() -> (model: BrowserViewModel, tab: Tab, engine: LookEngine) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-reader-look-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-reader-look-\(UUID().uuidString)")!
        model.reader.lookRetry = .milliseconds(1)
        let tab = store.addTab(kind: .today, title: "The Tide Mill", url: url)
        let engine = LookEngine(url: url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        return (model, tab, engine)
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
                      until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: An address asked for, before its page

    /// The person asks for an address: the tab shows it at once, the document is still the
    /// page before, and the engine does not say "loading" yet (Chromium gets the load on a
    /// later turn). A look in that moment asks nothing, so the old document is never judged
    /// under the new address; nothing opens by itself and no hint shows. Once the page has
    /// come it is asked. (Found 2026-12-12 with the real views, docs/releases/next/reader-detect-fix.md.)
    func testAPageWhoseLoadHasNotCommittedIsNotAsked() async throws {
        let (model, tab, engine) = makeModel()
        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [])
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        XCTAssertEqual(engine.asked, 1)
        model.toast = nil

        // The next address is asked for: shown at once, not loading yet, the old article still the document.
        let next = URL(string: "https://news.example/about/")!
        engine.currentURL = next
        engine.hasPendingLoad = true
        engine.then = saysArticle // what the old document would answer
        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [])
        XCTAssertEqual(engine.asked, 1, "the old document was asked under the new address")
        XCTAssertEqual(model.reader.availability(for: tab.id, url: next), .unknown)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertNil(model.toast)

        // Its page has come, and is no article.
        engine.hasPendingLoad = false
        engine.then = Self.no
        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [])
        XCTAssertEqual(model.reader.availability(for: tab.id, url: next), .notArticle)
        XCTAssertGreaterThan(engine.asked, 1)
    }

    // MARK: A reload

    /// ⌘R on an article: the button stays while the page loads, and the page is asked again when it has.
    func testAReloadAsksThePageAgainAndTheButtonStaysMeanwhile() async throws {
        let (model, tab, engine) = makeModel()
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        XCTAssertEqual(engine.asked, 1)
        // Looked at again with nothing changed: not asked twice.
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 1)

        engine.reload(ignoringCache: false)
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 1, "a page that is loading is not asked")
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available, "the button blinked off for the reload")
        XCTAssertTrue(model.reader.wantsLook(for: tab.id, url: url))

        engine.isLoading = false
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 2, "the reloaded page was not asked")
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        XCTAssertFalse(model.reader.wantsLook(for: tab.id, url: url))
    }

    /// A page judged "not an article" before it had built itself is judged again after ⌘R.
    func testAReloadGivesAPageJudgedTooEarlyItsButton() async throws {
        let (model, tab, engine) = makeModel()
        engine.answers = [Self.no, Self.no]
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .notArticle)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        XCTAssertFalse(model.canToggleReader(in: model.store.keyWindowID))

        engine.reload(ignoringCache: false)
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .unknown, "the old answer is the old document's")
        engine.isLoading = false
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
    }

    /// The reloaded page says it is no article (twice): the button goes. Not answering takes nothing away.
    func testAfterAReloadOnlyANoTakesTheButtonAway() async throws {
        let (model, tab, engine) = makeModel()
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        engine.isLoading = true
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        engine.isLoading = false
        engine.answers = [nil, nil, nil]
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 1 + ReaderScripts.detectionMaxAsks)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available, "a page too busy to answer lost its button")
        XCTAssertTrue(model.reader.wantsLook(for: tab.id, url: url), "and is asked again")

        engine.answers = [Self.no, Self.no]
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .notArticle)
    }

    // MARK: An unload and a reopening

    /// Chromium discards the page in place: the engine stays. Choosing the tab again reloads
    /// it, and the page that comes is asked.
    func testATabUnloadedInPlaceAndOpenedAgainIsAskedAgain() async throws {
        let (model, tab, engine) = makeModel()
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)

        model.unloadTab(tab.id)
        XCTAssertTrue(engine.isDiscarded)
        XCTAssertTrue(model.isTabUnloaded(tab.id))
        XCTAssertTrue(model.reader.wantsLook(for: tab.id, url: url), "the unloaded page's answer was kept as the next page's")
        // Unloaded: looked at, not asked.
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 1)

        // Chosen again: the engine reloads its page.
        engine.isDiscarded = false
        engine.isLoading = true
        model.selectTab(tab.id)
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        engine.isLoading = false
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, 2)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
    }

    /// A look still running when the tab is unloaded was the old page's: whatever it brings
    /// back, the reopened page starts unknown and is asked itself.
    func testALookRunningWhenTheTabIsUnloadedNotesNothing() async throws {
        let (model, tab, engine) = makeModel()
        engine.holds = true
        engine.answers = [Self.no]
        let old = Task { @MainActor in await model.lookForReaderArticle(forPage: tab.id, engine: engine) }
        try await wait("the page to be asked") { engine.waiting == 1 }
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .checking)

        model.unloadTab(tab.id)
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .unknown, "left as being asked, for good")
        engine.isDiscarded = false
        engine.holds = false
        // The reopened page is asked, and says it is an article, before the old look ends.
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        engine.release()
        await old.value
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available, "the old page's \"no\" was noted for the new page")
        XCTAssertEqual(engine.asked, 2, "the old look went on asking")
    }

    /// WebKit, and a discard Chromium refuses for good, drop the engine: everything known of the tab goes with it.
    func testATabWhoseEngineWasDroppedIsAskedAgainWithItsNewEngine() async throws {
        let (model, tab, engine) = makeModel()
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        model.releaseEngine(for: tab.id)
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .unknown)
        let next = LookEngine(url: url)
        model.engineHost.adopt(next, for: tab, profileID: model.profileID(for: tab))
        await model.lookForReaderArticle(forPage: tab.id, engine: next)
        XCTAssertEqual(next.asked, 1)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: next), .available)
    }

    // MARK: A page too busy to answer

    /// The article opened again after an unload answered none of the first look's asks. It
    /// used to stay without a button; now it is asked again while it is the page shown.
    func testAPageThatDidNotAnswerIsAskedAgainUntilItDoes() async throws {
        let (model, tab, engine) = makeModel()
        engine.answers = Array(repeating: nil, count: ReaderScripts.detectionMaxAsks + 1)
        await model.lookForReaderArticle(forPage: tab.id, engine: engine)
        XCTAssertEqual(engine.asked, ReaderScripts.detectionMaxAsks)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        XCTAssertTrue(model.reader.wantsLook(for: tab.id, url: url))
        XCTAssertTrue(model.canToggleReader(in: model.store.keyWindowID), "View › Show Reader stays on for a page that may be an article")

        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [.milliseconds(5), .milliseconds(5), .milliseconds(5)])
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        // One more silent ask, then the answer; no look after it.
        XCTAssertEqual(engine.asked, ReaderScripts.detectionMaxAsks + 2)
    }

    func testLookingAgainStopsAfterItsPausesAndWhenThePageAnswers() async throws {
        let (model, tab, engine) = makeModel()
        engine.then = nil
        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [.milliseconds(2), .milliseconds(2)])
        XCTAssertEqual(engine.asked, 3 * ReaderScripts.detectionMaxAsks, "one look, and one after each pause")
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .unknown)

        // A page that answers at once is looked at once.
        let (other, otherTab, answering) = makeModel()
        await other.keepLookingForReaderArticle(forPage: otherTab.id, engine: answering, pauses: [.milliseconds(2), .milliseconds(2)])
        XCTAssertEqual(answering.asked, 1)
        XCTAssertEqual(other.readerButtonState(for: otherTab, engine: answering), .available)
    }

    /// The button's own look ends with its task (its page changed): nothing goes on asking a page nobody shows.
    func testLookingAgainEndsWhenItsTaskIsCancelled() async throws {
        let (model, tab, engine) = makeModel()
        engine.then = nil
        let looking = Task { @MainActor in
            await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [.seconds(30), .seconds(30)])
        }
        try await wait("the first look") { engine.asked == ReaderScripts.detectionMaxAsks }
        looking.cancel()
        await looking.value
        XCTAssertEqual(engine.asked, ReaderScripts.detectionMaxAsks)
    }

    /// The page view's task restarts mid-look (its page's key changed: a commit flips the address or
    /// the loading flag; 12-01, the 159 RC self-test). The cancelled look learns nothing, and the
    /// new task waits for it instead of finding the page "checking" and giving up, then asks the
    /// page itself: what a person sees is decided.
    func testANewLookWaitsForTheLookItsTaskCancelledThenAsks() async throws {
        let (model, tab, engine) = makeModel()
        engine.then = Self.no
        engine.holds = true
        let first = Task { @MainActor in await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: []) }
        try await wait("the first look asking the page") { engine.waiting == 1 }
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .checking)
        first.cancel()
        let second = Task { @MainActor in await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: []) }
        try await Task.sleep(nanoseconds: 30_000_000)
        engine.holds = false
        engine.release()
        await first.value
        await second.value
        XCTAssertEqual(model.reader.availability(for: tab.id, url: url), .notArticle)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        XCTAssertGreaterThan(engine.asked, 1, "the new look asked the page itself")
    }

    /// The wait ends with its own task, and at its limit.
    func testWaitingForALookInProgressEndsWithItsTaskAndAtItsLimit() async throws {
        let (model, tab, engine) = makeModel()
        engine.holds = true
        let first = Task { @MainActor in await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: []) }
        try await wait("the first look asking the page") { engine.waiting == 1 }
        let started = Date()
        let waiting = Task { @MainActor in await model.waitForLookInProgress(forPage: tab.id, engine: engine) }
        try await Task.sleep(nanoseconds: 30_000_000)
        waiting.cancel()
        await waiting.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "a cancelled wait ends at once")
        let bounded = Date()
        await model.waitForLookInProgress(forPage: tab.id, engine: engine, limit: .milliseconds(100))
        XCTAssertLessThan(Date().timeIntervalSince(bounded), 2, "the wait ends at its limit")
        XCTAssertGreaterThan(BrowserViewModel.checkingWaitLimit, .seconds(20))
        XCTAssertLessThan(BrowserViewModel.checkingWaitLimit, .seconds(60))
        first.cancel()
        engine.release()
        await first.value
    }

    func testThePausesBetweenLooksAreSecondsNotMinutes() {
        XCTAssertFalse(ReaderScripts.lookAgainAfter.isEmpty)
        XCTAssertLessThanOrEqual(ReaderScripts.lookAgainAfter[0], .seconds(5))
        XCTAssertLessThanOrEqual(ReaderScripts.lookAgainAfter.reduce(.zero, +), .seconds(60))
    }

    // MARK: A look always ends

    /// An engine dropped with a script still running may never answer: the look ends by itself.
    func testAnEngineThatNeverAnswersDoesNotHoldALookForGood() async throws {
        let engine = LookEngine(url: url)
        engine.holds = true
        let started = Date()
        let answer = await ReaderCenter.answer(of: engine, to: "1", timeoutMS: 50, grace: .milliseconds(50))
        XCTAssertNil(answer)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        // The late answer goes nowhere.
        engine.release()
        try await Task.sleep(nanoseconds: 50_000_000)
        // An engine that answers in time gives its answer.
        let quick = LookEngine(url: url)
        let given = await ReaderCenter.answer(of: quick, to: "1", timeoutMS: 50, grace: .milliseconds(50))
        XCTAssertEqual(given, Self.yes)
    }

    // MARK: The centre alone

    func testWhatIsKnownIsAskedAgainAfterALoadAndForgottenWithTheTab() async throws {
        let center = makeCenter()
        let tab = UUID()
        let engine = LookEngine(url: url)
        await center.detect(tabID: tab, url: url, engine: engine, retryAfter: .zero)
        center.pageReloading(tabID: tab)
        XCTAssertEqual(center.availability(for: tab, url: url), .article)
        XCTAssertTrue(center.wantsLook(for: tab, url: url))
        // Another address is always to be asked; one that is no web page never.
        XCTAssertTrue(center.wantsLook(for: tab, url: URL(string: "https://news.example/other")!))
        XCTAssertFalse(center.wantsLook(for: tab, url: URL(string: "file:///a.html")!))
        XCTAssertFalse(center.wantsLook(for: tab, url: nil))
        center.forget(tabID: tab)
        XCTAssertEqual(center.availability(for: tab, url: url), .unknown)
        XCTAssertTrue(center.wantsLook(for: tab, url: url))
    }
}
