import Foundation
import XCTest

/// A click that is a question's of Darni's (`DarniQuestions.takesClick`) is never what is under it
/// (consistency REVIEW-5f7a44b76-9d4c690ac should 1; docs/PATTERNS.md, the question paragraph).
/// Every local monitor of a mouse press or release in the app either acts on the click and asks
/// `takesClick` first, as every key path asks `questionTakesKey`, or is named here with why it
/// does not act. A new monitor fails here until it is one of the two.
final class DarniQuestionClickMonitorTests: XCTestCase {
    /// Monitors that act on a click: each asks `DarniQuestions.shared.takesClick` first.
    private static let acting: Set<String> = [
        "ReArc/Sidebar/SplitContentView.swift",     // PaneClickMonitor: makes the pane the split's focus
        "ReArc/Sidebar/SidebarListTable.swift",     // ⌃⇧-click: selects rows
        "ReArc/Sidebar/SidebarRenameField.swift",   // a click outside ends (commits) the rename
        "ReArc/Sidebar/FavoritesRowView.swift",     // a double-click on a favourite renames it
    ]

    /// Monitors that see clicks but do not act on them, and why.
    private static let notActing: [String: String] = [
        "ReArc/Sidebar/SidebarHoverPreview.swift": "a press only closes the hover card, which a question hides anyway",
        "ReArc/Sidebar/SplitDropZone.swift": "DragSessionEndMonitor ends a drag that is over; it opens or moves nothing",
        "ReArc/Sidebar/AddressBarContainer.swift": "samples the pointer to show or hide the auto-hidden address bar",
        "ReArc/BrowserViewModel+CommandBarRouting.swift":
            "ShellKeyMonitor: its Peek path asks the question itself (handlePeekMouse); a click otherwise notes input "
            + "and closes the command bar of another window, as any click there does",
        "ReArc/Chromium/ChromiumSelfTest.swift": "records where the self-test's own posted clicks landed, for its log",
    ]

    private static let mouseButtonEvents = ["MouseDown", "MouseUp"]

    private var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    /// Files under Sources with a local monitor whose event mask names a mouse press or release.
    private func clickMonitorFiles() throws -> Set<String> {
        var found: Set<String> = []
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            var rest = text[...]
            while let call = rest.range(of: "addLocalMonitorForEvents(") {
                // The mask is what follows `matching:` up to the handler.
                let tail = rest[call.upperBound...]
                let end = tail.firstIndex(where: { $0 == "{" }) ?? tail.endIndex
                let mask = tail[..<end]
                if Self.mouseButtonEvents.contains(where: { mask.contains($0) }) {
                    found.insert(String(url.path.dropFirst(sourcesRoot.path.count + 1)))
                }
                rest = tail
            }
        }
        return found
    }

    func testEveryClickMonitorAsksTheQuestionOrSaysWhyNot() throws {
        let found = try clickMonitorFiles()
        let named = Self.acting.union(Self.notActing.keys)
        XCTAssertEqual(found.subtracting(named).sorted(), [],
                       "a click monitor that is neither acting (asks DarniQuestions.shared.takesClick) nor named with a reason")
        XCTAssertEqual(named.subtracting(found).sorted(), [], "named here, but no click monitor is left in it")
        XCTAssertTrue(Self.acting.isDisjoint(with: Self.notActing.keys))
        for file in Self.acting {
            let text = try String(contentsOf: sourcesRoot.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains("DarniQuestions.shared.takesClick("), "\(file) acts on a click without asking the question")
        }
        for (file, reason) in Self.notActing {
            XCTAssertFalse(reason.isEmpty, file)
        }
    }

    /// PATTERNS.md states the rule and points here.
    func testThePatternsSayTheRule() throws {
        let patterns = sourcesRoot.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/PATTERNS.md")
        let text = try String(contentsOf: patterns, encoding: .utf8)
        XCTAssertTrue(text.contains("`DarniQuestions.takesClick`"))
        XCTAssertTrue(text.contains("`DarniQuestionClickMonitorTests`"))
    }
}
