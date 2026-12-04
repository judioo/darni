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

/// The question's clock in a test: it moves only when the test moves it.
private final class ConfirmTestClock {
    var now: TimeInterval = 1000
}

/// A window that says whose popover or menu it is, with nothing put on screen.
private final class ConfirmTestChildWindow: NSWindow {
    weak var owner: NSWindow?
    override var parent: NSWindow? {
        get { owner }
        set { owner = newValue }
    }
}

/// A question shown the way a window shows it, that counts each time its card has left.
private struct ConfirmGoneProbe: View {
    let model: BrowserViewModel
    let gone: () -> Void

    var body: some View {
        Color.clear.modifier(SessionCrossingPrompt(
            text: model.pendingProfileMove.map(model.profileMoveMessage),
            isPresented: { model.pendingProfileMove != nil },
            cancel: { model.pendingProfileMove = nil },
            confirm: { model.confirmProfileMove() },
            gone: gone
        ))
    }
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
    /// The time the question reads (`DarniConfirmKeyView.clock`), set by `make`.
    private let clock = ConfirmTestClock()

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

    /// The first view of a kind. A hold, put in the window while the card is on its way
    /// (`DarniQuestions.expect`), is not the card's key view.
    private func find<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
        guard let view else { return nil }
        if let match = view as? V, (match as? DarniConfirmKeyView)?.isHold != true { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    // MARK: Move to Profile, on a browser window's own modifier

    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let window: NSWindow
        let id: SidebarWindowID
        let owner: ConfirmTestOwnerView
        let tab: Tab
        let home: Space.ID
        let workSpace: Space.ID

        var movedToWork: Bool { model.store.spaceContaining(tabID: tab.id) == workSpace }
    }

