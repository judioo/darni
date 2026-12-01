import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Owner, 2026-11-30: File › New Window (⌘N) opened at about half the size
/// of a browser window that filled the screen. A new browser window is placed
/// by the rule a new private window is: the frame of the browser window it
/// was opened from, stepped; full screen when that window is. A restored
/// window and the first window are placed as they were.
@MainActor
final class NewWindowPlacementTests: XCTestCase {
    /// A laptop screen's visible frame, and a larger display to its right.
    private let laptop = NSRect(x: 0, y: 0, width: 1512, height: 944)
    private let display = NSRect(x: 1512, y: -200, width: 2560, height: 1415)
    private let step = NewWindowPlacement.cascadeStep
    /// The size every new browser window had.
    private let oldSize = NSSize(width: 1280, height: 820)

    private func opening(saved: Bool = false, first: Bool = false, source: NewWindowPlacement.Source?,
                         mainScreen: NSRect? = NSRect(x: 0, y: 0, width: 1512, height: 944)) -> BrowserWindowOpening {
        BrowserWindowOpening.resolve(hasSavedPlacement: saved, isFirst: first, source: source, mainScreen: mainScreen)
    }

    // MARK: A new browser window

    func testANewWindowTakesTheSizeOfTheBrowserWindowItWasOpenedFrom() throws {
        // The main window fills the screen but for a margin.
        let browser = laptop.insetBy(dx: 40, dy: 30)
        guard case .beside(let placement) = opening(source: .init(frame: browser, screen: laptop)) else {
            return XCTFail("a new browser window beside another is placed by the rule")
        }
        XCTAssertEqual(placement.frame.size, browser.size, "the browser window's size")
        XCTAssertNotEqual(placement.frame.size, oldSize, "not the fixed size it used to get")
        XCTAssertEqual(placement.frame.minX, browser.minX + step)
        XCTAssertEqual(placement.frame.maxY, browser.maxY - step, "stepped right and down, so both show")
        XCTAssertTrue(laptop.contains(placement.frame))
        XCTAssertFalse(placement.entersFullScreen)
    }

    func testItOpensOnTheBrowserWindowsScreen() throws {
        let onDisplay = NSRect(x: 2000, y: 100, width: 1900, height: 1100)
        guard case .beside(let placement) = opening(source: .init(frame: onDisplay, screen: display), mainScreen: laptop) else {
            return XCTFail("placed by the rule")
        }
        XCTAssertTrue(display.contains(placement.frame), "on the display the browser window is on, not the main screen")
        XCTAssertEqual(placement.frame.size, onDisplay.size)
    }

    func testABrowserWindowThatFillsTheScreenGivesItsWholeFrame() {
        XCTAssertEqual(opening(source: .init(frame: laptop, screen: laptop)), .beside(.init(frame: laptop)),
                       "no room to step: the size comes first")
    }

    func testFullScreenFollowsTheBrowserWindow() {
        let whole = NSRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(opening(source: .init(frame: whole, screen: laptop, isFullScreen: true)),
                       .beside(.init(frame: laptop, entersFullScreen: true)),
                       "opened from a browser window in macOS full screen it goes to full screen, and out of it fills the screen")
    }

    func testWithNoBrowserWindowToOpenFromItFillsTheScreen() {
        XCTAssertEqual(opening(source: nil, mainScreen: display), .beside(.init(frame: display)))
        XCTAssertEqual(opening(source: nil, mainScreen: nil), .cascade, "no screen at all: the shell's old cascade")
    }

    // MARK: Restored and first windows are as they were

    func testARestoredWindowKeepsItsSavedPlacement() {
        var read = 0
        func source() -> NewWindowPlacement.Source? {
            read += 1
            return .init(frame: laptop, screen: laptop, isFullScreen: true)
        }
        XCTAssertEqual(BrowserWindowOpening.resolve(hasSavedPlacement: true, isFirst: false, source: source(), mainScreen: laptop), .restored,
                       "a window restored beside others is put back where it was saved")
        XCTAssertEqual(BrowserWindowOpening.resolve(hasSavedPlacement: true, isFirst: true, source: source(), mainScreen: laptop), .restored,
                       "the first window at launch goes where the saved session's key window was")
        XCTAssertEqual(read, 0, "no other window is even looked at for it")
    }

