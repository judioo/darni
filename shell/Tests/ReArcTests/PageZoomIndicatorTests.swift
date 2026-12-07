import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A page whose zoom the views follow, as Chromium's and WebKit's engines are observed.
@Observable
private final class ZoomingEngine: WebEngine {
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
    @ObservationIgnored let pagePrompts = PagePromptCenter()

    init(url: URL? = URL(string: "https://zoom.test/page"), zoom: Double = 1.0) {
        currentURL = url
        zoomFactor = zoom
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
    func setZoomFactor(_ factor: Double) { zoomFactor = factor }
    func makeView() -> AnyView { AnyView(Color.white) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

/// Owner, 2026-12-07: "When a page is zoomed (not 100%), there is no
/// indication of the zoom apart from a toast … I much prefer how Brave
/// handles zooming: clear indication in the url bar and controls to manage."
/// Brave's recording: a magnifier in the address bar only while the page is
/// not at 100%; a click opens the percent, −, + and Reset; ⌘+ ⌘- ⌘0 change it live.
@MainActor
final class PageZoomIndicatorTests: XCTestCase {
    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Zoom", url: URL(string: "https://zoom.test/page")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-zoom-\(UUID().uuidString).json")
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file),
                                syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
    }

    // MARK: Rules

    func testTheBadgeShowsOnlyWhileThePageIsNotAt100Percent() {
        XCTAssertFalse(PageZoomIndicator.isShown(factor: 1.0, controlsOpen: false, flashing: false))
        XCTAssertFalse(PageZoomIndicator.isShown(factor: 1.004, controlsOpen: false, flashing: false), "within an engine's round trip of 100%")
        XCTAssertTrue(PageZoomIndicator.isShown(factor: 1.25, controlsOpen: false, flashing: false))
        XCTAssertTrue(PageZoomIndicator.isShown(factor: 0.9, controlsOpen: false, flashing: false))
        XCTAssertTrue(PageZoomIndicator.isShown(factor: 1.0, controlsOpen: true, flashing: false),
                      "Brave keeps the badge after Reset while its controls are open")
        XCTAssertTrue(PageZoomIndicator.isShown(factor: 1.0, controlsOpen: false, flashing: true), "⌘0 shows 100% for a moment")
    }

    func testTheBadgeSaysWhichWay() {
        XCTAssertEqual(PageZoomIndicator.symbol(for: 1.25), "plus.magnifyingglass")
        XCTAssertEqual(PageZoomIndicator.symbol(for: 0.75), "minus.magnifyingglass")
        XCTAssertEqual(PageZoomIndicator.symbol(for: 1.0), "magnifyingglass")
        XCTAssertEqual(PageZoomIndicator.percentText(1.25), "125%")
        XCTAssertEqual(PageZoomIndicator.percentText(0.333), "33%")
        XCTAssertEqual(PageZoomIndicator.accessibilityLabel(1.1), "Page zoom 110%")
        let help = PageZoomIndicator.help(1.5)
        XCTAssertTrue(help.hasPrefix("Zoom 150%."), help)
        XCTAssertFalse(help.contains("—") || help.contains(";"), "Darni copy: no em dashes or semicolons")
    }

    func testMinusAndPlusStopAtTheEnds() {
        XCTAssertTrue(PageZoom.canZoomIn(from: 1))
        XCTAssertTrue(PageZoom.canZoomOut(from: 1))
        XCTAssertFalse(PageZoom.canZoomIn(from: PageZoom.range.upperBound))
        XCTAssertFalse(PageZoom.canZoomOut(from: PageZoom.range.lowerBound))
        XCTAssertTrue(PageZoom.canZoomIn(from: 4))
        XCTAssertTrue(PageZoom.canZoomOut(from: 0.33))
    }

    /// The badge floats over the page only where no address bar shows the page.
    func testTheBadgeFloatsOverThePageOnlyWithNoAddressBar() {
        // The sidebar's URL field (Arc's default).
        XCTAssertFalse(PageZoomIndicator.floatsOverPage(cardToolbarShown: false, cardToolbarAutoHides: false, sidebarURLFieldShown: true))
        // URL in the toolbar.
        XCTAssertFalse(PageZoomIndicator.floatsOverPage(cardToolbarShown: true, cardToolbarAutoHides: false, sidebarURLFieldShown: false))
        // The sidebar hidden, the URL in the sidebar: nothing shows the address.
        XCTAssertTrue(PageZoomIndicator.floatsOverPage(cardToolbarShown: false, cardToolbarAutoHides: false, sidebarURLFieldShown: false))
        // A toolbar that slides away on its own is not there most of the time.
        XCTAssertTrue(PageZoomIndicator.floatsOverPage(cardToolbarShown: true, cardToolbarAutoHides: true, sidebarURLFieldShown: false))
        XCTAssertFalse(PageZoomIndicator.floatsOverPage(cardToolbarShown: true, cardToolbarAutoHides: true, sidebarURLFieldShown: true))
    }

    // MARK: The model

    func testAZoomStepIsToldToThatPagesButton() {
        let model = makeModel()
        let page = ZoomingEngine(), other = ZoomingEngine()
        XCTAssertNil(model.pageZoomChange)
        model.stepZoom(.zoomIn, on: page)
        XCTAssertEqual(page.zoomFactor, 1.1, accuracy: PageZoom.tolerance)
        XCTAssertTrue(PageZoomIndicator.isFor(model.pageZoomChange, engine: page))
        XCTAssertFalse(PageZoomIndicator.isFor(model.pageZoomChange, engine: other), "another page's button stays as it is")
        let first = model.pageZoomChange?.serial ?? 0
        model.stepZoom(.zoomIn, on: page)
        XCTAssertEqual(page.zoomFactor, 1.25, accuracy: PageZoom.tolerance)
        XCTAssertGreaterThan(model.pageZoomChange?.serial ?? 0, first, "each press is a new change, the same page or not")
        model.stepZoom(.reset, on: page)
        XCTAssertTrue(PageZoom.isDefault(page.zoomFactor))
        XCTAssertEqual(other.zoomFactor, 1.0)
    }

    /// The percent beside the badge stays for its full time after the last
    /// press, then goes; a press on another page takes the slot.
    func testThePercentShowsForAMomentAfterTheLastPress() {
        let model = makeModel()
        let page = ZoomingEngine(), other = ZoomingEngine()
        model.stepZoom(.zoomIn, on: page)
        let started = Date()
        RunLoop.main.run(until: Date().addingTimeInterval(PageZoomIndicator.flashDuration * 0.6))
        model.stepZoom(.zoomIn, on: page)
        let second = Date()
        RunLoop.main.run(until: started.addingTimeInterval(PageZoomIndicator.flashDuration + 0.3))
        XCTAssertTrue(PageZoomIndicator.isFor(model.pageZoomChange, engine: page), "the first press's time out leaves the second's percent up")
        TestWait.until("the percent goes", timeout: PageZoomIndicator.flashDuration + 5) { model.pageZoomChange == nil }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(second), PageZoomIndicator.flashDuration - 0.1)

        model.stepZoom(.zoomOut, on: page)
        model.stepZoom(.zoomOut, on: other)
        XCTAssertFalse(PageZoomIndicator.isFor(model.pageZoomChange, engine: page))
        XCTAssertTrue(PageZoomIndicator.isFor(model.pageZoomChange, engine: other))
    }

