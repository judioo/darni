import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Owner, 2026-11-30: ⇧⌘N opened a small window beside a browser window that
/// filled the screen. A private window opens at the frame of the window it
/// was opened from, stepped a little, and in full screen when that window is.
@MainActor
final class PrivateWindowPlacementTests: XCTestCase {
    /// A laptop screen's visible frame, and a larger display to its right.
    private let laptop = NSRect(x: 0, y: 0, width: 1512, height: 944)
    private let display = NSRect(x: 1512, y: -200, width: 2560, height: 1415)
    private let step = PrivateWindowPlacement.cascadeStep

    private func place(_ source: PrivateWindowPlacement.Source?, opening: PrivateWindowPlacement.Opening = .page,
                       mainScreen: NSRect? = nil) -> PrivateWindowPlacement.Placement? {
        PrivateWindowPlacement.placement(opening: opening, source: source, mainScreen: mainScreen ?? laptop)
    }

    // MARK: The frame rule

    func testItTakesTheSizeOfTheWindowItWasOpenedFromSteppedRightAndDown() throws {
        let browser = NSRect(x: 100, y: 120, width: 1200, height: 760)
        let placement = try XCTUnwrap(place(.init(frame: browser, screen: laptop)))
        XCTAssertEqual(placement.frame.size, browser.size, "the same size, not a small window")
        XCTAssertEqual(placement.frame.minX, browser.minX + step)
        XCTAssertEqual(placement.frame.maxY, browser.maxY - step, "its top left corner is right of and below the browser window's, so both show")
        XCTAssertFalse(placement.entersFullScreen)
    }

    func testItOpensOnTheScreenOfTheWindowItWasOpenedFrom() throws {
        let onDisplay = NSRect(x: 2000, y: 100, width: 1600, height: 1000)
        let placement = try XCTUnwrap(place(.init(frame: onDisplay, screen: display), mainScreen: laptop))
        XCTAssertTrue(display.contains(placement.frame), "on the display the browser window is on, whichever screen is the main one")
        XCTAssertEqual(placement.frame.size, onDisplay.size)
    }

    func testAtTheScreensEdgeItStepsTheOtherWayAndStaysOnTheScreen() throws {
        // Against the right and bottom edges: right and down would leave the screen.
        let cornered = NSRect(x: laptop.maxX - 1000, y: laptop.minY, width: 1000, height: 700)
        let placement = try XCTUnwrap(place(.init(frame: cornered, screen: laptop)))
        XCTAssertEqual(placement.frame.size, cornered.size)
        XCTAssertEqual(placement.frame.minX, cornered.minX - step, "left, since right would leave the screen")
        XCTAssertEqual(placement.frame.minY, cornered.minY + step, "up, since down would leave the screen")
        XCTAssertTrue(laptop.contains(placement.frame))
    }

    func testAWindowThatFillsTheScreenGivesItsWholeFrame() throws {
        let placement = try XCTUnwrap(place(.init(frame: laptop, screen: laptop)))
        XCTAssertEqual(placement.frame, laptop, "no room to step either way: the size comes first, and it stays on the screen")
    }

    func testFullScreenFollowsTheWindowItWasOpenedFrom() throws {
        // A window in macOS full screen has the whole screen as its frame.
        let whole = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let placement = try XCTUnwrap(place(.init(frame: whole, screen: laptop, isFullScreen: true)))
        XCTAssertTrue(placement.entersFullScreen, "a private window opened from a full screen browser window opens in full screen")
        XCTAssertEqual(placement.frame, laptop, "out of full screen it fills what is visible of that screen")
        XCTAssertFalse(try XCTUnwrap(place(.init(frame: whole, screen: laptop))).entersFullScreen, "and only then")
    }

    func testWithNoWindowToOpenFromItFillsTheScreensVisibleFrame() throws {
        let placement = try XCTUnwrap(place(nil, mainScreen: display))
        XCTAssertEqual(placement.frame, display)
        XCTAssertFalse(placement.entersFullScreen)
        XCTAssertNil(PrivateWindowPlacement.placement(opening: .page, source: nil, mainScreen: nil), "no screen at all: the shell's default")
    }

    func testAPopupKeepsItsSize() {
        let browser = PrivateWindowPlacement.Source(frame: NSRect(x: 0, y: 0, width: 1512, height: 944), screen: laptop)
        XCTAssertNil(place(browser, opening: .popup), "a popup is not given the browser window's frame: the shell cascades it at its own size")
        XCTAssertNil(place(.init(frame: laptop, screen: laptop, isFullScreen: true), opening: .popup), "nor full screen")
        XCTAssertEqual(PrivateWindowPlacement.popupSize, NSSize(width: 1100, height: 760), "the size popups had before")
    }