    /// A browser window as far as the question goes: the model, a view that has the
    /// keyboard, and the window's two questions over it. Two profiles; one tab at home.
    /// The window is on the model's record as the key browser window, as `BrowserView`
    /// puts it there; with `isOwner` false another browser window is the key one.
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
        let id = SidebarWindowID()
        store.registerWindow(id)
        model.noteBrowserWindow(window, id: id)
        if !isOwner {
            let other = SidebarWindowID()
            store.registerWindow(other)
            store.windowBecameKey(other)
        }
        let host = NSHostingView(rootView: Color.clear.modifier(BrowserSessionCrossingPrompts(model: model, window: id, isOwner: isOwner)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView?.addSubview(owner)
        window.contentView?.addSubview(host)
        model.keyWindowProvider = { [weak window] in window }
        let realClock = DarniConfirmKeyView.clock
        DarniConfirmKeyView.clock = { [clock] in clock.now }
        addTeardownBlock { @MainActor in
            window.close()
            DarniConfirmKeyView.clock = realClock
        }
        XCTAssertTrue(window.makeFirstResponder(owner), "something has the keyboard before the question")
        return Made(model: model, window: window, id: id, owner: owner, tab: tab, home: home, workSpace: workSpace)
    }

    /// The question is up in the window and has the keyboard. `read`: it has had it for a
    /// second, so Return is its answer; false leaves the clock where it took the keyboard.
    private func ask(_ made: Made, read: Bool = true) throws -> DarniConfirmKeyView {
        made.model.requestProfileMove([made.tab.id], toSpace: made.workSpace)
        XCTAssertNotNil(made.model.pendingProfileMove, "the move waits for an answer")
        XCTAssertTrue(TestWait.until("the question is in the window", timeout: 5) {
            self.find(DarniConfirmKeyView.self, in: made.window.contentView)?.holdsKeyboard == true
        })
        if read { clock.now += 1 }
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
        XCTAssertTrue(made.model.keyWindowHoldsQuestion, "the window's commands are off under this question too")
        let keys = try XCTUnwrap(find(DarniConfirmKeyView.self, in: made.window.contentView))
        keys.keyDown(with: key(53))
        XCTAssertNil(made.model.pendingSpaceProfileChange)
        XCTAssertNotEqual(made.model.store.space(withID: made.home)?.profileID, work, "Esc changed nothing")
    }

    // MARK: What was asked about changes before the answer (security, RC run condition 2)

    private func tabs(in space: Space.ID, of made: Made) -> [Tab.ID] {
        let content = made.model.store.content(for: space)
        return SidebarTree.tabs(content.pinned + content.today).map(\.id)
    }

    /// Move to Profile is asked for tab T, T is closed (⌘W's own call), and Move is given:
    /// T stays closed, nothing else moves, and the question went when T did.
    func testClosingTheOnlyTabAskedAboutWithdrawsTheQuestionAndMoveMovesNothing() throws {
        let made = try make()
        let other = made.model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        made.model.store.selectTab(made.tab.id)
        let keys = try ask(made)

        made.model.closeSelectedTab()
        XCTAssertNil(made.model.store.tab(withID: made.tab.id), "⌘W closed the tab the question was about")
        XCTAssertNil(made.model.pendingProfileMove, "nothing is left to ask about: the question is withdrawn")
        waitUntilGone(made)

        // The answer all the same: Return on the card as it leaves, and the model's own call.
        keys.keyDown(with: key(36))
        made.model.confirmProfileMove()
        XCTAssertNil(made.model.pendingProfileMove)
        XCTAssertTrue(tabs(in: made.workSpace, of: made).isEmpty, "nothing moved to the other profile")
        XCTAssertEqual(tabs(in: made.home, of: made), [other.id], "the other tab is where it was")
        XCTAssertNil(made.model.store.tab(withID: made.tab.id), "and the closed tab stays closed")
        XCTAssertTrue(made.model.store.archivedTabs.contains { $0.id == made.tab.id }, "in the archive, as ⌘W leaves a tab")
    }

    /// Asked for two tabs, one is closed: the question names the one that is left, and
    /// Move moves that one alone.
    func testClosingOneOfTheTabsAskedAboutLeavesAQuestionAboutTheRest() throws {
        let made = try make()
        let second = made.model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        let third = made.model.store.addTab(kind: .today, title: "Sugar", url: URL(string: "https://sugar.test/")!)
        made.model.requestProfileMove([made.tab.id, second.id], toSpace: made.workSpace)
        XCTAssertTrue(made.model.profileMoveMessage(try XCTUnwrap(made.model.pendingProfileMove)).message.hasPrefix("These 2 tabs "))

        made.model.store.selectTab(made.tab.id)
        made.model.closeSelectedTab()
        let left = try XCTUnwrap(made.model.pendingProfileMove, "a tab is left: the question stays")
        XCTAssertEqual(left.ids, [second.id], "and it is about that tab alone")
        XCTAssertTrue(made.model.profileMoveMessage(left).message.hasPrefix("This tab "), "it names what is left")

        made.model.confirmProfileMove()
        XCTAssertEqual(tabs(in: made.workSpace, of: made), [second.id], "the tab that was left moved")
        XCTAssertEqual(tabs(in: made.home, of: made), [third.id], "the tab that was never asked about stayed")
        XCTAssertNil(made.model.store.tab(withID: made.tab.id), "the closed tab stays closed")
    }

    /// A closed tab that comes back as itself (restored from the Library's archive) does
    /// not bring its question back, and no late answer moves it.
    func testATabRestoredAfterItsQuestionWentIsNotAskedAboutAgain() throws {
        let made = try make()
        made.model.store.selectTab(made.tab.id)
        _ = try ask(made)
        made.model.closeSelectedTab()
        XCTAssertNil(made.model.pendingProfileMove)
        XCTAssertTrue(TestWait.until("the question is stored as it stands", timeout: 5) { made.model.askedProfileMove == nil })
        XCTAssertNotNil(made.model.store.restoreArchivedTab(made.tab.id))
        XCTAssertNotNil(made.model.store.tab(withID: made.tab.id), "the tab is back, the same tab")
        XCTAssertNil(made.model.pendingProfileMove, "its question is not")
        made.model.confirmProfileMove()
        XCTAssertEqual(made.model.store.spaceContaining(tabID: made.tab.id), made.home, "and no late answer moves it")
    }

    /// Asked for tab T, then a new tab (⌘T, a page chosen in the bar; and the New Tab
    /// command), then Move: the tab named when the question was asked moves, and no other.
    func testATabOpenedUnderTheQuestionIsNotMovedWithTheTabsAskedAbout() throws {
        let made = try make()
        let other = made.model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        made.model.store.selectTab(made.tab.id)
        _ = try ask(made)
        let before = Set(tabs(in: made.home, of: made))

        made.model.newTab()
        made.model.navigateCommandBar(to: URL(string: "about:blank")!)
        made.model.dismissCommandBar()
        _ = made.model.executeCommand(.newTab, commandID: nil)
        let opened = Set(tabs(in: made.home, of: made)).subtracting(before)
        XCTAssertEqual(opened.count, 2, "⌘T's tab and the New Tab command's")
        XCTAssertEqual(made.model.pendingProfileMove?.ids, [made.tab.id], "the question is still about the tab it named")
        XCTAssertTrue(made.model.profileMoveMessage(try XCTUnwrap(made.model.pendingProfileMove)).message.hasPrefix("This tab "))

        made.model.confirmProfileMove()
        XCTAssertEqual(tabs(in: made.workSpace, of: made), [made.tab.id], "the tab asked about moved, alone")
        XCTAssertEqual(Set(tabs(in: made.home, of: made)), opened.union([other.id]), "the new tabs and the other tab stayed")
    }

    /// Security's list, (iii): Move with no named tab left is a no-op. The answer arrives
    /// before anything has settled, with the stored question still naming the closed tab.
    func testMoveWithNoNamedTabLeftIsANoOp() throws {
        let made = try make()
        let model = made.model
        let other = model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        model.store.selectTab(made.tab.id)
        model.requestProfileMove([made.tab.id], toSpace: made.workSpace)
        model.closeSelectedTab()
        XCTAssertEqual(model.askedProfileMove?.ids, [made.tab.id], "as it was asked, not yet stored as it stands")
        let home = model.store.content(for: made.home)
        let work = model.store.content(for: made.workSpace)
        let archived = model.store.archivedTabs.map(\.id)

        model.confirmProfileMove()
        XCTAssertNil(model.askedProfileMove, "answered")
        XCTAssertEqual(model.store.content(for: made.home), home, "Move changed nothing where the tab was")
        XCTAssertEqual(model.store.content(for: made.workSpace), work, "and nothing where it was going")
        XCTAssertEqual(model.store.archivedTabs.map(\.id), archived, "the closed tab stays in the archive")
        XCTAssertEqual(tabs(in: made.home, of: made), [other.id])

        // The move itself, handed rows that are gone or never were.
        model.moveItemsToProfile([made.tab.id, UUID()], toSpace: made.workSpace)
        XCTAssertEqual(model.store.content(for: made.home), home)
        XCTAssertEqual(model.store.content(for: made.workSpace), work)
        XCTAssertNil(model.store.tab(withID: made.tab.id))
    }

    // MARK: The card keeps the keyboard while it is up (on screen 2026-12-04; security's list, i)

    /// ⌘T and then Esc under the question left it up with the page under the dimming
    /// taking every key. Whatever shows a page, or asks for the keyboard in the window,
    /// the card keeps it, and Esc is still its Cancel.
    func testTheCardKeepsTheKeyboardThroughNewTabAndATabShownAndEscCancels() throws {
        let made = try make()
        let model = made.model
        _ = model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        model.store.selectTab(made.tab.id)
        let keys = try ask(made)

        // ⌘T's own call and Esc in the bar, had the key got through: the bar closes and gives the page the keyboard.
        model.newTab()
        model.dismissCommandBar()
        model.restorePageFocus()
        // Another tab is shown under the card, and the window's shown page is asked to take a keyboard nobody has.
        model.selectNextTab()
        model.selectItem(atPosition: 1)
        model.shownPageTakesKeyboardNobodyHas(in: nil)
        // A view of the window asks for the keyboard, as a page or the bar's field does.
        XCTAssertFalse(made.window.makeFirstResponder(made.owner), "refused while the question is asked")
        XCTAssertFalse(made.window.makeFirstResponder(nil), "and the window does not take it either")
        // Every ask made above has had its turns.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(keys.holdsKeyboard, "the card has the keyboard")
        XCTAssertNotNil(model.pendingProfileMove, "and the question is still up")

        // Keys go to whoever has the keyboard in the window: nothing under the card gets one, and Esc cancels.
        for event in [key(0, characters: "x"), key(125), key(53)] { made.window.firstResponder?.keyDown(with: event) }
        XCTAssertTrue(made.owner.keys.isEmpty, "the view under the question took no key")
        XCTAssertNil(model.pendingProfileMove, "Esc cancelled the question")
        XCTAssertFalse(made.movedToWork)
        XCTAssertTrue(made.window.firstResponder === made.owner, "answered: whoever had the keyboard has it again")
    }

    /// The question counts as somebody having the keyboard even at a moment when it has
    /// not: asked before a page is given it, it takes it back.
    func testAQuestionWithoutTheKeyboardTakesItBeforeAPageCan() throws {
        let made = try make()
        // A question's key view newly in its window: it takes the keyboard a turn later.
        let keys = DarniConfirmKeyView(frame: .zero)
        made.window.contentView?.addSubview(keys)
        addTeardownBlock { @MainActor in
            keys.answered()
            keys.removeFromSuperview()
        }
        XCTAssertTrue(made.window.firstResponder === made.owner, "not yet")
        XCTAssertTrue(DarniQuestions.shared.keepKeyboard(in: made.window), "somebody has the keyboard in this window")
        XCTAssertTrue(keys.holdsKeyboard, "the question, from now")

        let other = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in other.close() }
        XCTAssertFalse(DarniQuestions.shared.keepKeyboard(in: other), "a window with no question: the keyboard is for whoever asks")

        keys.answered()
        XCTAssertTrue(made.window.firstResponder === made.owner, "answered: back to who had it before the question")
        XCTAssertFalse(DarniQuestions.shared.keepKeyboard(in: made.window))
        XCTAssertTrue(made.window.makeFirstResponder(nil), "and the keyboard is free again")

        // Both ways a page is given the keyboard without a click ask the question first.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let shown = try String(contentsOf: sources.appendingPathComponent("BrowserViewModel+SidebarKeyboard.swift"), encoding: .utf8)
        XCTAssertTrue(shown.contains("if DarniQuestions.shared.keepKeyboard(in: host) { return }"), "a tab shown by a key")
        let bar = try String(contentsOf: sources.appendingPathComponent("BrowserViewModel+Shortcuts.swift"), encoding: .utf8)
        XCTAssertTrue(bar.contains("if DarniQuestions.shared.keepKeyboard(in: self.keyWindowProvider()) { return }"), "the command bar closing")
    }

