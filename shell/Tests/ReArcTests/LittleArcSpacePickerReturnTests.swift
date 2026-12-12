import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The capture menu's "Send To…" sent to the first match after ↓ and Return
/// (found on screen 2026-12-07, `CaptureResultMenuShellTests`): its field
/// writes its unchanged text back on Return, and every write put the
/// highlight on row 0. Little Darni's space picker has the same kind of field
/// and the same keys, but keeps its highlight as a space, not a position, and
/// a write of the same text changes nothing: the same keys choose the
/// highlighted space. The picker is in a borderless window far off screen,
/// never ordered in, and gets its keys through the window as AppKit delivers
/// them.
@MainActor
final class LittleArcSpacePickerReturnTests: XCTestCase {
    private final class Chosen { var ids: [Space.ID] = [] }

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    func testTypeDownReturnChoosesTheHighlightedSpace() throws {
        let store = SidebarStore(spaces: [Space(name: "Alpha One")])
        let profile = store.activeProfileID
        store.addSpace(name: "Alpha Two", profileID: profile)
        store.addSpace(name: "Beta", profileID: profile)
        let little = store.createLittleArcWindow(url: URL(string: "https://little.test/")!, profileID: profile)
        let sections = LittleArcOpenInMenu.sections(store: store, windowID: little.id)
        let matches = LittleArcSpacePicker.choosable(LittleArcSpacePicker.rows(for: sections, query: "alp"))
        XCTAssertEqual(matches.count, 2, "Alpha One and Alpha Two")
        guard matches.count == 2 else { return }

        let chosen = Chosen()
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: LittleArcSpacePickerView(
            sections: sections, space: { store.listedSpace(withID: $0) }, choose: { chosen.ids.append($0) }, close: {},
            takesFocus: false))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        spin()
        let field = try XCTUnwrap(CommandBarOverlay.field(in: window, placeholder: LittleArcSpacePicker.placeholder))
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("alp", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin()
        window.sendEvent(try key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!), in: window))
        spin()
        XCTAssertEqual(chosen.ids, [], "↓ only moves the highlight")
        window.sendEvent(try key(36, "\r", in: window))
        spin()
        XCTAssertEqual(chosen.ids, [matches[1]], "Return chooses the highlighted space, not the first match")
    }
}
