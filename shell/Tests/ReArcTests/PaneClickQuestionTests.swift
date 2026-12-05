import AppKit
import XCTest
@testable import ReArc

/// On screen, 2026-12-05: after dragging a group's only member out, Cancel on Darni's card also
/// reached the split's pane monitor, which made the pane under the button the split's focus while
/// the keyboard went back to the other pane (Esc was fine). A click that is a question's is never
/// a pane's.
@MainActor
final class PaneClickQuestionTests: XCTestCase {
    private var window: NSWindow!
    private var monitor: PaneClickMonitor.MonitorView!
    private var clicks = 0

    override func setUp() {
        super.setUp()
        // Never ordered in: nothing on screen.
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        monitor = PaneClickMonitor.MonitorView(frame: window.contentView!.bounds)
        monitor.onClick = { [unowned self] in clicks += 1 }
        window.contentView!.addSubview(monitor)
        clicks = 0
    }

    override func tearDown() {
        monitor.stopMonitoring()
        window.close()
        window = nil
        monitor = nil
        super.tearDown()
    }

    private func press(at point: NSPoint, in target: NSWindow? = nil) {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: (target ?? window).windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
        monitor.handle(event)
    }

    func testAClickOnThePaneChoosesIt() {
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 1)
    }

    func testAClickWhileAQuestionIsUpIsTheQuestions() {
        let question = DarniConfirmKeyView()
        DarniQuestions.shared.begin(question, in: window)
        defer { DarniQuestions.shared.end(question) }
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 0, "Cancel's press is the card's, not the pane's under it")
        DarniQuestions.shared.end(question)
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 1, "answered and gone: the pane takes a click again")
    }

    func testAQuestionInAnotherWindowDoesNotStopThisOne() {
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let question = DarniConfirmKeyView()
        DarniQuestions.shared.begin(question, in: other)
        defer { DarniQuestions.shared.end(question) }
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 1)
    }

    /// The card fades out after its answer: a click under it then is still the card's, over the
    /// card's own frame only.
    func testAClickOnACardStillFadingOutIsTheCards() {
        let card = DarniConfirmKeyView(frame: NSRect(x: 200, y: 300, width: 400, height: 200))
        window.contentView!.addSubview(card)
        defer { card.removeFromSuperview() }
        card.answered()
        XCTAssertFalse(DarniQuestions.shared.isUp(in: window), "answered: no question is up")
        press(at: NSPoint(x: 400, y: 400))
        XCTAssertEqual(clicks, 0, "under the fading card")
        press(at: NSPoint(x: 400, y: 100))
        XCTAssertEqual(clicks, 1, "beside it, the pane's")
        card.removeFromSuperview()
        press(at: NSPoint(x: 400, y: 400))
        XCTAssertEqual(clicks, 2, "the card has left the window")
    }

    /// A hold (a key view with no card, `DarniQuestions.expect`) counts as the question while it
    /// holds, but leaves no card behind.
    func testAHoldThatEndedLeavesNothingToClick() {
        let hold = DarniConfirmKeyView(frame: window.contentView!.bounds)
        hold.isHold = true
        window.contentView!.addSubview(hold)
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 0, "held for a card on its way")
        hold.answered()
        press(at: NSPoint(x: 400, y: 300))
        XCTAssertEqual(clicks, 1)
        hold.removeFromSuperview()
    }
}