    // MARK: Which window it opens from

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID().uuidString).json")
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file))
    }

    /// A window that is never shown.
    private func window(_ frame: NSRect) -> NSWindow {
        let window = OffscreenWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    func testTheKeyBrowserWindowGivesTheFrame() throws {
        let model = makeModel()
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let back = window(NSRect(x: 40, y: 40, width: 900, height: 600))
        let front = window(NSRect(x: 200, y: 150, width: 1300, height: 800))
        model.noteBrowserWindow(back, id: SidebarWindowID())
        model.noteBrowserWindow(front, id: SidebarWindowID())
        model.keyWindowProvider = { front }

        let opened = model.openPrivateWindow()
        let placement = try XCTUnwrap(opened.takePlacement(), "⇧⌘N gives the window a placement")
        XCTAssertEqual(placement.frame.size, front.frame.size, "the size of the browser window it was opened from")
        XCTAssertEqual(placement.frame.origin, NSPoint(x: front.frame.minX + step, y: front.frame.minY - step))
        XCTAssertNil(opened.takePlacement(), "taken once: the shell and the window's own view do not both place it")
        XCTAssertEqual(opened.opening, .page)
    }

    func testAnotherPrivateWindowOpenedFromAPrivateWindowStepsOnFromIt() throws {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let browser = window(NSRect(x: 100, y: 200, width: 1200, height: 700))
        model.noteBrowserWindow(browser, id: SidebarWindowID())
        model.keyWindowProvider = { browser }
        let first = model.openPrivateWindow()
        let firstFrame = try XCTUnwrap(first.takePlacement()).frame
        let firstHost = window(firstFrame)
        first.hostWindow = firstHost
        model.keyWindowProvider = { firstHost }

        let second = try XCTUnwrap(model.openPrivateWindow().takePlacement())
        XCTAssertEqual(second.frame.size, browser.frame.size)
        XCTAssertEqual(second.frame.minX, firstFrame.minX + step, "it does not land exactly on the first private window")
    }

    func testASmallKeyWindowIsPassedOverForTheBrowserWindowInFront() throws {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let browser = window(NSRect(x: 100, y: 200, width: 1200, height: 700))
        model.noteBrowserWindow(browser, id: SidebarWindowID())
        // A private popup is key: it is small on purpose and gives no frame.
        let popup = model.openPrivateWindow(engine: WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true)))
        XCTAssertEqual(popup.opening, .popup)
        let popupHost = window(NSRect(x: 0, y: 0, width: 500, height: 400))
        popup.hostWindow = popupHost
        model.keyWindowProvider = { popupHost }

        XCTAssertTrue(model.privateWindowSource(key: popupHost, ordered: [popupHost, browser]) === browser)
        let placement = try XCTUnwrap(model.openPrivateWindow().takePlacement())
        XCTAssertEqual(placement.frame.size, browser.frame.size)
    }

    func testAPopupAPrivatePageOpenedIsNotPlaced() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let browser = window(NSRect(x: 100, y: 200, width: 1400, height: 900))
        model.noteBrowserWindow(browser, id: SidebarWindowID())
        model.keyWindowProvider = { browser }
        let session = UUID()
        let adopted = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true), privateSession: session)
        let popup = model.openPrivateWindow(session: session, engine: adopted)
        XCTAssertEqual(popup.opening, .popup)
        XCTAssertNil(popup.takePlacement(), "a popup keeps the shell's popup size, however large the browser window is")
    }

    // MARK: The WebKit scene's window

    func testAWindowNobodyPlacedIsMovedToItsPlacementByItsOwnView() throws {
        let model = makeModel()
        let browser = window(NSRect(x: 100, y: 200, width: 1200, height: 700))
        model.noteBrowserWindow(browser, id: SidebarWindowID())
        model.keyWindowProvider = { browser }
        // No presenter: the WebKit path, where SwiftUI makes the window at its default size.
        let opened = model.openPrivateWindow()
        XCTAssertEqual(model.privateWindowOpenRequests, [opened.id])
        let scene = window(NSRect(x: 0, y: 0, width: 1000, height: 720))

        PrivateWindowPlacement.place(scene, for: opened)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(scene.frame.size, browser.frame.size, "the scene's window takes the browser window's size")
        XCTAssertEqual(scene.frame.minX, browser.frame.minX + step)
        XCTAssertNil(opened.takePlacement())
    }
}