    // MARK: Views (off screen)

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 360, height: 120)) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        AccessibilityTree.setAssistiveClient(true)
        addTeardownBlock { @MainActor in
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        settle(host)
        return host
    }

    private func settle(_ host: NSView, passes: Int = 2) {
        for _ in 0 ..< passes {
            host.layoutSubtreeIfNeeded()
            _ = host.accessibilityChildren()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }

    private func count(_ label: String, in host: NSView) -> Int {
        AccessibilityTree.elements(labelled: label, in: host, maxDepth: 28).count
    }

    private func element(_ label: String, in host: NSView) -> AnyObject? {
        AccessibilityTree.element(labelled: label, in: host, maxDepth: 28)
    }

    /// What the elements under `host` say: their labels and their text.
    private func said(in host: NSView) -> [String] {
        func walk(_ root: Any, _ depth: Int) -> [String] {
            let node = root as AnyObject
            guard depth < 28 else { return [] }
            let value = (node as? NSObject)?.value(forKey: "accessibilityValue") as? String
            var found = [node.accessibilityLabel?() as String?, value].compactMap { $0 }
            for child in (node.accessibilityChildren?() as [Any]?) ?? [] { found += walk(child, depth + 1) }
            return found
        }
        return walk(host, 0)
    }

    func testTheSidebarsURLFieldHasTheBadgeOnlyWhileZoomedAndItFollowsTheKeys() {
        let model = makeModel()
        let engine = ZoomingEngine()
        let host = mount(SidebarURLField(model: model, engine: engine, tab: model.store.selectedTab).frame(width: 260))
        XCTAssertNil(element("Page zoom 100%", in: host), "no badge at 100%")

        // ⌘+ ⌘+ (the View menu's Zoom In reaches `stepZoom` on the page).
        model.stepZoom(.zoomIn, on: engine)
        model.stepZoom(.zoomIn, on: engine)
        XCTAssertTrue(TestWait.until("the badge says 125%", timeout: 5) { self.settle(host, passes: 1); return self.element("Page zoom 125%", in: host) != nil })
        // ⌘- live.
        model.stepZoom(.zoomOut, on: engine)
        XCTAssertTrue(TestWait.until("the badge follows to 110%", timeout: 5) { self.settle(host, passes: 1); return self.element("Page zoom 110%", in: host) != nil })
        XCTAssertEqual(count("Page zoom 125%", in: host), 0)
        // A zoom made elsewhere (another tab of the site: zoom is per site) shows too.
        engine.zoomFactor = 0.9
        XCTAssertTrue(TestWait.until("the badge follows the engine", timeout: 5) { self.settle(host, passes: 1); return self.element("Page zoom 90%", in: host) != nil })

        // ⌘0: 100% for a moment, then no badge.
        model.stepZoom(.reset, on: engine)
        XCTAssertTrue(TestWait.until("⌘0 shows 100% for a moment", timeout: 2) { self.settle(host, passes: 1); return self.element("Page zoom 100%", in: host) != nil })
        XCTAssertTrue(TestWait.until("and then the badge goes", timeout: PageZoomIndicator.flashDuration + 5) {
            self.settle(host, passes: 1)
            return self.element("Page zoom 100%", in: host) == nil
        })
    }

    func testAPageOpenedAlreadyZoomedShowsTheBadgeAtOnce() {
        let model = makeModel()
        let engine = ZoomingEngine(zoom: 1.5)
        let host = mount(SidebarURLField(model: model, engine: engine, tab: model.store.selectedTab).frame(width: 260))
        XCTAssertEqual(count("Page zoom 150%", in: host), 1)
    }

    func testAnotherPagesZoomDoesNotFlashThisBadge() {
        let model = makeModel()
        let engine = ZoomingEngine(), other = ZoomingEngine()
        let host = mount(SidebarURLField(model: model, engine: engine, tab: model.store.selectedTab).frame(width: 260))
        model.stepZoom(.reset, on: other)
        settle(host)
        XCTAssertNil(element("Page zoom 100%", in: host), "⌘0 on another page shows nothing here")
    }

    func testTheControlsZoomResetAndStayOpen() throws {
        let model = makeModel()
        let engine = ZoomingEngine(zoom: 1.25)
        let host = mount(PageZoomControlsView(model: model, engine: engine))
        XCTAssertTrue(said(in: host).contains("125%"), "the percent: \(said(in: host))")
        let plus = try XCTUnwrap(element("Zoom In (⌘+)", in: host))
        let minus = try XCTUnwrap(element("Zoom Out (⌘-)", in: host))
        XCTAssertNotNil(element("Reset Zoom", in: host))

        XCTAssertEqual(plus.accessibilityPerformPress?(), true)
        XCTAssertEqual(engine.zoomFactor, 1.5, accuracy: PageZoom.tolerance)
        XCTAssertTrue(PageZoomIndicator.isFor(model.pageZoomChange, engine: engine))
        XCTAssertTrue(TestWait.until("the percent follows", timeout: 5) { self.settle(host, passes: 1); return self.said(in: host).contains("150%") })

        XCTAssertEqual(minus.accessibilityPerformPress?(), true)
        XCTAssertEqual(engine.zoomFactor, 1.25, accuracy: PageZoom.tolerance)

        let reset = try XCTUnwrap(element("Reset Zoom", in: host))
        XCTAssertEqual(reset.accessibilityPerformPress?(), true)
        XCTAssertTrue(PageZoom.isDefault(engine.zoomFactor))
        XCTAssertTrue(TestWait.until("100%, the controls still there", timeout: 5) { self.settle(host, passes: 1); return self.said(in: host).contains("100%") })
        let resetAt100 = try XCTUnwrap(element("Reset Zoom", in: host))
        XCTAssertEqual(resetAt100.isAccessibilityEnabled?(), false, "Reset is off at 100%, as in Brave")

        // At the ends, − or + is off.
        engine.zoomFactor = PageZoom.range.upperBound
        XCTAssertTrue(TestWait.until("+ off at 500%", timeout: 5) {
            self.settle(host, passes: 1)
            return self.element("Zoom In (⌘+)", in: host)?.isAccessibilityEnabled?() == false
        })
        XCTAssertEqual(element("Zoom Out (⌘-)", in: host)?.isAccessibilityEnabled?(), true)
    }

    /// A private window's page, zoomed, on its own engine.
    private func privateWindow(zoom: Double, opening: PrivateWindowPlacement.Opening) -> PrivateWindowModel {
        PrivateWindowModel(session: UUID(), parentProfileID: UUID(),
                           tab: PrivateTab(engine: ZoomingEngine(url: URL(string: "https://private.test/page"), zoom: zoom)),
                           opening: opening)
    }

    /// Private windows had a percent button that reset on a click; now the same badge and controls.
    func testPrivateWindowsHaveTheSameBadgeAndNoClickToReset() {
        let model = makeModel()
        let browser = mount(PrivateBrowserWindowView(model: model, window: privateWindow(zoom: 1.25, opening: .page)),
                            size: NSSize(width: 1000, height: 700))
        XCTAssertEqual(count("Page zoom 125%", in: browser), 1, "the badge in the private sidebar's field")
        XCTAssertEqual(count("125%", in: browser), 0, "the old percent button that reset on a click is gone")

        let popup = mount(PrivateWindowView(model: model, window: privateWindow(zoom: 0.8, opening: .popup)),
                          size: NSSize(width: 640, height: 420))
        XCTAssertEqual(count("Page zoom 80%", in: popup), 1, "the badge in a private popup's address row")
        XCTAssertEqual(count("80%", in: popup), 0)

        let unzoomed = mount(PrivateBrowserWindowView(model: model, window: privateWindow(zoom: 1, opening: .page)),
                             size: NSSize(width: 1000, height: 700))
        XCTAssertEqual(count("Page zoom 100%", in: unzoomed), 0)
    }
}
