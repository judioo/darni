import AppKit
import Observation
import SwiftUI
import XCTest
@testable import ReArc

/// The site controls popover was once left at its short size under tall
/// content after Allow (QA on build 1126, d1-6-popover-clipped-s.png). SwiftUI
/// sizes a popover only when its content changes size, so a popover at a
/// wrong size stays there. `PopoverContentSizeKeeper` puts it right.
///
/// The popover is on a window far off every screen. There the on-screen race
/// has not been seen, so it cannot be played: the tests put the popover at a
/// wrong size, the state the race leaves, and wait.
@MainActor
final class PopoverContentSizeKeeperTests: XCTestCase {
    @Observable
    final class Model {
        var isShown = false
        var lines = 7
        var keeps = true
    }

    struct Panel: View {
        let model: Model

        var body: some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: 200)
                ForEach(0..<model.lines, id: \.self) { _ in Color.clear.frame(height: 22) }
            }
            .frame(width: 236)
            .background { if model.keeps { PopoverContentSizeKeeper() } }
            .background(PopoverFinder())
        }
    }

    /// Finds the popover the way the keeper does, for the test's own reading.
    struct PopoverFinder: NSViewRepresentable {
        @MainActor static weak var view: NSView?
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            Self.view = view
            return view
        }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    struct Root: View {
        @Bindable var model: Model

        var body: some View {
            Color.clear.frame(width: 300, height: 200)
                .popover(isPresented: $model.isShown, arrowEdge: .bottom) { Panel(model: model) }
        }
    }

    private var window: NSWindow!
    private let model = Model()
    private weak var shown: NSPopover?

    // Not the `async` forms: those run as a job of the main queue, and the main
    // queue does not run its other blocks while a run loop spins inside one
    // (`TestWait`).
    override func setUp() {
        _ = NSApplication.shared
        PopoverFinder.view = nil
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 200),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Root(model: model))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        TestWait.forMainQueue()
    }

    override func tearDown() {
        model.isShown = false
        // Closed before its window goes, however long the closing takes.
        TestWait.until("the popover to close") { shown?.isShown != true }
        window.orderOut(nil)
        window = nil
        PopoverFinder.view = nil
    }

    // No wait in these tests is a length of time, but for the one that waits
    // for nothing to happen. Each waits for the state it names, for as long as
    // that takes (`TestWait`). Looking 0.1 s after giving the popover its wrong
    // size, a test found the content still at its full 380 pt on a loaded Mac
    // (2026-11-30, a full run beside other runs): the popover goes to a new
    // size in steps (377, 358, 327, 293, 260, 235, 226 pt in one run).

    /// The popover this test's panel is in, if it is open.
    private var openPopoverNow: (popover: NSPopover, content: NSView)? {
        var responder: NSResponder? = PopoverFinder.view
        while let next = responder, !(next is NSPopover) { responder = next.nextResponder }
        guard let popover = responder as? NSPopover, popover.isShown, let content = popover.contentViewController?.view,
              content.window != nil else { return nil }
        return (popover, content)
    }

    /// Opens the popover and waits until SwiftUI has given it its content's size.
    private func openPopover(file: StaticString = #filePath, line: UInt = #line) throws -> (popover: NSPopover, content: NSView) {
        model.isShown = true
        TestWait.until("the popover to open at its content's size", file: file, line: line) {
            guard let open = openPopoverNow else { return false }
            let fitting = open.content.fittingSize
            return fitting.height > 0 && open.popover.contentSize == fitting && open.content.frame.size == fitting
        }
        let open = try XCTUnwrap(openPopoverNow, "the popover did not open", file: file, line: line)
        shown = open.popover
        return open
    }

    /// Every size the content view is given from here on, in order.
    private func recordSizes(of content: NSView) -> SizeLog {
        let log = SizeLog()
        content.postsFrameChangedNotifications = true
        log.observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: content,
                                                              queue: nil) { [weak content] _ in
            MainActor.assumeIsolated {
                guard let content else { return }
                log.sizes.append(content.frame.size)
            }
        }
        return log
    }

    @MainActor
    final class SizeLog {
        var sizes: [NSSize] = []
        var observer: NSObjectProtocol?
        deinit { observer.map(NotificationCenter.default.removeObserver) }
    }

    func testAPopoverLeftShortIsMadeAsTallAsItsContent() throws {
        let (popover, content) = try openPopover()
        let fitting = content.fittingSize
        XCTAssertEqual(popover.contentSize, fitting, "SwiftUI's own size at the start")

        // Every size the content takes is recorded: that it was short, and only
        // then whole, is read from the record, whenever the test gets to look.
        let log = recordSizes(of: content)
        let short = NSSize(width: fitting.width, height: fitting.height - 154)
        popover.contentSize = short
        let isShort: (NSSize) -> Bool = { $0.height < fitting.height - 0.5 }
        TestWait.until("the content to be short and then whole again") {
            log.sizes.contains(where: isShort) && popover.contentSize == fitting && content.frame.size == fitting
        }
        let firstShort = try XCTUnwrap(log.sizes.firstIndex(where: isShort), "short, as after the race: the content's sizes were \(log.sizes)")
        XCTAssertTrue(log.sizes[firstShort...].contains(fitting), "made whole after it was short: the content's sizes were \(log.sizes)")
        // At rest it is at the size it was given. The keeper may look before that, when the Mac
        // stalls for its 0.3 s between two steps: then it was short all the same, and never shorter.
        let shortest = try XCTUnwrap(log.sizes.map(\.height).min())
        XCTAssertGreaterThanOrEqual(shortest, short.height - 0.5, "never shorter than the wrong size it was given")
        XCTAssertEqual(popover.contentSize, fitting)
        XCTAssertEqual(content.frame.size, fitting, "the content is whole again")
    }

    func testAPopoverLeftTallIsBroughtBackToItsContent() throws {
        let (popover, content) = try openPopover()
        let fitting = content.fittingSize
        popover.contentSize = NSSize(width: fitting.width, height: fitting.height + 80)
        XCTAssertNotEqual(popover.contentSize, fitting, "tall, as after the race")
        TestWait.until("the popover to be brought back to its content") { popover.contentSize == fitting }
        XCTAssertEqual(popover.contentSize, fitting)
    }

    /// What the keeper is for: without it the wrong size stays.
    func testWithoutTheKeeperTheWrongSizeStays() throws {
        model.keeps = false
        let (popover, content) = try openPopover()
        let fitting = content.fittingSize
        let short = NSSize(width: fitting.width, height: fitting.height - 154)
        popover.contentSize = short
        // Nothing is due to happen, so there is no state to wait for: the time
        // in which the keeper would have acted, and that much again.
        drain(PopoverContentSizeKeeper.KeeperView.settleDelay * 2 + 0.3)
        XCTAssertEqual(popover.contentSize, short)
        XCTAssertEqual(content.fittingSize, fitting, "and the content still asks for its full size")
    }

    private func drain(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    func testThePopoverStillFollowsItsContent() throws {
        let (popover, content) = try openPopover()
        let before = popover.contentSize
        model.lines = 0
        // The empty list reaches SwiftUI, then the full one, as when a reload empties the list and the page fills it again.
        TestWait.forMainQueue()
        model.lines = 9
        TestWait.until("the popover to follow its content to two more lines") {
            abs(popover.contentSize.height - (before.height + 44)) <= 0.5 && popover.contentSize == content.fittingSize
        }
        XCTAssertEqual(popover.contentSize.height, before.height + 44, accuracy: 0.5)
        XCTAssertEqual(popover.contentSize, content.fittingSize)
    }

    func testOnlyARealDifferenceThatFitsTheScreenIsCorrected() {
        let screen = NSSize(width: 1512, height: 944)
        let fitting = NSSize(width: 262, height: 536)
        XCTAssertEqual(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 334), fitting: fitting, screen: screen), fitting)
        XCTAssertEqual(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 600), fitting: fitting, screen: screen), fitting)
        XCTAssertNil(PopoverContentSizeKeeper.correction(shown: fitting, fitting: fitting, screen: screen))
        XCTAssertNil(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 536.4), fitting: fitting, screen: screen),
                     "a rounding difference")
        XCTAssertNil(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 334), fitting: .zero, screen: screen),
                     "content not laid out yet")
        XCTAssertNil(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 334), fitting: NSSize(width: 262, height: 1200),
                                                         screen: screen), "taller than the screen: SwiftUI's own limit stands")
        XCTAssertEqual(PopoverContentSizeKeeper.correction(shown: NSSize(width: 262, height: 334), fitting: fitting, screen: nil), fitting)
    }
}
