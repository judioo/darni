import Combine
import Observation
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// A capture's error as the engine's is: it knows why it failed, and reading it off the main
/// thread is what ended Darni 2326 (the engine's status name CHECKs the main thread).
private final class RecordingCaptureError: Error, CaptureFailureReporting, LocalizedError {
    let failure: CaptureFailure
    private(set) var readOnMainThread: [Bool] = []
    private(set) var textAsked = false

    init(_ failure: CaptureFailure) { self.failure = failure }

    var captureFailure: CaptureFailure {
        readOnMainThread.append(Thread.isMainThread)
        return failure
    }

    var errorDescription: String? {
        textAsked = true
        return "the engine’s own words"
    }
}

/// A page whose capture the test decides. It answers from another thread, as an engine's
/// callback resumes a continuation.
private final class CaptureTestEngine: WebEngine {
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
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}

    var result: Result<Data, Error> = .success(Data())
    private(set) var scopes: [CaptureScope] = []

    func captureSnapshot(scope: CaptureScope) async throws -> Data {
        scopes.append(scope)
        let result = self.result
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(with: result) }
        }
    }
}

final class EngineStatusNameTests: XCTestCase {
    func testEveryStatusTheEngineHasKeepsItsName() {
        // rearc_engine_abi.h, `ReArcStatus`: REARC_OK = 0 … REARC_TIMEOUT = 18.
        let expected: [Int32: String] = [
            0: "ok", 1: "tab_not_found", 2: "window_not_found", 3: "profile_not_found", 4: "not_found", 5: "invalid_url",
            6: "invalid_argument", 7: "invalid_state", 8: "engine_not_ready", 9: "version_mismatch", 10: "unsupported",
            11: "busy", 12: "already_attached", 13: "stale_attachment", 14: "too_large", 15: "cancelled", 16: "internal",
            17: "script_error", 18: "timeout",
        ]
        XCTAssertEqual(EngineStatusName.names.count, expected.count)
        for (code, name) in expected { XCTAssertEqual(EngineStatusName.name(code), name) }
    }

    func testAStatusNobodyKnowsHasANameToo() {
        XCTAssertEqual(EngineStatusName.name(19), "unknown (19)")
        XCTAssertEqual(EngineStatusName.name(-1), "unknown (-1)")
        XCTAssertEqual(EngineStatusName.name(4242), "unknown (4242)")
        XCTAssertEqual(EngineStatusName.name(.max), "unknown (2147483647)")
        XCTAssertEqual(EngineStatusName.name(.min), "unknown (-2147483648)")
    }

    func testANameIsThereOnAnyThread() {
        let answered = expectation(description: "names off the main thread")
        var names: [String] = []
        DispatchQueue.global().async {
            XCTAssertFalse(Thread.isMainThread)
            names = [EngineStatusName.name(14), EngineStatusName.name(99)]
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(names, ["too_large", "unknown (99)"])
    }

    /// The engine's `ReArcStatusName` CHECKs the main thread, and a failed CHECK ends the browser.
    /// The shell's one way to a status name is its own table.
    func testTheShellNeverAsksTheEngineForAStatusName() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var callers: [String] = [], swiftFiles = 0
        var runtime = ""
        for case let file as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
            swiftFiles += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent == "ChromiumRuntime.swift" { runtime = text }
            // The self-test alone may: it compares the engine's names with the table, on the main thread.
            if text.contains("ReArcStatusName("), file.lastPathComponent != "ChromiumSelfTest.swift" {
                callers.append(file.lastPathComponent)
            }
        }
        XCTAssertGreaterThan(swiftFiles, 100, "the sources were read")
        XCTAssertEqual(callers, [], "these call the engine's ReArcStatusName")
        XCTAssertTrue(runtime.contains("var rearcName: String { EngineStatusName.name(self) }"), "rearcName reads the shell's table")
    }
}

final class CaptureFailureTests: XCTestCase {
    func testAnEngineStatusBecomesAReason() {
        XCTAssertEqual(CaptureFailure(engineStatus: 14), .tooLarge)
        XCTAssertEqual(CaptureFailure(engineStatus: 10), .unsupported)
        XCTAssertEqual(CaptureFailure(engineStatus: 15), .pageChanged)
        XCTAssertEqual(CaptureFailure(engineStatus: 1), .noPage)
        XCTAssertEqual(CaptureFailure(engineStatus: 8), .noPage)
        XCTAssertEqual(CaptureFailure(engineStatus: 16), .other)
        XCTAssertEqual(CaptureFailure(engineStatus: 11), .other)
        XCTAssertEqual(CaptureFailure(engineStatus: 99), .other, "a status nobody knows is still a failure with words")
        XCTAssertEqual(CaptureFailure(engineStatus: -7), .other)
    }

