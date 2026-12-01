import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The line under "Open New Windows as Tabs" in an extension's menu is wrapped
/// (1615 clips, point 7: as one line it made the extension tile's menu 599 pt
/// wide). Its words are security's and stay exactly as they are.
@MainActor
final class ExtensionMenuNoteWidthTests: XCTestCase {
    private static let wording = "This only changes where the extension\u{2019}s windows open. It gives the extension no new access."

    /// The extension tile's menu as AppKit lays it out: its own items, then the note's lines.
    private func menu(note lines: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Manage Extensions…", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Pin Window Opener", action: nil, keyEquivalent: ""))
        let toggle = NSMenuItem(title: ExtensionWindowsAsTabs.label, action: nil, keyEquivalent: "")
        toggle.state = .on
        menu.addItem(toggle)
        for line in lines {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    func testTheWordingIsSecuritysExactly() {
        XCTAssertEqual(ExtensionWindowsAsTabs.note, Self.wording)
        XCTAssertEqual(ExtensionWindowsAsTabsToggle.noteLines.joined(separator: " "), Self.wording,
                       "wrapping changed a word, a mark or the order")
        XCTAssertGreaterThan(ExtensionWindowsAsTabsToggle.noteLines.count, 1)
        XCTAssertLessThanOrEqual(ExtensionWindowsAsTabsToggle.noteLines.count, 4)
        for line in ExtensionWindowsAsTabsToggle.noteLines {
            XCTAssertEqual(line, line.trimmingCharacters(in: .whitespaces))
            XCTAssertFalse(line.isEmpty)
        }
    }

    /// As one line the menu is as wide as the sentence; wrapped it is an ordinary menu's width.
    func testTheMenuIsANormalWidthWithTheNoteWrapped() {
        let before = menu(note: [ExtensionWindowsAsTabs.note]).size.width
        XCTAssertGreaterThan(before, 500, "the menu no longer models the fault: \(before) pt with the note on one line")
        let after = menu(note: ExtensionWindowsAsTabsToggle.noteLines).size.width
        XCTAssertLessThanOrEqual(after, 300, "the extension tile's menu is \(after) pt wide")
        // No wider than the note's line width asks for, with a menu's own margins.
        let plain = menu(note: []).size.width
        XCTAssertLessThanOrEqual(after, max(plain, MenuNote.lineWidth + 60))
    }

    func testEveryLineFitsTheWidthInTheMenusFont() {
        let font = NSFont.menuFont(ofSize: 0)
        for line in ExtensionWindowsAsTabsToggle.noteLines {
            let width = (line as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, MenuNote.lineWidth + 1, "\"\(line)\" is \(width) pt")
        }
    }

    func testWrappingKeepsWholeWordsInOrder() {
        XCTAssertEqual(MenuNote.lines("one two three", width: 10_000), ["one two three"])
        XCTAssertEqual(MenuNote.lines("one two three", width: 1), ["one", "two", "three"], "a word wider than the line has a line to itself")
        XCTAssertEqual(MenuNote.lines("  one   two  ", width: 10_000), ["one two"])
        XCTAssertEqual(MenuNote.lines("", width: 100), [])
        let text = "The quick brown fox jumps over the lazy dog and keeps going for a while longer"
        XCTAssertEqual(MenuNote.lines(text, width: 120).joined(separator: " "), text)
    }
}