    // MARK: Return waits until the question has been in front a moment (security should-fix b)

    func testReturnAndEnterAnswerNothingJustAfterTheQuestionTakesTheKeyboard() throws {
        let made = try make()
        let keys = try ask(made, read: false)
        XCTAssertFalse(keys.takesConfirm)
        keys.keyDown(with: key(36))
        keys.keyDown(with: key(76))
        XCTAssertNotNil(made.model.pendingProfileMove, "a Return on its way when the question came up is not its answer")
        XCTAssertFalse(made.movedToWork)
        XCTAssertTrue(keys.holdsKeyboard, "and the question keeps the keyboard")

        clock.now += DarniConfirmKeyView.confirmDelay - 0.01
        keys.keyDown(with: key(36))
        XCTAssertFalse(made.movedToWork, "still inside the wait")

        clock.now += 0.02
        XCTAssertTrue(keys.takesConfirm)
        keys.keyDown(with: key(36))
        XCTAssertTrue(made.movedToWork, "Return is the answer once the wait is over")
        XCTAssertEqual(DarniConfirmKeyView.confirmDelay, 0.3, accuracy: 0.001)
    }

    func testEscAndCommandPeriodCancelAtOnce() throws {
        var made = try make()
        var keys = try ask(made, read: false)
        keys.keyDown(with: key(53))
        XCTAssertNil(made.model.pendingProfileMove, "Esc does not wait")
        XCTAssertFalse(made.movedToWork)

        made = try make()
        keys = try ask(made, read: false)
        XCTAssertTrue(keys.performKeyEquivalent(with: key(47, .command, characters: ".")))
        XCTAssertNil(made.model.pendingProfileMove, "nor does ⌘.")
        XCTAssertFalse(made.movedToWork)
    }

