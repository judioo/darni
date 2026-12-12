import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

private typealias Tab = SidebarModel.Tab

/// A page that answers Capture: a fixed viewport picture, left half red and
/// right half blue, and one element's rectangle for click-to-capture.
private final class SnapshotEngine: WebEngine, PageElementLocating {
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
    let viewport: Data
    var element: PageElementRect?

    init(url: URL, title: String, viewport: Data) {
        currentURL = url
        pageTitle = title
        self.viewport = viewport
    }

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
    func captureSnapshot(scope: CaptureScope) async throws -> Data { viewport }
    func captureElementBounds(atFractionX x: Double, y: Double) async -> PageElementRect? { element }
}

/// Messages and Markup as the tests say: it records what it was handed.
private final class FakeCaptureSharing: CaptureSharing {
    var available: Set<CaptureShareService> = Set(CaptureShareService.allCases)
    var accepts = true
    var handed: [(service: CaptureShareService, file: URL, data: Data?)] = []
    var completion: (([Any]?) -> Void)?

    func isAvailable(_ service: CaptureShareService) -> Bool { available.contains(service) }

    func perform(_ service: CaptureShareService, file: URL, window: NSWindow?, completion: @escaping ([Any]?) -> Void) -> Bool {
        guard accepts, available.contains(service) else { return false }
        handed.append((service, file, try? Data(contentsOf: file)))
        self.completion = completion
        return true
    }
}

private final class FakeDestinationChooser: CaptureDestinationChoosing {
    var answer: URL?
    var suggested: [String] = []

    func chooseDestination(suggestedName: String, in window: NSWindow?, completion: @escaping (URL?) -> Void) {
        suggested.append(suggestedName)
        completion(answer)
    }
}

/// The area capture's menu (owner's report of 2026-12-07: Darni's centred
/// card was "not the same as Arc and far less functional").
@MainActor
final class CaptureResultMenuShellTests: XCTestCase {
    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darni-capture-menu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private struct Fixture {
        let model: BrowserViewModel
        let engine: SnapshotEngine
        let tab: Tab
        let window: SidebarWindowID
        let sharing: FakeCaptureSharing
        let chooser: FakeDestinationChooser
        let pasteboard: NSPasteboard
    }

