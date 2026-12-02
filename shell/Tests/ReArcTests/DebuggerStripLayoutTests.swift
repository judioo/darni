import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The controlled-tab strip, laid out off screen (never ordered in, far off any display) and
/// read as VoiceOver reads it.
///
/// Owner, 2026-12-02 (1741): after Stop, the extension attached again and the strip came back
/// with "Turn Off <Extension>" where Stop had just been, so a second click there switched the
/// extension off. The strip is centred and Turn Off was added inside it, after Stop: it grew to
/// both sides and Stop moved left. Now the row with Stop never changes with Turn Off, and Turn
/// Off is in a row of its own under it.
@MainActor
final class DebuggerStripLayoutTests: XCTestCase {
    private struct Frames {
        var stop: NSRect
        var turnOff: [NSRect]
        /// The buttons' labels in the order VoiceOver meets them.
        var order: [String]
    }

    private func settle(_ host: NSView) {
        for _ in 0 ..< 2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func buttonLabels(in root: Any, depth: Int = 0) -> [String] {
        let node = root as AnyObject
        guard depth < 16 else { return [] }
        var found: [String] = []
        if let label = node.accessibilityLabel?() as String?, label == DebuggerSessionText.stopLabel || label.hasPrefix("Turn Off ") {
            found.append(label)
        }
        for child in (node.accessibilityChildren?() as [Any]?) ?? [] { found += buttonLabels(in: child, depth: depth + 1) }
        return found
    }

    /// The strip as the page's layer places it: at the top of the page's area, centred.
    private func frames(text: String, turnOff: [String], width: CGFloat = 900) throws -> Frames {
        let strip = ZStack(alignment: .top) {
            Color.clear
            DebuggerStrip(text: text, turnOff: turnOff.map { ($0, {}) }, stop: {})
                .padding(.top, 8)
        }
        .frame(width: width, height: 300)
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: width, height: 300),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: strip)
        window.contentView = host
        settle(host)
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        _ = host.accessibilityChildren()
        settle(host)
        let stop = try XCTUnwrap(AccessibilityTree.element(labelled: DebuggerSessionText.stopLabel, in: host)?.accessibilityFrame?(),
                                 "no Stop button in '\(text)'")
        let off = try turnOff.map { label in
            try XCTUnwrap(AccessibilityTree.element(labelled: label, in: host)?.accessibilityFrame?(), "no '\(label)' button")
        }
        return Frames(stop: stop, turnOff: off, order: buttonLabels(in: host))
    }

    private let names = ["Claude", "ChatGPT", "A", "An Extension With A Remarkably Long Name For Its Toolbar"]

    func testStopStaysWhereItIsWhenTurnOffAppears() throws {
        for name in names {
            let text = "\(name) is controlling this tab"
            let before = try frames(text: text, turnOff: [])
            let after = try frames(text: text, turnOff: ["Turn Off \(name)"])
            XCTAssertEqual(before.stop, after.stop, "\(name): Stop moved when Turn Off appeared")
            XCTAssertGreaterThan(before.stop.width, 10)
        }
    }

    func testTurnOffIsNeverWhereStopIsOrWas() throws {
        for width in [900, 420] as [CGFloat] {
            for name in names {
                let text = "\(name) is controlling this tab"
                let before = try frames(text: text, turnOff: [], width: width)
                let after = try frames(text: text, turnOff: ["Turn Off \(name)"], width: width)
                let turnOff = try XCTUnwrap(after.turnOff.first)
                XCTAssertFalse(turnOff.intersects(before.stop), "\(name) at \(width): Turn Off \(turnOff) is where Stop was \(before.stop)")
                XCTAssertFalse(turnOff.intersects(after.stop), "\(name) at \(width): Turn Off \(turnOff) covers Stop \(after.stop)")
                // Screen coordinates: y grows upwards. Turn Off is under the strip's row, whatever its width.
                XCTAssertLessThanOrEqual(turnOff.maxY, after.stop.minY, "\(name) at \(width): Turn Off is not under the row with Stop")
                XCTAssertLessThan(after.stop.midY - turnOff.midY, 60, "and it is right under it")
            }
        }
    }

    func testTwoExtensionsToTurnOffLeaveStopAloneToo() throws {
        let text = "2 extensions are controlling this tab"
        let before = try frames(text: text, turnOff: [])
        let after = try frames(text: text, turnOff: ["Turn Off Claude", "Turn Off ChatGPT"])
        XCTAssertEqual(before.stop, after.stop)
        XCTAssertEqual(after.turnOff.count, 2)
        for turnOff in after.turnOff {
            XCTAssertFalse(turnOff.intersects(after.stop))
            XCTAssertLessThanOrEqual(turnOff.maxY, after.stop.minY)
        }
        XCTAssertFalse(after.turnOff[0].intersects(after.turnOff[1]))
    }

    func testStopComesBeforeTurnOff() throws {
        let after = try frames(text: "Claude is controlling this tab", turnOff: ["Turn Off Claude"])
        XCTAssertEqual(after.order, ["Stop", "Turn Off Claude"])
        XCTAssertEqual(try frames(text: "Claude is controlling this tab", turnOff: []).order, ["Stop"])
    }

    /// A notice drawn under the strip (sessions with no tab) leaves room for the Turn Off row.
    func testTheStripsRoomGrowsDownwardsByTheTurnOffRow() {
        XCTAssertEqual(DebuggerStripMetrics.height(offersTurnOff: false), ShellToastView.height, "one row, as before")
        XCTAssertEqual(DebuggerStripMetrics.room(offersTurnOff: false), ShellToastView.height + 6, "as before 1741")
        XCTAssertEqual(DebuggerStripMetrics.height(offersTurnOff: true),
                       ShellToastView.height + DebuggerStripMetrics.rowSpacing + DebuggerStripMetrics.turnOffRowHeight)

        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-strip-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://example.com/a")!)
        XCTAssertEqual(model.debuggerStripRoom(overTabs: [tab.id]), 0, "no strip")
        model.stopDebuggerSession = { _ in }
        model.debuggerSessionAttached(DebuggerSession(id: 1, tabID: tab.id, extensionID: "fcoeoabgfenejglbffodgkkbkcdhcgfn", extensionName: "Claude"))
        XCTAssertEqual(model.debuggerStripRoom(overTabs: [tab.id]), DebuggerStripMetrics.room(offersTurnOff: false))
        // Stop, and the extension attaches again: Turn Off is offered.
        model.stopDebugging(tab: tab.id)
        model.debuggerSessionDetached(1, reason: 1)
        XCTAssertEqual(model.debuggerStripRoom(overTabs: [tab.id]), 0)
        model.debuggerSessionAttached(DebuggerSession(id: 2, tabID: tab.id, extensionID: "fcoeoabgfenejglbffodgkkbkcdhcgfn", extensionName: "Claude"))
        XCTAssertEqual(model.debuggerStripRoom(overTabs: [tab.id]), DebuggerStripMetrics.room(offersTurnOff: true))
    }
}