    func testAClickOnTheActionAnswersAtOnce() throws {
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        let made = try make()
        let keys = try ask(made, read: false)
        let host = try XCTUnwrap(made.window.contentView)
        XCTAssertTrue(TestWait.until("Move is in the accessibility tree", timeout: 5) { self.button("Move", under: host) != nil })
        XCTAssertFalse(keys.takesConfirm, "Return would not answer yet")
        XCTAssertEqual(button("Move", under: host)?.accessibilityPerformPress?(), true)
        XCTAssertTrue(made.movedToWork, "the button does")
    }

    /// The question waited while another window or app was in front. When its window is
    /// the key one again it is read again before Return answers it.
    func testReturnWaitsAgainWhenTheQuestionsWindowBecomesKeyAgain() throws {
        let made = try make()
        let keys = try ask(made)
        XCTAssertTrue(keys.takesConfirm)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
        XCTAssertTrue(keys.takesConfirm, "another window becoming key is not this question's")

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: made.window)
        XCTAssertFalse(keys.takesConfirm, "its own window is in front again: the wait starts again")
        keys.keyDown(with: key(36))
        XCTAssertNotNil(made.model.pendingProfileMove)
        XCTAssertFalse(made.movedToWork)

        clock.now += DarniConfirmKeyView.confirmDelay + 0.01
        keys.keyDown(with: key(36))
        XCTAssertTrue(made.movedToWork)
    }

    // MARK: The window's commands are off under the question (security should-fix a)

    /// Every menu group that acts on the window that has the keyboard.
    private func windowCommands(_ model: BrowserViewModel) -> [(String, [[ShellMenuItem]])] {
        [
            ("Reopen Closed Tab", ShellMenus.reopenClosedTab(model)), ("Sidebar", ShellMenus.sidebar(model)),
            ("View Page Source", ShellMenus.viewSource(model)), ("Back, forward, reload", ShellMenus.navigation(model)),
            ("Reader", ShellMenus.reader(model)), ("Find", ShellMenus.find(model)), ("Peek at URL", ShellMenus.peek(model)),
            ("New Note, New Easel, ⌘O", ShellMenus.documents(model)), ("Zoom", ShellMenus.zoom(model)),
            ("Next and previous tab", ShellMenus.tabNavigation(model)), ("Split view", ShellMenus.split(model)),
            ("Print", ShellMenus.printing(model)), ("Capture", ShellMenus.capture(model)),
            ("Picture in Picture", ShellMenus.pictureInPicture(model)), ("Downloads tray", ShellMenus.downloads(model)),
            ("History and the other pages", ShellMenus.browserPages(model)), ("Developer", ShellMenus.developer(model)),
            ("Tab switcher", ShellMenus.tabSwitcher(model)), ("⌘1…9", ShellMenus.tabPositions(model)),
            ("Spaces", ShellMenus.spaces(model)), ("Copy URL", ShellMenus.copyLink(model)),
            ("Pin, folders, archive, boosts", ShellMenus.sidebarItems(model)), ("Library", ShellMenus.library(model)),
            // Found on under the card on screen, 2026-12-04 (r3); off by security's ruling.
            ("Close Window", ShellMenus.closeWindow(model) { [weak self] in self?.closedWindows += 1 }),
            ("Clear Browsing Data, About Chromium Engine", ShellMenus.enginePages(model)),
            ("Chrome Web Store", ShellMenus.chromeWebStore(model)), ("Air Traffic Control", ShellMenus.airTrafficControl(model)),
        ]
    }

    /// How often File › Close Window's own close ran (`windowCommands`).
    private var closedWindows = 0

    private func item(_ title: String, in groups: [[ShellMenuItem]]) throws -> ShellMenuItem {
        try XCTUnwrap(groups.flatMap { $0 }.first { $0.title == title }, title)
    }

    /// The titles of the items that can act now.
    private func enabled(_ commands: [(String, [[ShellMenuItem]])]) -> [String] {
        commands.flatMap { $0.1.flatMap { $0 } }.filter(\.isEnabledNow).map(\.title)
    }

    func testTheWindowsCommandsAreOffWhileTheQuestionIsUpAndBackWithTheAnswer() throws {
        let made = try make()
        let model = made.model
        let second = model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        model.store.selectTab(made.tab.id)
        // What a person would reach for: each can act before the question.
        let reached = ["Reopen Closed Tab", "Next Tab", "Previous Tab", "Tab Switcher (Forward)", "Tab 1", "Last Tab", "Next Space",
                       "Space 1", "New Space…", "Pin/Unpin Tab", "Archive Tab", "Duplicate Tab", "New Folder", "Clear Unpinned Tabs",
                       "Find…", "Back", "Reload Page", "Peek at URL…", "View Library", "Copy URL", "Zoom In", "Print…", "New Note",
                       "History", "Add Split View", "Capture", "Show Downloads", "Developer Tools", "View Page Source",
                       "Close Window", "Clear Browsing Data…", "About Chromium Engine", "Chrome Web Store", "Air Traffic Control…"]
        let before = Set(enabled(windowCommands(model)))
        XCTAssertTrue(before.isSuperset(of: reached), "off before any question: \(Set(reached).subtracting(before).sorted())")
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(model), "New Tab, Open Command Bar and Close Tab too")
        XCTAssertFalse(model.keyWindowHoldsQuestion)

        let keys = try ask(made)
        XCTAssertTrue(model.keyWindowHoldsQuestion)
        XCTAssertEqual(enabled(windowCommands(model)), [], "no command of the window can act under the question")
        XCTAssertFalse(ShellMenus.keyWindowTakesCommands(model), "⌘T, ⌘L and ⌘W are off with them")
        // The app's own stay.
        XCTAssertEqual(enabled([("Window", ShellMenus.taskManager(model) + ShellMenus.littleArcs(model)),
                                ("Import", ShellMenus.importing(model, chromiumImporter: true))]).count, 6)

        // An item's action asks too: whatever runs it changes nothing under the question.
        let selected = model.store.selectedTabID
        let space = model.store.activeSpaceID
        let rows = model.store.content(for: made.home)
        try item("Tab 2", in: ShellMenus.tabPositions(model)).action()
        try item("Next Tab", in: ShellMenus.tabNavigation(model)).action()
        try item("Tab Switcher (Forward)", in: ShellMenus.tabSwitcher(model)).action()
        try item("Archive Tab", in: ShellMenus.sidebarItems(model)).action()
        try item("Duplicate Tab", in: ShellMenus.sidebarItems(model)).action()
        try item("New Folder", in: ShellMenus.sidebarItems(model)).action()
        try item("Pin/Unpin Tab", in: ShellMenus.sidebarItems(model)).action()
        try item("Clear Unpinned Tabs", in: ShellMenus.sidebarItems(model)).action()
        try item("Next Space", in: ShellMenus.spaces(model)).action()
        try item("New Space…", in: ShellMenus.spaces(model)).action()
        try item("Peek at URL…", in: ShellMenus.peek(model)).action()
        try item("Find…", in: ShellMenus.find(model)).action()
        try item("View Library", in: ShellMenus.library(model)).action()
        // The window-level ones: the window stays, no tab opens in it, no other window opens over it.
        var airTrafficControl = 0
        model.presentAirTrafficControl = { airTrafficControl += 1 }
        let tabIDs = model.store.displayTabs().map(\.id)
        for (_, groups) in windowCommands(model).suffix(4) { groups.flatMap { $0 }.forEach { $0.action() } }
        XCTAssertEqual(closedWindows, 0, "⇧⌘W closed nothing")
        XCTAssertEqual(airTrafficControl, 0, "Air Traffic Control did not open")
        XCTAssertFalse(model.isAirTrafficControlPresented)
        XCTAssertEqual(model.store.displayTabs().map(\.id), tabIDs, "no tab for the Chrome Web Store or Clear Browsing Data")
        XCTAssertEqual(model.store.selectedTabID, selected, "the shown tab is the same")
        XCTAssertEqual(model.store.activeSpaceID, space, "and the space")
        XCTAssertEqual(model.store.content(for: made.home), rows, "and the rows: \(second.id) is where it was")
        XCTAssertNil(model.spaceCreation, "no space is being made")
        XCTAssertFalse(model.isCommandBarPresented, "no bar opened over the question")
        XCTAssertFalse(model.findBar.isPresented)
        XCTAssertNil(model.librarySection(in: model.store.keyWindowID))
        XCTAssertEqual(model.pendingProfileMove?.ids, [made.tab.id], "the question is what it was")
        XCTAssertTrue(keys.holdsKeyboard)

        // Another window has the keyboard: its commands are its own.
        let other = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in other.close() }
        model.keyWindowProvider = { other }
        XCTAssertFalse(model.keyWindowHoldsQuestion)
        XCTAssertTrue(Set(enabled(windowCommands(model))).isSuperset(of: reached), "another window is not under this question")
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(model))

        // Back in the question's window, the answer gives the commands back at once: not when the card has faded.
        model.keyWindowProvider = { [weak window = made.window] in window }
        XCTAssertFalse(ShellMenus.keyWindowTakesCommands(model))
        keys.keyDown(with: key(53))
        XCTAssertFalse(model.keyWindowHoldsQuestion)
        XCTAssertTrue(Set(enabled(windowCommands(model))).isSuperset(of: reached))
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(model))
        waitUntilGone(made)
        XCTAssertFalse(model.keyWindowHoldsQuestion, "and they stay on when the card has left")
        // With no question the window-level ones act (the two that open a page are not run: no page is loaded here).
        try item("Close Window", in: windowCommands(model).flatMap { $0.1 }).action()
        try item("Air Traffic Control…", in: ShellMenus.airTrafficControl(model)).action()
        XCTAssertEqual(closedWindows, 1)
        XCTAssertEqual(airTrafficControl, 1)
    }

    /// A question that goes without an answer here (given in another window, or its tabs
    /// were closed) gives the commands back when its card leaves.
    func testTheCommandsAreBackWhenTheQuestionGoesUnanswered() throws {
        let made = try make()
        _ = try ask(made)
        XCTAssertFalse(ShellMenus.keyWindowTakesCommands(made.model))
        made.model.pendingProfileMove = nil
        waitUntilGone(made)
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(made.model))
        XCTAssertFalse(DarniQuestions.shared.isUp(in: made.window))
    }

    /// A popover or a menu of the question's window has the keyboard: the commands are
    /// still that window's, and still off. A window with no question is never counted.
    func testAQuestionCountsForTheWindowsOfItsWindow() throws {
        let made = try make()
        let child = ConfirmTestChildWindow(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 100),
                                           styleMask: [.borderless], backing: .buffered, defer: true)
        child.isReleasedWhenClosed = false
        child.owner = made.window
        let stranger = ConfirmTestChildWindow(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 100),
                                              styleMask: [.borderless], backing: .buffered, defer: true)
        stranger.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in
            child.close()
            stranger.close()
        }
        XCTAssertFalse(DarniQuestions.shared.isUp(in: child))
        _ = try ask(made)
        XCTAssertTrue(DarniQuestions.shared.isUp(in: made.window))
        XCTAssertTrue(DarniQuestions.shared.isUp(in: child), "a window of the question's window")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: stranger), "a window of no other")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: nil), "no key window: nothing is under a question")
        made.model.keyWindowProvider = { child }
        XCTAssertFalse(ShellMenus.keyWindowTakesCommands(made.model))
    }

    /// The shell's own key handling ran before a view saw the key, and stood back for a
    /// sheet. Under the question it stands back too: ⌃Tab opens no switcher, and Esc is the
    /// question's Cancel, not the downloads tray's or the Library's.
    func testTheShellsKeyHandlingStandsBackUnderTheQuestion() throws {
        let made = try make()
        let model = made.model
        _ = model.store.addTab(kind: .today, title: "Milk", url: URL(string: "https://milk.test/")!)
        model.store.selectTab(made.tab.id)
        func event(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: made.window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
            XCTAssertTrue(event.window === made.window, "the key is pressed in the question's window")
            return event
        }
        // With no question the shell takes both.
        XCTAssertNil(model.shellMonitorEvent(try event(48, "\t", .control)), "⌃Tab is the tab switcher's")
        model.cancelTabSwitcher()
        model.downloads.isTrayPresented = true
        XCTAssertNil(model.shellMonitorEvent(try event(53, "\u{1b}")), "Esc closes the downloads tray")
        XCTAssertFalse(model.downloads.isTrayPresented)

        let keys = try ask(made)
        let selected = model.store.selectedTabID
        XCTAssertNotNil(model.shellMonitorEvent(try event(48, "\t", .control)), "⌃Tab is left to the question, which does nothing with it")
        XCTAssertNil(model.tabSwitcher, "no switcher opened")
        XCTAssertEqual(model.store.selectedTabID, selected)
        model.downloads.isTrayPresented = true
        model.openLibrary(.archive)
        let library = model.librarySection(in: model.store.keyWindowID)
        let escape = try event(53, "\u{1b}")
        XCTAssertTrue(model.shellMonitorEvent(escape) === escape, "Esc is handed on")
        XCTAssertTrue(model.downloads.isTrayPresented, "the tray did not take it")
        XCTAssertEqual(model.librarySection(in: model.store.keyWindowID), library, "nor the Library")
        keys.keyDown(with: escape)
        XCTAssertNil(model.pendingProfileMove, "it is the question's Cancel")
        XCTAssertFalse(made.movedToWork)

        // Answered: the next Esc is the shell's again.
        XCTAssertNil(model.shellMonitorEvent(try event(53, "\u{1b}")))
    }

    /// When the card has left, answered or not, the window is told (`gone`), with the
    /// keyboard already given back: a browser window then lets its shown page take a
    /// keyboard nobody has.
    func testTheWindowIsToldWhenTheCardHasLeftWithTheKeyboardGivenBack() throws {
        let made = try make()
        var responders: [NSResponder?] = []
        let probe = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        probe.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in probe.close() }
        let owner = ConfirmTestOwnerView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let host = NSHostingView(rootView: ConfirmGoneProbe(model: made.model) { [weak probe] in responders.append(probe?.firstResponder) })
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        probe.contentView?.addSubview(owner)
        probe.contentView?.addSubview(host)
        XCTAssertTrue(probe.makeFirstResponder(owner))

        made.model.store.selectTab(made.tab.id)
        made.model.requestProfileMove([made.tab.id], toSpace: made.workSpace)
        XCTAssertTrue(TestWait.until("the question is in the probe's window", timeout: 5) {
            self.find(DarniConfirmKeyView.self, in: probe.contentView)?.holdsKeyboard == true
        })
        XCTAssertTrue(responders.isEmpty, "nothing has left yet")
        // Unanswered: the tab it was about is closed.
        made.model.closeSelectedTab()
        XCTAssertTrue(TestWait.until("the window is told", timeout: 5) { !responders.isEmpty })
        XCTAssertEqual(responders.count, 1, "once")
        XCTAssertTrue(responders.first.flatMap { $0 } === owner, "and the keyboard was back by then")
        let code = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ReArc/Prompts/SessionCrossingPrompt.swift"), encoding: .utf8)
        XCTAssertEqual(code.components(separatedBy: "gone: { model.shownPageTakesKeyboardNobodyHas(in: window) }").count, 3,
                       "a browser window's two questions ask the shown page to take the keyboard")
    }

    /// Every shared menu group acts on the key window (off under a question) or on its
    /// browser window, unless it is one of the app's own (Settings' import, the Task
    /// Manager, the Little Darni windows) or is built from guarded groups. A group added
    /// later picks one of the two, or is named here, so a question's window never keeps a
    /// command by an oversight.
    func testEveryShellMenusGroupIsOffUnderAQuestionOrIsTheApps() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let code = try String(contentsOf: sources.appendingPathComponent("ShellMenus.swift"), encoding: .utf8)
        let apps: Set = ["finishSetup", "importing", "littleArcs", "taskManager", "viewPageAndSplit"]
        var groups: [String] = []
        for chunk in code.components(separatedBy: "\n    static func ").dropFirst() {
            let signature = chunk.prefix { $0 != "{" }
            guard signature.contains("-> [[ShellMenuItem]]") || signature.contains("-> [ShellMenuItem]") else { continue }
            let name = String(chunk.prefix { $0 != "(" })
            groups.append(name)
            let body = chunk.components(separatedBy: "\n    }\n").first ?? ""
            let guarded = body.contains(".inKeyWindow(model)") || body.contains(".inBrowserWindowOnly(model)")
            XCTAssertTrue(guarded || apps.contains(name), "ShellMenus.\(name) is neither inKeyWindow nor inBrowserWindowOnly, nor one of the app's own")
        }
        XCTAssertGreaterThan(groups.count, 20, "the groups were not found: \(groups)")
        XCTAssertTrue(apps.isSubset(of: Set(groups)), "an app group listed here is gone: \(apps.subtracting(groups))")
    }

    /// New Tab, Open Command Bar and Close Tab are built by each menu bar for itself (the
    /// engine's `NSMenu`, the WebKit path's `Commands`): each asks the same rule.
    func testEachMenuBarsOwnTabCommandsAskTheSameRule() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let engine = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumHost.swift"), encoding: .utf8)
        XCTAssertTrue(engine.contains("let inKeyWindow = { ShellMenus.keyWindowTakesCommands(model) }"))
        for built in [#"target.item("New Tab", "t", isEnabled: inKeyWindow)"#, #"target.item("Open Command Bar", "l", isEnabled: inKeyWindow)"#,
                      #"target.item("Close Tab", "w", isEnabled: inKeyWindow)"#] {
            XCTAssertTrue(engine.contains(built), built)
        }
        XCTAssertTrue(engine.contains("guard enabled[sender.tag]?() ?? true else { return }"), "an item that is off runs nothing")
        let webKit = try String(contentsOf: sources.appendingPathComponent("ReArcApp.swift"), encoding: .utf8)
        XCTAssertEqual(webKit.components(separatedBy: ".disabled(!ShellMenus.keyWindowTakesCommands(model))").count, 4,
                       "New Tab, Open Command Bar and Close Tab")
    }

    /// The four the on-screen run of 2026-12-04 (r3) found on under the card are shared
    /// groups now, so the rule above holds them: neither menu bar builds one of them itself.
    func testTheWindowLevelCommandsAreBuiltFromTheSharedGroups() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let engine = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumHost.swift"), encoding: .utf8)
        for built in ["target.add(ShellMenus.closeWindow(model) {", "target.add(ShellMenus.enginePages(model), to: app)",
                      "target.add(ShellMenus.chromeWebStore(model), to: view)", "target.add(ShellMenus.airTrafficControl(model), to: app)"] {
            XCTAssertTrue(engine.contains(built), built)
        }
        let webKit = try String(contentsOf: sources.appendingPathComponent("ReArcApp.swift"), encoding: .utf8)
        XCTAssertTrue(webKit.contains("ShellMenuButtons(groups: ShellMenus.airTrafficControl(model)"))
        for title in ["Close Window", "Clear Browsing Data…", "About Chromium Engine", "Chrome Web Store", "Air Traffic Control…"] {
            XCTAssertFalse(engine.contains("target.item(\"\(title)\""), "the engine's menu bar builds \(title) itself")
            XCTAssertFalse(webKit.contains("Button(\"\(title)\")"), "the WebKit menu bar builds \(title) itself")
        }
    }

    /// The engine's menu bar builds some items itself. Each is the key window's and asks
    /// the question rule, or is named here as the app's own or the system's. An item added
    /// later is one or the other, so none stays on under a question by an oversight.
    func testEveryItemTheEngineMenuBarBuildsItselfAsksTheRuleOrIsNamed() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let engine = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumHost.swift"), encoding: .utf8)
        let menu = try XCTUnwrap(engine.components(separatedBy: "private func makeMainMenu(model: BrowserViewModel) -> NSMenu {").dropFirst().first?
            .components(separatedBy: "\nfinal class ChromiumMenuTarget").first, "the menu bar's builder was not found")
        func titles(after call: String) -> [(title: String, rest: Substring)] {
            menu.components(separatedBy: call).dropFirst().map { chunk in
                (String(chunk.prefix { $0 != "\"" }), chunk.drop { $0 != "\"" }.prefix { $0 != "\n" })
            }
        }
        // The app's own: its windows, its settings, Quit.
        let apps: Set = ["About Darni", "Settings…", "Set Darni as Default Browser…", "Quit Darni", "New Window", "New Blank Window",
                         "New Little Darni Window", "New Private Window", "Watch the Sunrise Again"]
        var own: [String] = []
        for (title, rest) in titles(after: "target.item(\"") {
            own.append(title)
            XCTAssertTrue(rest.contains("isEnabled: inKeyWindow") || apps.contains(title),
                          "\(title) neither asks ShellMenus.keyWindowTakesCommands nor is one of the app's own")
        }
        XCTAssertEqual(Set(own), apps.union(["New Tab", "Open Command Bar", "Close Tab"]), "the items found")
        // The system's: they go to whoever has the keyboard, which under a question is its
        // card. Enter Full Screen changes the window's frame and nothing the question is about.
        let systems: Set = ["Hide Darni", "Hide Others", "Show All", "Undo", "Redo", "Cut", "Copy", "Paste", "Paste and Match Style",
                            "Select All", "Show Spelling and Grammar", "Check Document Now", "Enter Full Screen", "Minimize", "Zoom",
                            "Bring All to Front"]
        XCTAssertEqual(Set(titles(after: "addItem(withTitle: \"").map(\.title)), systems, "an item wired to the system is new, or gone")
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
        for path in ["Prompts/SessionCrossingPrompt.swift", "Prompts/DarniConfirm.swift", "Prompts/TabGroupDeletionPrompt.swift"] {
            let code = try text(path).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined(separator: "\n")
            for stock in [".alert(", "NSAlert", ".confirmationDialog(", ".sheet("] {
                XCTAssertFalse(code.contains(stock), "\(path) uses \(stock)")
            }
        }
        // A browser window asks through one modifier, which holds its session questions and "Delete tab group?".
        XCTAssertTrue(try text("BrowserView.swift").contains(".modifier(BrowserWindowQuestions(model: model, window: windowID, isOwner: isKeyWindowSheetOwner))"))
        let questions = try text("Prompts/TabGroupDeletionPrompt.swift")
        XCTAssertTrue(questions.contains(".modifier(BrowserSessionCrossingPrompts(model: model, window: window, isOwner: isOwner))"))
        XCTAssertTrue(questions.contains(".modifier(TabGroupDeletionPrompt(model: model, window: window, isOwner: isOwner))"))
        // "Delete tab group?" has no alert left to run.
        XCTAssertFalse(try text("BrowserViewModel+TabGroups.swift").contains("NSAlert"))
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