    private func png(width: Int, height: Int, split: Bool = true) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0 ..< width {
            for y in 0 ..< height {
                let red = split ? x < width / 2 : false
                rep.setColor(red ? NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1) : NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1),
                             atX: x, y: y)
            }
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func size(of data: Data) -> (Int, Int)? {
        CaptureImaging.cgImage(data).map { ($0.width, $0.height) }
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: scratch.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-capture-menu-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-capture-menu-links-\(UUID().uuidString)")!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("darni-capture-menu-\(UUID().uuidString)"))
        model.linkPasteboard = pasteboard
        model.capturePasteboard = pasteboard
        let sharing = FakeCaptureSharing()
        model.captureSharing = sharing
        let chooser = FakeDestinationChooser()
        model.captureDestinationChooser = chooser
        model.captureShareRoot = scratch.appendingPathComponent("shares", isDirectory: true)
        let url = URL(string: "https://food.test/")!
        let engine = SnapshotEngine(url: url, title: "Food | The Test", viewport: try png(width: 40, height: 20))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in engine }
        let window = SidebarWindowID()
        store.registerWindow(window)
        model.windowBecameKey(window)
        let tab = store.addTab(kind: .today, title: "Food", url: url)
        store.selectTab(tab.id)
        return Fixture(model: model, engine: engine, tab: tab, window: window, sharing: sharing, chooser: chooser, pasteboard: pasteboard)
    }

    /// A drag over the right half's top half: the capture is that 20×10 blue piece.
    private func captureArea(_ f: Fixture) async throws -> PageCaptureResult {
        XCTAssertNil(f.model.beginPageCapture(in: f.window))
        await f.model.completePageCapture(region: CaptureRect(x: 0.5, y: 0, width: 0.5, height: 0.5), clickAt: nil)
        return try XCTUnwrap(f.model.pageCaptureResult, "the capture stays on the page with its menu")
    }

    func testAnAreaCaptureStaysWhereItWasTakenNotInACentredCard() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        XCTAssertNil(f.model.pageCaptureSession, "the drag overlay has gone")
        XCTAssertFalse(f.model.isCapturePreviewPresented, "no centred card")
        XCTAssertNil(f.model.lastCapturePreview)
        XCTAssertEqual(result.region, CaptureRect(x: 0.5, y: 0, width: 0.5, height: 0.5), "drawn where it was taken")
        XCTAssertEqual(result.tabID, f.tab.id)
        XCTAssertEqual(result.window, f.window)
        XCTAssertEqual(result.record.detail, .region)
        XCTAssertEqual(result.record.sourceTitle, "Food | The Test")
        XCTAssertTrue(size(of: result.png).map { $0 == (20, 10) } ?? false, "the cropped piece")
        XCTAssertTrue(f.model.store.captures.isEmpty, "nothing is in the Library until Save to Library")
        XCTAssertTrue(f.model.captureResultShows(result, in: f.window))
        XCTAssertFalse(f.model.captureResultShows(result, in: SidebarWindowID()), "only in its own window")
        XCTAssertTrue(f.model.holdsQuestionForOtherApps, "the menu waits for the person")
    }

    /// `completePageCapture` is on the main actor (main's crash fix,
    /// 37c64102c): called from another thread, the capture and its menu are
    /// still shown on the main thread. Before that, the shown capture changed
    /// on the cooperative pool and the full suite crashed in the store's
    /// observation cells.
    func testTheCaptureIsShownOnTheMainThread() async throws {
        final class Seen { var onMain: Bool? }
        let f = try makeFixture()
        let seen = Seen()
        XCTAssertNil(f.model.beginPageCapture(in: f.window))
        withObservationTracking { _ = f.model.pageCaptureResult } onChange: { seen.onMain = Thread.isMainThread }
        let model = f.model
        await Task.detached {
            await model.completePageCapture(region: CaptureRect(x: 0, y: 0, width: 0.5, height: 0.5), clickAt: nil)
        }.value
        XCTAssertNotNil(f.model.pageCaptureResult)
        XCTAssertEqual(seen.onMain, true)
    }

    func testAClickedElementIsCapturedAndKeepsItsPlace() async throws {
        let f = try makeFixture()
        f.engine.element = PageElementRect(bounds: ElementBounds(x: 0, y: 0, width: 50, height: 25), viewportWidth: 100, viewportHeight: 50)
        XCTAssertNil(f.model.beginPageCapture(in: f.window))
        await f.model.completePageCapture(region: nil, clickAt: (x: 0.1, y: 0.1))
        let result = try XCTUnwrap(f.model.pageCaptureResult)
        XCTAssertEqual(result.region, CaptureRect(x: 0, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(result.record.detail, .element)
    }

    func testSaveToLibraryStoresTheCaptureOnceAndCloses() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        XCTAssertEqual(f.model.storeCaptureResult(), result.record)
        XCTAssertEqual(f.model.storeCaptureResult(), result.record, "a second store is the same capture")
        XCTAssertEqual(f.model.store.captures.count, 1)
        f.model.performCaptureResultAction(.saveToLibrary)
        XCTAssertEqual(f.model.store.captures.map(\.id), [result.record.id], "still one")
        XCTAssertEqual(f.model.captureFileStore.loadPNG(for: result.record), result.png, "the PNG is in the Library's folder")
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertEqual(f.model.toast?.message, "Saved to Library")
        f.model.captureFileStore.deletePNG(for: result.record)
    }

    func testCopyPutsThePictureOnThePasteboard() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.model.performCaptureResultAction(.copy)
        XCTAssertEqual(f.pasteboard.data(forType: .png), result.png)
        XCTAssertNotNil(f.pasteboard.data(forType: .tiff), "apps that read TIFF get it too")
        XCTAssertTrue(f.pasteboard.canReadObject(forClasses: [NSImage.self]))
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertEqual(f.model.toast?.message, "Copied")
        XCTAssertTrue(f.model.store.captures.isEmpty, "Copy does not save to the Library")
    }

    func testSaveWritesAPNGWhereThePanelSaysAndCancelKeepsTheMenu() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.chooser.answer = nil
        f.model.performCaptureResultAction(.save)
        XCTAssertEqual(f.chooser.suggested, [CaptureFileName.suggested(title: "Food | The Test", date: result.record.createdAt)])
        XCTAssertTrue(f.chooser.suggested[0].hasSuffix(".png"))
        XCTAssertNotNil(f.model.pageCaptureResult, "Cancel in the panel leaves the capture and its menu")

        // A place that cannot be written: Darni's toast, and the menu stays.
        f.chooser.answer = scratch.appendingPathComponent("no such folder/saved.png")
        f.model.performCaptureResultAction(.save)
        XCTAssertEqual(f.model.toast?.message, CaptureResultProblem.file)
        XCTAssertNotNil(f.model.pageCaptureResult)

        let destination = scratch.appendingPathComponent("saved.png")
        f.chooser.answer = destination
        f.model.performCaptureResultAction(.save)
        XCTAssertEqual(try Data(contentsOf: destination), result.png)
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertTrue(f.model.store.captures.isEmpty)
    }

    func testSendViaIMessageHandsMessagesAPNGFile() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.model.performCaptureResultAction(.sendViaMessages)
        let handed = try XCTUnwrap(f.sharing.handed.first)
        XCTAssertEqual(handed.service, .messages)
        XCTAssertEqual(handed.data, result.png)
        XCTAssertEqual(handed.file.pathExtension, "png")
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: handed.file.path), "Messages may still read the file")
        XCTAssertEqual(CaptureShareService.messages.name, .composeMessage)
        try? FileManager.default.removeItem(at: handed.file.deletingLastPathComponent())
    }

    func testASharingServiceThatRefusesKeepsTheMenuAndSaysSo() async throws {
        let f = try makeFixture()
        _ = try await captureArea(f)
        f.sharing.accepts = false
        f.model.performCaptureResultAction(.sendViaMessages)
        XCTAssertNotNil(f.model.pageCaptureResult)
        XCTAssertEqual(f.model.toast?.message, "Messages can't send this capture")
        f.model.dismissCaptureResult()
    }

    func testRowsTheMacCannotDoAreHidden() throws {
        let f = try makeFixture()
        XCTAssertEqual(f.model.captureResultHiddenActions, [])
        f.sharing.available = []
        XCTAssertEqual(f.model.captureResultHiddenActions, [.sendViaMessages, .edit], "Save to Library always shows")
    }

    func testEditOpensMarkupAndItsPictureReplacesTheCapture() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.model.performCaptureResultAction(.edit)
        let handed = try XCTUnwrap(f.sharing.handed.first)
        XCTAssertEqual(handed.service, .markup)
        XCTAssertEqual(CaptureShareService.markup.name.rawValue, "com.apple.MarkupUI.Markup")
        XCTAssertEqual(f.model.pageCaptureResult?.id, result.id, "the menu stays while Markup is open")

        // Markup gives the edited picture back.
        let edited = try png(width: 20, height: 10, split: true) // half red: the crop was all blue
        f.sharing.completion?([NSImage(data: edited) as Any])
        let afterImage = try XCTUnwrap(f.model.pageCaptureResult)
        XCTAssertNotEqual(afterImage.png, result.png)
        XCTAssertTrue(size(of: afterImage.png).map { $0 == (20, 10) } ?? false)

        // Markup saved over the file and gave nothing back: the file is read.
        _ = f.model.storeCaptureResult()
        f.model.performCaptureResultAction(.edit)
        let second = try XCTUnwrap(f.sharing.handed.last)
        f.sharing.completion?([])
        XCTAssertEqual(f.model.pageCaptureResult?.png, afterImage.png, "Markup closed with no change: the capture is as it was")
        let overwritten = try png(width: 12, height: 6, split: false)
        try overwritten.write(to: second.file)
        f.sharing.completion?([])
        let afterFile = try XCTUnwrap(f.model.pageCaptureResult)
        XCTAssertTrue(size(of: afterFile.png).map { $0 == (12, 6) } ?? false)
        let stored = try XCTUnwrap(f.model.captureFileStore.loadPNG(for: result.record))
        XCTAssertEqual(stored, afterFile.png, "a capture already in the Library is edited there too")

        // A failed edit changes nothing.
        f.sharing.completion?(nil)
        XCTAssertEqual(f.model.pageCaptureResult?.png, afterFile.png)
        f.model.captureFileStore.deletePNG(for: result.record)
        f.model.dismissCaptureResult()
    }

    func testRetakeStartsTheAreaSelectionAgainOnTheSameTab() async throws {
        let f = try makeFixture()
        _ = try await captureArea(f)
        f.model.performCaptureResultAction(.retake)
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertEqual(f.model.pageCaptureSession?.tabID, f.tab.id)
        XCTAssertEqual(f.model.pageCaptureSession?.window, f.window)
    }

    func testNewEaselHoldsTheCaptureAndOpens() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.model.performCaptureResultAction(.newEasel)
        XCTAssertNil(f.model.pageCaptureResult)
        let ref = try XCTUnwrap(f.model.store.allEaselRefs().first)
        let document = try XCTUnwrap(f.model.easelStore.document(id: ref.easelDocumentID))
        XCTAssertEqual(document.title, "Food | The Test")
        XCTAssertEqual(document.blocks.map(\.payload), [.image(captureID: result.record.id)])
        XCTAssertEqual(f.model.store.captures.map(\.id), [result.record.id], "an Easel's picture is a Library capture")
        XCTAssertEqual(f.model.store.selectedEaselRef?.id, ref.id, "the new Easel opens")
        f.model.captureFileStore.deletePNG(for: result.record)
    }

    func testSendToFindsEaselsAndSpacesAndSendsWithoutLeavingThePage() async throws {
        let f = try makeFixture()
        let easel = try XCTUnwrap(f.model.createEasel(title: "Recipes"))
        _ = f.model.createEasel(title: "Recipe notes", note: true)
        let kitchen = f.model.store.addSpace(name: "Kitchen")
        f.model.store.selectTab(f.tab.id)

        XCTAssertEqual(f.model.captureSendTargets(matching: "rec"), [.easel(documentID: easel.easelDocumentID, title: "Recipes")],
                       "Easels, not notes")
        XCTAssertEqual(f.model.captureSendTargets(matching: "KIT"), [.space(id: kitchen.id, name: "Kitchen")])
        XCTAssertTrue(f.model.captureSendTargets(matching: "nothing like it").isEmpty)

        let first = try await captureArea(f)
        f.model.sendCaptureResult(to: .easel(documentID: easel.easelDocumentID, title: "Recipes"))
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertEqual(f.model.easelStore.document(id: easel.easelDocumentID)?.blocks.map(\.payload), [.image(captureID: first.record.id)])
        XCTAssertEqual(f.model.store.selectedTab?.id, f.tab.id, "Darni stays on the page")
        XCTAssertEqual(f.model.toast?.message, "Sent to Recipes")

        let second = try await captureArea(f)
        f.model.sendCaptureResult(to: .space(id: kitchen.id, name: "Kitchen"))
        let made = try XCTUnwrap(f.model.store.allEaselRefs().first { f.model.store.locateEasel($0.id)?.spaceID == kitchen.id })
        XCTAssertEqual(f.model.easelStore.document(id: made.easelDocumentID)?.blocks.map(\.payload), [.image(captureID: second.record.id)],
                       "the space gets a new Easel holding the capture")
        XCTAssertEqual(f.model.store.selectedTab?.id, f.tab.id)
        XCTAssertEqual(f.model.toast?.message, "Sent to Kitchen")
        XCTAssertEqual(Set(f.model.store.captures.map(\.id)), [first.record.id, second.record.id])
        f.model.store.captures.forEach(f.model.captureFileStore.deletePNG(for:))
    }

    // MARK: Return on the row the arrows chose

    // Found on screen 2026-12-07 (2 of 2): "alp", ↓, Return sent the capture
    // to the first match, not the highlighted one. The field writes its
    // unchanged text back on Return, and every write put the highlight on
    // row 0 (the command bar's fault of 2026-11-08,
    // `CommandBarHighlightReturnTests`). The menu is in a borderless window
    // far off screen, never ordered in, and gets its keys through the window
    // as AppKit delivers them.

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func downArrow(in window: NSWindow) throws -> NSEvent {
        try key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window)
    }

    /// The capture's layer in a window nobody sees, its "Send To…" field holding the keyboard of that window.
    private func hostedMenu(_ f: Fixture, _ result: PageCaptureResult) throws -> (window: NSWindow, editor: NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CaptureResultLayer(model: f.model, result: result))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        spin()
        let field = try XCTUnwrap(CommandBarOverlay.field(in: window, placeholder: CaptureResultAction.sendToPlaceholder))
        window.makeFirstResponder(field)
        return (window, try XCTUnwrap(field.currentEditor() as? NSTextView))
    }

    func testTypeDownReturnSendsToTheHighlightedRowNotTheFirst() async throws {
        let f = try makeFixture()
        _ = f.model.createEasel(title: "Alpha One")
        _ = f.model.createEasel(title: "Alpha Two")
        _ = f.model.createEasel(title: "Alpha Three")
        f.model.store.selectTab(f.tab.id)
        let listed = f.model.captureSendTargets(matching: "alp")
        XCTAssertEqual(Set(listed.map(\.title)), ["Alpha One", "Alpha Two", "Alpha Three"])
        guard listed.count == 3, case .easel(let firstID, _) = listed[0], case .easel(let secondID, let secondTitle) = listed[1] else {
            return XCTFail("three Easels match")
        }

        let result = try await captureArea(f)
        defer { f.model.store.captures.forEach(f.model.captureFileStore.deletePNG(for:)) }
        let (window, editor) = try hostedMenu(f, result)
        defer { window.close() }
        editor.insertText("alp", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin()
        window.sendEvent(try downArrow(in: window))
        spin()
        XCTAssertNotNil(f.model.pageCaptureResult, "↓ only moves the highlight")
        window.sendEvent(try key(36, "\r", in: window))
        spin()

        XCTAssertNil(f.model.pageCaptureResult, "Return sent it")
        XCTAssertEqual(f.model.toast?.message, "Sent to \(secondTitle)", "to the highlighted row")
        XCTAssertEqual(f.model.easelStore.document(id: secondID)?.blocks.map(\.payload), [.image(captureID: result.record.id)])
        XCTAssertEqual(f.model.easelStore.document(id: firstID)?.blocks.map(\.payload), [], "the first match got nothing")
    }

    func testTypeReturnStillSendsToTheFirstMatch() async throws {
        let f = try makeFixture()
        _ = f.model.createEasel(title: "Alpha One")
        _ = f.model.createEasel(title: "Alpha Two")
        f.model.store.selectTab(f.tab.id)
        guard case .easel(let firstID, let firstTitle)? = f.model.captureSendTargets(matching: "alp").first else {
            return XCTFail("the Easels match")
        }

        let result = try await captureArea(f)
        defer { f.model.store.captures.forEach(f.model.captureFileStore.deletePNG(for:)) }
        let (window, editor) = try hostedMenu(f, result)
        defer { window.close() }
        editor.insertText("alp", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin()
        window.sendEvent(try key(36, "\r", in: window))
        spin()

        XCTAssertEqual(f.model.toast?.message, "Sent to \(firstTitle)")
        XCTAssertEqual(f.model.easelStore.document(id: firstID)?.blocks.map(\.payload), [.image(captureID: result.record.id)])
    }

    func testDownReturnWithNothingTypedRunsTheHighlightedAction() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        let (window, _) = try hostedMenu(f, result)
        defer { window.close() }
        window.sendEvent(try downArrow(in: window))
        spin()
        window.sendEvent(try downArrow(in: window))
        spin()
        XCTAssertNotNil(f.model.pageCaptureResult, "the arrows only move the highlight")
        window.sendEvent(try key(36, "\r", in: window))
        spin()

        XCTAssertEqual(f.model.toast?.message, "Copied", "the second row, Copy")
        XCTAssertEqual(f.pasteboard.data(forType: .png), result.png)
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertTrue(f.model.store.captures.isEmpty, "not the first row, Save to Library")
    }

    func testEscClickOutsideOrAnotherTabDismissesAndDropsTheCapture() async throws {
        let f = try makeFixture()
        var result = try await captureArea(f)
        // Esc and a click beside the capture both call this.
        f.model.dismissCaptureResult()
        XCTAssertNil(f.model.pageCaptureResult)
        XCTAssertTrue(f.model.store.captures.isEmpty, "an unsaved capture goes")

        // A share folder made for Edit goes with it when nothing outside Darni holds it.
        result = try await captureArea(f)
        let folder = f.model.captureShareFolder(result)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        f.model.dismissCaptureResult()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        // The window shows another tab: the capture of the first one goes.
        _ = try await captureArea(f)
        f.model.dismissCaptureResultIfTabLeft(in: f.window)
        XCTAssertNotNil(f.model.pageCaptureResult, "same tab: it stays")
        let other = f.model.store.addTab(kind: .today, title: "Other", url: URL(string: "https://other.test/")!)
        f.model.store.selectTab(other.id)
        f.model.dismissCaptureResultIfTabLeft(in: f.window)
        XCTAssertNil(f.model.pageCaptureResult)

        // Starting another capture drops the one shown.
        f.model.store.selectTab(f.tab.id)
        _ = try await captureArea(f)
        XCTAssertNil(f.model.beginPageCapture(in: f.window))
        XCTAssertNil(f.model.pageCaptureResult)
        f.model.cancelPageCapture()
    }

    // MARK: Day-old copies (security's should)

    private func oldShareFolder(in root: URL, age: TimeInterval, now: Date) throws -> URL {
        let folder = CaptureShareFolders.folder(for: UUID(), root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("capture.png")
        try Data([1]).write(to: file)
        for path in [file.path, folder.path] {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: path)
        }
        return folder
    }

    func testQuitRemovesCopiesHandedOutADayAgoAndKeepsNewerOnes() throws {
        let f = try makeFixture()
        let now = Date(timeIntervalSince1970: 1_796_639_732)
        f.model.captureClock = { now }
        let root = f.model.captureShareRoot
        let old = try oldShareFolder(in: root, age: CaptureShareFolders.maximumAge + 60, now: now)
        let fresh = try oldShareFolder(in: root, age: 60, now: now)
        f.model.prepareForQuit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "gone before quit returns")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testLaunchRemovesCopiesHandedOutADayAgo() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = BrowserViewModel(store: store,
                                     persistence: SidebarFilePersistence(fileURL: scratch.appendingPathComponent("launch-sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil), deferStartup: true)
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-capture-launch-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-capture-launch-links-\(UUID().uuidString)")!
        model.linkPasteboard = NSPasteboard(name: NSPasteboard.Name("darni-capture-launch-\(UUID().uuidString)"))
        model.captureShareRoot = scratch.appendingPathComponent("launch-shares", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_796_639_732)
        model.captureClock = { now }
        let old = try oldShareFolder(in: model.captureShareRoot, age: 2 * CaptureShareFolders.maximumAge, now: now)
        let fresh = try oldShareFolder(in: model.captureShareRoot, age: 60, now: now)
        model.finishStartup()
        TestWait.until("the launch's sweep removed the day-old copy") { !FileManager.default.fileExists(atPath: old.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testAHandedOutCopyIsInTheModelsShareRoot() async throws {
        let f = try makeFixture()
        _ = try await captureArea(f)
        f.model.performCaptureResultAction(.sendViaMessages)
        let handed = try XCTUnwrap(f.sharing.handed.first)
        XCTAssertTrue(handed.file.path.hasPrefix(f.model.captureShareRoot.path + "/"), handed.file.path)
    }

    // MARK: Consistency's shoulds

    func testSendToASpaceMakesItsEaselTheWayCreateEaselDoes() async throws {
        let f = try makeFixture()
        let kitchen = f.model.store.addSpace(name: "Kitchen")
        _ = try await captureArea(f)
        let revision = f.model.easelRevision
        f.model.sendCaptureResult(to: .space(id: kitchen.id, name: "Kitchen"))
        XCTAssertGreaterThan(f.model.easelRevision, revision, "the Easel list redraws")
        let ref = try XCTUnwrap(f.model.store.allEaselRefs().first)
        XCTAssertEqual(f.model.store.locateEasel(ref.id)?.spaceID, kitchen.id)
        XCTAssertEqual(f.model.store.selectedTab?.id, f.tab.id)

        // createEasel itself, in a space and not shown.
        let made = try XCTUnwrap(f.model.createEasel(title: "Plans", in: kitchen.id, select: false))
        XCTAssertEqual(f.model.store.locateEasel(made.id)?.spaceID, kitchen.id)
        XCTAssertEqual(f.model.store.selectedTab?.id, f.tab.id, "select: false leaves the page shown")
        let shown = try XCTUnwrap(f.model.createEasel(title: "Here"))
        XCTAssertEqual(f.model.store.selectedEaselRef?.id, shown.id, "by default the new Easel is shown, as before")
        f.model.store.captures.forEach(f.model.captureFileStore.deletePNG(for:))
    }

    func testCopyFromTheLibraryAndFromTheMenuPutTheSameTypes() async throws {
        let f = try makeFixture()
        let result = try await captureArea(f)
        f.model.performCaptureResultAction(.copy)
        let fromMenu = Set(f.pasteboard.types ?? [])
        let menuPNG = f.pasteboard.data(forType: .png)

        _ = try await captureArea(f)
        let record = try XCTUnwrap(f.model.storeCaptureResult())
        f.model.dismissCaptureResult()
        f.pasteboard.clearContents()
        f.model.copyCaptureToClipboard(record)
        XCTAssertEqual(Set(f.pasteboard.types ?? []), fromMenu)
        XCTAssertTrue(fromMenu.isSuperset(of: [.png, .tiff]))
        XCTAssertEqual(f.pasteboard.data(forType: .png), f.model.captureFileStore.loadPNG(for: record))
        XCTAssertEqual(menuPNG, result.png)
        XCTAssertEqual(f.pasteboard.pasteboardItems?.count, 1, "one item, as the menu writes")
        f.model.captureFileStore.deletePNG(for: record)
    }
}
