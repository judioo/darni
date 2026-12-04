import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// What a window holds under the question: something that had the keyboard.
private final class ConfirmTestOwnerView: NSView {
    var keys: [UInt16] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
}

/// Owner, 2026-11-20 (everything looks Darni), follow-up of 2026-12-03: the question asked
/// before a page changes session ("Move to Work?") was the system's alert sheet. It is a
/// Darni prompt now, drawn in the window it is asked of (`SessionCrossingPrompt`,
/// `DarniConfirm`). What the alert did stays: Cancel and one action, Return is the action,
/// Esc is Cancel, and nothing moves before an answer.
///
/// The prompt is hosted in a window off every screen that is never ordered in. No event is
/// posted: a key is handed to the window's first responder, as AppKit hands it.
@MainActor
final class DarniConfirmTests: XCTestCase {
    private func key(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false, characters: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: keyCode)!
    }

    /// Every label and text value under `root`, as an assistive client reads them.
    private func said(under root: Any) -> [String] {
        func walk(_ root: Any, _ depth: Int) -> [String] {
            let node = root as AnyObject
            guard depth < 20 else { return [] }
            let value = (node as? NSObject)?.value(forKey: "accessibilityValue") as? String
            var found = [node.accessibilityLabel?() as String?, value].compactMap { $0 }
            for child in (node.accessibilityChildren?() as [Any]?) ?? [] { found += walk(child, depth + 1) }
            return found
        }
        return walk(root, 0)
    }

    private func button(_ label: String, under root: Any) -> AnyObject? {
        AccessibilityTree.elements(labelled: label, in: root, maxDepth: 20).first { ($0.accessibilityRole?() as NSAccessibility.Role?) == .button }
    }

    private func find<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
        guard let view else { return nil }
        if let match = view as? V { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    // MARK: Move to Profile, on a browser window's own modifier

    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let window: NSWindow
        let owner: ConfirmTestOwnerView
        let tab: Tab
        let home: Space.ID
        let workSpace: Space.ID

        var movedToWork: Bool { model.store.spaceContaining(tabID: tab.id) == workSpace }
    }

    /// A browser window as far as the question goes: the model, a view that has the
    /// keyboard, and the window's two questions over it. Two profiles; one tab at home.
    private func make(isOwner: Bool = true) throws -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-confirm-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let home = store.activeSpaceID
        let tab = store.addTab(kind: .today, title: "Tea", url: URL(string: "https://tea.test/")!)
        let work = store.addProfile(name: "Work")
        let workSpace = store.spaces(in: work.id)[0].id

        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let owner = ConfirmTestOwnerView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let host = NSHostingView(rootView: Color.clear.modifier(BrowserSessionCrossingPrompts(model: model, window: nil, isOwner: isOwner)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView?.addSubview(owner)
        window.contentView?.addSubview(host)
        model.keyWindowProvider = { [weak window] in window }
        addTeardownBlock { @MainActor in window.close() }
        XCTAssertTrue(window.makeFirstResponder(owner), "something has the keyboard before the question")
        return Made(model: model, window: window, owner: owner, tab: tab, home: home, workSpace: workSpace)
    }

    /// The question is up in the window and has the keyboard.
    private func ask(_ made: Made) throws -> DarniConfirmKeyView {
        made.model.requestProfileMove([made.tab.id], toSpace: made.workSpace)
        XCTAssertNotNil(made.model.pendingProfileMove, "the move waits for an answer")
        XCTAssertTrue(TestWait.until("the question is in the window", timeout: 5) {
            self.find(DarniConfirmKeyView.self, in: made.window.contentView)?.holdsKeyboard == true
        })
        return try XCTUnwrap(find(DarniConfirmKeyView.self, in: made.window.contentView))
    }

    private func waitUntilGone(_ made: Made) {
        XCTAssertTrue(TestWait.until("the question left the window", timeout: 5) {
            self.find(DarniConfirmKeyView.self, in: made.window.contentView) == nil
        })
    }

    func testTheQuestionIsDrawnInTheWindowAndIsNoSheet() throws {
        let made = try make()
        XCTAssertNil(find(DarniConfirmKeyView.self, in: made.window.contentView), "nothing is asked yet")
        _ = try ask(made)
        XCTAssertNil(made.window.attachedSheet, "no system sheet")
        XCTAssertTrue(made.window.sheets.isEmpty)
        XCTAssertNil(NSApp.modalWindow, "and no modal alert")
        XCTAssertFalse(made.movedToWork, "nothing moves before an answer")
        XCTAssertEqual(made.model.profileMoveMessage(try XCTUnwrap(made.model.pendingProfileMove)).title, "Move to Work?")
    }

    func testTheQuestionReadsAsItsTitleMessageAndTwoButtons() throws {
        let made = try make()
        _ = try ask(made)
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        let text = made.model.profileMoveMessage(try XCTUnwrap(made.model.pendingProfileMove))
        let host = try XCTUnwrap(made.window.contentView)
        XCTAssertTrue(TestWait.until("the buttons are in the accessibility tree", timeout: 5) { self.button("Move", under: host) != nil })
        XCTAssertNotNil(button("Cancel", under: host), "Cancel")
        XCTAssertNotNil(button(text.action, under: host), "the action, in the model's word")
        let said = said(under: host)
        XCTAssertTrue(said.contains(text.title), "the title is read: \(said)")
        XCTAssertTrue(said.contains(text.message), "the message is read: \(said)")
    }

    func testReturnIsTheActionAndTheKeyboardGoesBack() throws {
        let made = try make()
        let keys = try ask(made)
        keys.keyDown(with: key(36))
        XCTAssertNil(made.model.pendingProfileMove)
        XCTAssertTrue(made.movedToWork, "Return moved the tab, as the alert's default button did")
        XCTAssertTrue(made.window.firstResponder === made.owner, "whoever had the keyboard has it again")
        waitUntilGone(made)
    }

    func testEnterOnTheKeypadIsTheActionToo() throws {
        let made = try make()
        let keys = try ask(made)
        keys.keyDown(with: key(76))
        XCTAssertTrue(made.movedToWork)
    }

    func testEscIsCancelAndNothingMoves() throws {
        let made = try make()
        let keys = try ask(made)
        keys.keyDown(with: key(53))
        XCTAssertNil(made.model.pendingProfileMove, "the question is answered")
        XCTAssertFalse(made.movedToWork, "Esc moved nothing")
        XCTAssertEqual(made.model.store.spaceContaining(tabID: made.tab.id), made.home)
        XCTAssertTrue(made.window.firstResponder === made.owner)
        waitUntilGone(made)
    }

    func testCommandPeriodIsCancel() throws {
        let made = try make()
        let keys = try ask(made)
        XCTAssertTrue(keys.performKeyEquivalent(with: key(47, .command, characters: ".")))
        XCTAssertNil(made.model.pendingProfileMove)
        XCTAssertFalse(made.movedToWork)
    }

    /// Security's rule: a page never changes session silently. The Return that chose a
    /// menu row is still down when the question that row asked shows; its repeats answer nothing.
    func testAHeldReturnOrEscAnswersNothing() throws {
        let made = try make()
        let keys = try ask(made)
        keys.keyDown(with: key(36, repeated: true))
        keys.keyDown(with: key(76, repeated: true))
        keys.keyDown(with: key(53, repeated: true))
        XCTAssertNotNil(made.model.pendingProfileMove, "the question still waits")
        XCTAssertFalse(made.movedToWork)
        XCTAssertTrue(keys.holdsKeyboard)
    }

    func testNoOtherKeyAnswersOrReachesWhatIsUnderTheQuestion() throws {
        let made = try make()
        let keys = try ask(made)
        // Space, Tab, a letter, an arrow, and Return with a modifier held.
        for event in [key(49), key(48), key(0, characters: "a"), key(125), key(36, .command), key(36, .shift), key(53, .option)] {
            keys.keyDown(with: event)
        }
        XCTAssertNotNil(made.model.pendingProfileMove, "the question still waits")
        XCTAssertFalse(made.movedToWork)
        XCTAssertTrue(made.owner.keys.isEmpty, "the view under the question took no key")
        XCTAssertTrue(keys.holdsKeyboard)
    }

    func testTheButtonsAnswerAsTheKeysDo() throws {
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        var made = try make()
        _ = try ask(made)
        var host = try XCTUnwrap(made.window.contentView)
        XCTAssertTrue(TestWait.until("Cancel is in the accessibility tree", timeout: 5) { self.button("Cancel", under: host) != nil })
        XCTAssertEqual(button("Cancel", under: host)?.accessibilityPerformPress?(), true)
        XCTAssertNil(made.model.pendingProfileMove)
        XCTAssertFalse(made.movedToWork, "Cancel moved nothing")
        XCTAssertTrue(made.window.firstResponder === made.owner, "the keyboard went back")

        made = try make()
        _ = try ask(made)
        host = try XCTUnwrap(made.window.contentView)
        XCTAssertTrue(TestWait.until("Move is in the accessibility tree", timeout: 5) { self.button("Move", under: host) != nil })
        XCTAssertEqual(button("Move", under: host)?.accessibilityPerformPress?(), true)
        XCTAssertTrue(made.movedToWork, "Move moved the tab")
        XCTAssertTrue(made.window.firstResponder === made.owner)
    }

    /// One model serves every window: an answer given in another window takes the question
    /// down here, and the keyboard goes back all the same.
    func testAnAnswerGivenElsewhereTakesTheQuestionDown() throws {
        let made = try make()
        _ = try ask(made)
        made.model.pendingProfileMove = nil
        waitUntilGone(made)
        XCTAssertTrue(TestWait.until("the keyboard went back", timeout: 5) { made.window.firstResponder === made.owner })
        XCTAssertFalse(made.movedToWork)
    }

    func testAWindowThatIsNotTheKeyOneAsksNothing() throws {
        let made = try make(isOwner: false)
        made.model.requestProfileMove([made.tab.id], toSpace: made.workSpace)
        TestWait.forMainQueue(turns: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(find(DarniConfirmKeyView.self, in: made.window.contentView), "the key window alone asks")
        XCTAssertTrue(made.window.firstResponder === made.owner)
    }

    /// When whoever had the keyboard has left the window, the window itself has it: the
    /// model's own rule then gives it to the shown page (`shownPageTakesKeyboardNobodyHas`).
    func testTheKeyboardGoesToTheWindowWhenItsOwnerHasGone() throws {
        let made = try make()
        let keys = try ask(made)
        made.owner.removeFromSuperview()
        keys.keyDown(with: key(53))
        XCTAssertTrue(made.window.firstResponder === made.window)
    }

    // MARK: A space's Change Profile uses the same prompt

    func testASpacesChangeOfProfileAsksWithTheSamePrompt() throws {
        let made = try make()
        let work = try XCTUnwrap(made.model.store.space(withID: made.workSpace)?.profileID)
        made.model.pendingSpaceProfileChange = SpaceProfileChange(spaceID: made.home, profileID: work)
        XCTAssertTrue(TestWait.until("the question is in the window", timeout: 5) {
            self.find(DarniConfirmKeyView.self, in: made.window.contentView)?.holdsKeyboard == true
        })
        XCTAssertNil(made.window.attachedSheet)
        let keys = try XCTUnwrap(find(DarniConfirmKeyView.self, in: made.window.contentView))
        keys.keyDown(with: key(53))
        XCTAssertNil(made.model.pendingSpaceProfileChange)
        XCTAssertNotEqual(made.model.store.space(withID: made.home)?.profileID, work, "Esc changed nothing")
    }

    // MARK: The component and its users

    func testTheCardFitsANarrowWindow() {
        XCTAssertEqual(DarniConfirm.width(in: 900), 400)
        XCTAssertEqual(DarniConfirm.width(in: 360), 328, "a sheet 360 wide: 16 pt each side")
        XCTAssertEqual(DarniConfirm.width(in: 100), 240, "never narrower than its buttons need")
    }

    /// The four places that ask before a page changes session ask with the Darni prompt,
    /// and neither it nor its card is written with the system's alert.
    func testEverySessionCrossingQuestionUsesTheDarniPrompt() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        func text(_ path: String) throws -> String { try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8) }
        for path in ["Prompts/SessionCrossingPrompt.swift", "Prompts/DarniConfirm.swift"] {
            let code = try text(path).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined(separator: "\n")
            for stock in [".alert(", "NSAlert", ".confirmationDialog(", ".sheet("] {
                XCTAssertFalse(code.contains(stock), "\(path) uses \(stock)")
            }
        }
        XCTAssertTrue(try text("BrowserView.swift").contains("BrowserSessionCrossingPrompts(model: model, window: windowID, isOwner: isKeyWindowSheetOwner)"))
        XCTAssertTrue(try text("Sidebar/SpaceEditorView.swift").contains(".modifier(SessionCrossingPrompt("))
        XCTAssertTrue(try text("LittleArc/LittleArcWindowView.swift").contains(".modifier(SessionCrossingPrompt("))
        // The old wrapper round the system's alert is gone everywhere.
        let all = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let file = all?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let code = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(code.contains("SessionCrossingAlert"), "\(file.lastPathComponent) still names SessionCrossingAlert")
        }
    }
}