    func testTheWordsAreDarnisAndSayWhichCapture() {
        XCTAssertEqual(CaptureFailure.tooLarge.message(scope: .fullPage), "This page is too long to capture in full")
        XCTAssertEqual(CaptureFailure.tooLarge.message(scope: .visible), "This page is too large to capture")
        for failure in [CaptureFailure.tooLarge, .unsupported, .pageChanged, .noPage, .other] {
            for scope in CaptureScope.allCases {
                let message = failure.message(scope: scope)
                XCTAssertFalse(message.isEmpty)
                for word in ["engine", "snapshot", "ReArc", "too_large", "unknown", "_"] {
                    XCTAssertFalse(message.localizedCaseInsensitiveContains(word), "“\(message)” has “\(word)”")
                }
            }
        }
    }

    func testAnErrorThatSaysNothingIsStillAFailureWithWords() {
        struct Plain: Error {}
        XCTAssertEqual(CaptureFailure(Plain()), .other)
        XCTAssertEqual(CaptureFailure(CocoaError(.fileWriteNoPermission)), .other)
        XCTAssertEqual(CaptureFailure(PageCaptureError.imageFailed), .other)
        XCTAssertEqual(CaptureFailure(RecordingCaptureError(.unsupported)), .unsupported)
    }
}

/// Capture Full Page and Capture Visible Area through the model, as the site controls panel,
/// the Library, the menus and the command bar run them: `Task { await model.performCapture(…) }`.
final class CaptureShellTests: XCTestCase {
    private func makeModel() -> (model: BrowserViewModel, engine: CaptureTestEngine) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-capture-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let tab = store.addTab(kind: .today, title: "Long read", url: URL(string: "https://long.test/article")!)
        let engine = CaptureTestEngine()
        engine.currentURL = tab.url
        engine.pageTitle = "Long read"
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        return (model, engine)
    }

    /// Runs the capture from a task with no actor, off the main thread, and waits for it.
    private func capture(_ model: BrowserViewModel, _ scope: CaptureScope) {
        let done = expectation(description: "capture \(scope.rawValue)")
        Task.detached {
            await model.performCapture(scope: scope)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }

    /// The owner's crash of 2026-12-07 (Darni 2326): a page too long for one snapshot.
    func testAFullPageCaptureThatFailsSaysSoInAToastAndReadsTheErrorOnTheMainThread() {
        let (model, engine) = makeModel()
        let error = RecordingCaptureError(.tooLarge)
        engine.result = .failure(error)

        capture(model, .fullPage)

        XCTAssertEqual(engine.scopes, [.fullPage])
        XCTAssertEqual(error.readOnMainThread, [true], "the error was read once, on the main thread")
        XCTAssertFalse(error.textAsked, "the error's own text is not what the person reads")
        XCTAssertEqual(model.toast?.message, "This page is too long to capture in full")
        XCTAssertEqual(model.toast?.systemImage, "exclamationmark.triangle")
        XCTAssertTrue(model.store.captures.isEmpty, "nothing is added to the Library")
        XCTAssertFalse(model.isCapturePreviewPresented)
        XCTAssertNil(model.lastCapturePreview)
    }

    func testEveryReasonHasItsToastForBothCaptures() {
        for failure in [CaptureFailure.tooLarge, .unsupported, .pageChanged, .noPage, .other] {
            for scope in CaptureScope.allCases {
                let (model, engine) = makeModel()
                engine.result = .failure(RecordingCaptureError(failure))
                capture(model, scope)
                XCTAssertEqual(model.toast?.message, failure.message(scope: scope))
                XCTAssertTrue(model.store.captures.isEmpty)
            }
        }
    }

    func testAnErrorWithNoReasonIsAToastTooNotItsOwnText() {
        let (model, engine) = makeModel()
        engine.result = .failure(CocoaError(.fileWriteNoPermission))
        capture(model, .visible)
        XCTAssertEqual(model.toast?.message, "The capture could not be made")
    }

    func testACaptureThatWorksChangesTheModelOnTheMainThread() throws {
        let (model, engine) = makeModel()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        engine.result = .success(png)
        var changedOnMainThread: [Bool] = []
        withObservationTracking { _ = model.lastCapturePreview } onChange: { changedOnMainThread.append(Thread.isMainThread) }

        capture(model, .fullPage)

        XCTAssertEqual(changedOnMainThread, [true], "the capture's card was set on the main thread")
        let record = try XCTUnwrap(model.store.captures.first)
        XCTAssertEqual(model.store.captures.count, 1)
        XCTAssertEqual(record.scope, .fullPage)
        XCTAssertEqual(record.sourceTitle, "Long read")
        XCTAssertEqual(model.lastCapturePreview, record)
        XCTAssertTrue(model.isCapturePreviewPresented)
        XCTAssertNil(model.toast, "no toast for a capture that worked")
        XCTAssertEqual(model.captureFileStore.loadPNG(for: record), png)
        model.deleteCapture(record)
    }

    func testCaptureInPortraitModeThatFailsIsAToastToo() {
        let (model, engine) = makeModel()
        let error = RecordingCaptureError(.pageChanged)
        engine.result = .failure(error)
        let done = expectation(description: "portrait")
        Task.detached {
            await model.capturePortrait()
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(error.readOnMainThread, [true])
        XCTAssertEqual(model.toast?.message, "The page changed while capturing")
    }
}