    func testTheFirstWindowWithNothingSavedIsCentredAsBefore() {
        var read = 0
        func source() -> NewWindowPlacement.Source? {
            read += 1
            return nil
        }
        XCTAssertEqual(BrowserWindowOpening.resolve(hasSavedPlacement: false, isFirst: true, source: source(), mainScreen: laptop), .first)
        XCTAssertEqual(read, 0)
    }

    // MARK: Which window it opens from

    private func window(_ frame: NSRect) -> NSWindow {
        let window = OffscreenWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    func testTheKeyBrowserWindowElseTheOneNearestTheFront() {
        let back = window(NSRect(x: 40, y: 40, width: 900, height: 600))
        let front = window(NSRect(x: 200, y: 150, width: 1400, height: 880))
        let little = window(NSRect(x: 0, y: 0, width: 500, height: 420))
        let browsers = [back, front]
        func source(key: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
            NewWindowPlacement.sourceWindow(key: key, ordered: ordered, browserWindows: browsers)
        }
        XCTAssertTrue(source(key: back, ordered: [front, back]) === back, "the key browser window, wherever it is in the order")
        XCTAssertTrue(source(key: little, ordered: [little, front, back]) === front,
                      "a Little Darni that is key is small on purpose: the browser window nearest the front")
        XCTAssertTrue(source(key: nil, ordered: [little, back, front]) === back)
        XCTAssertTrue(source(key: nil, ordered: []) === back, "none in the order (the app is hidden): any browser window")
        XCTAssertNil(NewWindowPlacement.sourceWindow(key: little, ordered: [little], browserWindows: []), "no browser window at all")
        XCTAssertEqual(NewWindowPlacement.source(front).frame, front.frame)
        XCTAssertFalse(NewWindowPlacement.source(front).isFullScreen)
    }

    func testANewWindowOpenedFromAWindowGetsThatWindowsFrameStepped() {
        // The whole path the shell takes for ⌘N, on windows that are never shown.
        let main = window(NSRect(x: 60, y: 80, width: 1440, height: 860))
        let source = NewWindowPlacement.sourceWindow(key: main, ordered: [main], browserWindows: [main]).map(NewWindowPlacement.source)
        guard case .beside(let placement) = BrowserWindowOpening.resolve(hasSavedPlacement: false, isFirst: false, source: source, mainScreen: laptop) else {
            return XCTFail("placed by the rule")
        }
        let made = window(NSRect(origin: .zero, size: oldSize))
        NewWindowPlacement.apply(placement, to: made)
        XCTAssertEqual(made.frame.size, main.frame.size, "⌘N on a large browser window gives a window the same size")
        XCTAssertEqual(made.frame.origin, NSPoint(x: main.frame.minX + step, y: main.frame.minY - step))
    }

    // MARK: One rule for both

    func testAPrivateWindowAndABrowserWindowArePlacedAlike() {
        for source in [NewWindowPlacement.Source(frame: laptop.insetBy(dx: 100, dy: 80), screen: laptop),
                       .init(frame: laptop, screen: laptop),
                       .init(frame: NSRect(x: 0, y: 0, width: 1512, height: 982), screen: laptop, isFullScreen: true)] {
            let browser = NewWindowPlacement.placement(source: source, mainScreen: laptop)
            XCTAssertEqual(PrivateWindowPlacement.placement(opening: .page, source: source, mainScreen: laptop), browser)
            XCTAssertEqual(opening(source: source), browser.map { .beside($0) })
        }
        XCTAssertEqual(PrivateWindowPlacement.placement(opening: .page, source: nil, mainScreen: display),
                       NewWindowPlacement.placement(source: nil, mainScreen: display))
        XCTAssertNil(PrivateWindowPlacement.placement(opening: .popup, source: .init(frame: laptop, screen: laptop), mainScreen: laptop),
                     "a private popup alone keeps its small size")
    }
}
