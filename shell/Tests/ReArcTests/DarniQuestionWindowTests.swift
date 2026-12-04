import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// What a window holds under the question: its page, as far as the keyboard goes. It
/// counts each time it is given the keyboard and keeps every key it is handed.
private final class QuestionWindowPageView: NSView {
    var keys: [UInt16] = []
    var tookKeyboard = 0
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        tookKeyboard += 1
        return true
    }
    override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
}

private final class QuestionWindowTestClock {
    var now: TimeInterval = 1000
}

/// A browser window as far as a question goes, wired to the model the way `BrowserView`
/// wires it: the two questions over it, shown by the key window, and the window's own
/// reports of becoming key and of closing.
private struct QuestionWindowContent: View {
    let model: BrowserViewModel
    let id: SidebarWindowID

    var body: some View {
        Color.clear
            .modifier(BrowserSessionCrossingPrompts(model: model, window: id,
                                                    isOwner: model.store.keyWindowID == nil || model.store.keyWindowID == id))
            .background(
                WindowKeyObserver(
                    onBecameKey: { model.windowBecameKey(id) },
                    onClose: { model.forgetBrowserWindow(id) },
                    onWindow: { model.noteBrowserWindow($0, id: id) }
                )
                .frame(width: 0, height: 0)
            )
    }
}

/// Security's ruling of 2026-12-04 on the third on-screen run (r3) of the Darni question:
///
/// - A question belongs to the window that asked it. It is withdrawn, as Cancel, when that
///   window closes, and is never shown in another window afterwards. While the window that
///   asked is open it still follows the key window, and can be answered there.
/// - The question has the keyboard in the same call that asks it, and in the same call
///   that makes its window the key one again. No key reaches the page under it in
///   between: not the repeats of a Return held on the menu row that asked.
///
/// The windows are off every screen and never ordered in. A window "becomes key" by
/// AppKit's own notification, posted here, and closes by `close()`.
@MainActor
final class DarniQuestionWindowTests: XCTestCase {
    private let clock = QuestionWindowTestClock()

    @MainActor
    private struct Shop {
        let model: BrowserViewModel
        let tab: Tab
        let home: Space.ID
        let workSpace: Space.ID

        var moved: Bool { model.store.spaceContaining(tabID: tab.id) == workSpace }
        func ask() { model.requestProfileMove([tab.id], toSpace: workSpace) }
    }

    @MainActor
    private struct Win {
        let window: NSWindow
        let id: SidebarWindowID
        let page: QuestionWindowPageView

        /// Whoever has the keyboard in the window, if it is a question's key view.
        var question: DarniConfirmKeyView? { window.firstResponder as? DarniConfirmKeyView }
        var pageHasKeyboard: Bool { window.firstResponder === page }
    }

    /// One model, two profiles, one tab at home. No window yet.
    private func makeShop() -> Shop {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-question-window-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let home = store.activeSpaceID
        let tab = store.addTab(kind: .today, title: "Tea", url: URL(string: "https://tea.test/")!)
        let work = store.addProfile(name: "Work")
        let realClock = DarniConfirmKeyView.clock
        DarniConfirmKeyView.clock = { [clock] in clock.now }
        addTeardownBlock { @MainActor in DarniConfirmKeyView.clock = realClock }
        KeyRepeatGate.shared.reset()
        return Shop(model: model, tab: tab, home: home, workSpace: store.spaces(in: work.id)[0].id)
    }

    /// A new browser window of the shop's model, with its page holding the keyboard.
    private func open(_ shop: Shop, closable: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> Win {
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                     styleMask: closable ? [.titled, .closable] : [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let id = SidebarWindowID()
        let page = QuestionWindowPageView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        // `BrowserView` registers its window when it appears.
        shop.model.store.registerWindow(id)
        let host = NSHostingView(rootView: QuestionWindowContent(model: shop.model, id: id))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView?.addSubview(page)
        window.contentView?.addSubview(host)
        addTeardownBlock { @MainActor in window.close() }
        XCTAssertTrue(TestWait.until("the window is on the model's record", timeout: 5) {
            shop.model.sidebarWindowID(of: window) == id
        })
        // A card the new window drew by mistake would have taken the keyboard by now.
        TestWait.forMainQueue(turns: 3)
        XCTAssertNil(all(DarniConfirmKeyView.self, in: window.contentView).first, "a new window draws no question it was not asked", file: file, line: line)
        XCTAssertTrue(window.makeFirstResponder(page), "the page has the keyboard before any question", file: file, line: line)
        page.tookKeyboard = 0
        return Win(window: window, id: id, page: page)
    }

    /// AppKit's report that `win` is the key window now. The model hears it in this call.
    private func becomeKey(_ win: Win, _ shop: Shop, file: StaticString = #filePath, line: UInt = #line) {
        shop.model.keyWindowProvider = { [weak window = win.window] in window }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: win.window)
        XCTAssertEqual(shop.model.store.keyWindowID, win.id, "the model heard the window become key, in the same call", file: file, line: line)
    }

    private func all<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The card's own key view in a window; a hold is not a card.
    private func card(in win: Win) -> DarniConfirmKeyView? {
        all(DarniConfirmKeyView.self, in: win.window.contentView).first { !$0.isHold }
    }

    private func holds(in win: Win) -> [DarniConfirmKeyView] {
        all(DarniConfirmKeyView.self, in: win.window.contentView).filter(\.isHold)
    }

    /// The card is drawn in `win` and has the keyboard; `read` moves the clock past Return's wait.
    @discardableResult
    private func waitForCard(in win: Win, read: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> DarniConfirmKeyView {
        XCTAssertTrue(TestWait.until("the card has the keyboard in the window", timeout: 5, file: file, line: line) {
            self.card(in: win)?.holdsKeyboard == true
        }, file: file, line: line)
        if read { clock.now += 1 }
        return try XCTUnwrap(card(in: win), file: file, line: line)
    }

    private func waitForNoCard(in win: Win, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TestWait.until("the card left the window", timeout: 5, file: file, line: line) { self.card(in: win) == nil },
                      file: file, line: line)
    }

    /// Long enough for a card that was coming to have come.
    private func settle() {
        TestWait.forMainQueue(turns: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    private func key(_ keyCode: UInt16, repeated: Bool = false, characters: String = "", in window: NSWindow? = nil,
                     at timestamp: TimeInterval = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: window?.windowNumber ?? 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: keyCode)!
    }

    private func assertNothingIsAsked(in win: Win, _ shop: Shop, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(shop.model.pendingProfileMove, "no question waits", file: file, line: line)
        XCTAssertNil(shop.model.askedProfileMove, file: file, line: line)
        XCTAssertNil(card(in: win), "no card in the window", file: file, line: line)
        XCTAssertTrue(holds(in: win).isEmpty, "and nothing held for one", file: file, line: line)
        XCTAssertFalse(DarniQuestions.shared.isUp(in: win.window), "the window's commands are its own", file: file, line: line)
        XCTAssertTrue(win.pageHasKeyboard, "its page has the keyboard", file: file, line: line)
    }

    // MARK: A question goes with the window that asked it (r3, finding 2)

    /// On screen: ⇧⌘W under the card closed window A, and the question showed in window B.
    func testWithTwoWindowsTheQuestionGoesWhenItsWindowClosesAndNeverShowsInTheOther() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)

        a.window.close()
        XCTAssertNil(shop.model.pendingProfileMove, "withdrawn with the window that asked it")
        XCTAssertNil(shop.model.askedProfileMove)
        XCTAssertNil(shop.model.profileMoveWindow)

        becomeKey(b, shop)
        settle()
        assertNothingIsAsked(in: b, shop)
        XCTAssertEqual(b.page.tookKeyboard, 0, "nothing took the other window's keyboard, even for a moment")
        // Withdrawn is Cancel: no late answer moves the tab.
        shop.model.confirmProfileMove()
        XCTAssertFalse(shop.moved)
        XCTAssertEqual(shop.model.store.spaceContaining(tabID: shop.tab.id), shop.home)
    }

    /// On screen: with one window, the question waited and showed on the next new window.
    func testWithOneWindowTheQuestionGoesWhenItClosesAndANewWindowShowsNone() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)

        a.window.close()
        XCTAssertNil(shop.model.pendingProfileMove, "withdrawn with its window")
        XCTAssertNil(shop.model.store.keyWindowID, "no browser window is left")

        let new = open(shop)
        becomeKey(new, shop)
        settle()
        assertNothingIsAsked(in: new, shop)
        XCTAssertEqual(new.page.tookKeyboard, 0)
        shop.model.confirmProfileMove()
        XCTAssertFalse(shop.moved)
    }

    /// The red button, as AppKit runs it: the same end as any other close.
    func testTheCloseButtonWithdrawsTheQuestionToo() throws {
        let shop = makeShop()
        let a = open(shop, closable: true), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)
        a.window.performClose(nil)
        XCTAssertTrue(TestWait.until("the window closed", timeout: 5) { shop.model.sidebarWindowID(of: a.window) == nil })
        XCTAssertNil(shop.model.pendingProfileMove)
        becomeKey(b, shop)
        settle()
        assertNothingIsAsked(in: b, shop)
    }

    /// A space's Change Profile is the window's other question: the same rule.
    func testASpacesChangeOfProfileGoesWithItsWindowToo() throws {
        let shop = makeShop()
        let work = try XCTUnwrap(shop.model.store.space(withID: shop.workSpace)?.profileID)
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.model.pendingSpaceProfileChange = SpaceProfileChange(spaceID: shop.home, profileID: work)
        XCTAssertEqual(shop.model.spaceProfileChangeWindow, a.id, "it is the window's that asked")
        try waitForCard(in: a)

        a.window.close()
        XCTAssertNil(shop.model.pendingSpaceProfileChange, "withdrawn with its window")
        XCTAssertNil(shop.model.spaceProfileChangeWindow)
        becomeKey(b, shop)
        settle()
        XCTAssertNil(card(in: b))
        XCTAssertTrue(b.pageHasKeyboard)
        shop.model.confirmSpaceProfileChange()
        XCTAssertNotEqual(shop.model.store.space(withID: shop.home)?.profileID, work, "and no late answer moves the space")

        // Alone: a new window shows none.
        shop.model.pendingSpaceProfileChange = SpaceProfileChange(spaceID: shop.home, profileID: work)
        XCTAssertEqual(shop.model.spaceProfileChangeWindow, b.id)
        b.window.close()
        XCTAssertNil(shop.model.pendingSpaceProfileChange)
        let new = open(shop)
        becomeKey(new, shop)
        settle()
        XCTAssertNil(card(in: new))
    }

    /// Accepted by security, and unchanged: while the window that asked is open, the
    /// question follows the key window and can be answered there.
    func testWhileItsWindowIsOpenTheQuestionFollowsTheKeyWindowAndIsAnsweredThere() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)

        becomeKey(b, shop)
        XCTAssertEqual(shop.model.pendingProfileMove?.ids, [shop.tab.id], "the question still waits")
        XCTAssertEqual(shop.model.profileMoveWindow, a.id, "and is still the window's that asked it")
        let inB = try waitForCard(in: b)
        waitForNoCard(in: a)
        inB.keyDown(with: key(36))
        XCTAssertTrue(shop.moved, "Return in the other window moved the tab that was named")
        XCTAssertNil(shop.model.pendingProfileMove)
        XCTAssertNil(shop.model.profileMoveWindow)
    }

    /// The window that asked closes while the card is in another window: withdrawn there.
    func testTheQuestionGoesFromAnotherWindowWhenTheWindowThatAskedItCloses() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)
        becomeKey(b, shop)
        try waitForCard(in: b)

        a.window.close()
        XCTAssertNil(shop.model.pendingProfileMove, "the window that asked has closed")
        waitForNoCard(in: b)
        XCTAssertTrue(TestWait.until("the other window's page has the keyboard again", timeout: 5) { b.pageHasKeyboard })
        XCTAssertFalse(DarniQuestions.shared.isUp(in: b.window))
        XCTAssertFalse(shop.moved)
    }

    /// The window that shows the card closes, and the window that asked is still open: the
    /// question does not go back to it. A closed window's card is not shown anywhere again.
    func testTheQuestionGoesWhenTheWindowThatShowsItsCardCloses() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)
        becomeKey(b, shop)
        try waitForCard(in: b)
        waitForNoCard(in: a)
        let before = a.page.tookKeyboard

        b.window.close()
        XCTAssertNil(shop.model.pendingProfileMove, "withdrawn with the window its card was in")
        becomeKey(a, shop)
        settle()
        assertNothingIsAsked(in: a, shop)
        XCTAssertEqual(a.page.tookKeyboard, before, "and nothing took the keyboard from the first window's page")
        XCTAssertFalse(shop.moved)
    }

    /// A window that neither asked nor shows the card closes: the question is not its.
    func testAnotherWindowClosingLeavesTheQuestion() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        let keys = try waitForCard(in: a)
        b.window.close()
        XCTAssertEqual(shop.model.pendingProfileMove?.ids, [shop.tab.id], "still asked")
        XCTAssertTrue(keys.holdsKeyboard)
        keys.keyDown(with: key(36))
        XCTAssertTrue(shop.moved)
    }

    /// A question asked again belongs to the window that asked it this time.
    func testAQuestionAskedAgainIsTheWindowsThatAskedItLast() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop), c = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a).keyDown(with: key(53))
        XCTAssertNil(shop.model.profileMoveWindow, "answered: no window's")

        becomeKey(b, shop)
        shop.ask()
        XCTAssertEqual(shop.model.profileMoveWindow, b.id)
        try waitForCard(in: b)
        a.window.close()
        XCTAssertNotNil(shop.model.pendingProfileMove, "the window that asked before is not this question's")
        c.window.close()
        XCTAssertNotNil(shop.model.pendingProfileMove)
        b.window.close()
        XCTAssertNil(shop.model.pendingProfileMove)
    }

    /// Asked with no browser window on record as the key one: the question is no window's.
    /// The first window that becomes key has it from then; a window that opens later never gets it.
    func testAQuestionOfNoWindowIsNotShownInAWindowThatOpensLater() throws {
        var shop = makeShop()
        shop.ask()
        XCTAssertNotNil(shop.model.pendingProfileMove, "asked, with no window at all")
        XCTAssertNil(shop.model.profileMoveWindow)
        XCTAssertFalse(shop.model.showsQuestion(askedIn: nil, in: SidebarWindowID()), "a window not on record draws no question of no window")
        XCTAssertTrue(shop.model.showsQuestion(askedIn: SidebarWindowID(), in: SidebarWindowID()), "a window's question follows the key window")
        let late = open(shop)
        XCTAssertNil(shop.model.pendingProfileMove, "a window that opens later is not asked it")
        becomeKey(late, shop)
        settle()
        assertNothingIsAsked(in: late, shop)

        // A window is open, and none is on record as the key one (the key one has closed).
        shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        a.window.close()
        XCTAssertNil(shop.model.store.keyWindowID)
        shop.ask()
        XCTAssertNil(shop.model.profileMoveWindow)
        becomeKey(b, shop)
        XCTAssertEqual(shop.model.profileMoveWindow, b.id, "the first window that becomes key with it has it")
        try waitForCard(in: b)
        let c = open(shop)
        XCTAssertNotNil(shop.model.pendingProfileMove, "it has a window now: a new window withdraws nothing")
        _ = c
        b.window.close()
        XCTAssertNil(shop.model.pendingProfileMove, "and it goes with that window")
    }

    func testTheWindowTellsTheModelByTheSameWiringAsABrowserWindow() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let view = try String(contentsOf: sources.appendingPathComponent("BrowserView.swift"), encoding: .utf8)
        for wired in ["onBecameKey: { model.windowBecameKey(windowID) },", "onClose: { model.forgetBrowserWindow(windowID) },",
                      "onWindow: { model.noteBrowserWindow($0, id: windowID) }"] {
            XCTAssertTrue(view.contains(wired), wired)
        }
        let windows = try String(contentsOf: sources.appendingPathComponent("BrowserViewModel+Windows.swift"), encoding: .utf8)
        let withdraw = try XCTUnwrap(windows.range(of: "withdrawQuestions(closing: window)"))
        let forget = try XCTUnwrap(windows.range(of: "store.unregisterWindow(window)"))
        XCTAssertTrue(withdraw.lowerBound < forget.lowerBound, "asked of the store before it forgets which window is the key one")
    }

    // MARK: The keyboard is the question's from the call that asks it (r3, finding 7; security's item 5)

    /// On screen: three repeats of the Return that chose Move to Profile reached the page
    /// before the card took the keyboard. A form under the card could be submitted by them.
    func testTheWindowIsHeldInTheCallThatAsksAndNoKeyReachesThePageBeforeTheCardHasTheKeyboard() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(shop.model))

        shop.ask()
        // No turn of the run loop since the question was asked: its card is not drawn.
        XCTAssertNil(card(in: a), "the card is not there yet")
        let hold = try XCTUnwrap(a.question, "a question's key view has the keyboard already")
        XCTAssertTrue(hold.isHold)
        XCTAssertFalse(a.window.makeFirstResponder(a.page), "the page is refused the keyboard")
        XCTAssertFalse(a.window.makeFirstResponder(nil))
        XCTAssertTrue(DarniQuestions.shared.isUp(in: a.window))
        XCTAssertFalse(ShellMenus.keyWindowTakesCommands(shop.model), "and the window's commands are off already")

        // The held Return's repeats, then keys pressed anew: each goes to whoever has the keyboard.
        let pressed = [key(36, repeated: true, in: a.window), key(36, repeated: true, in: a.window), key(36, repeated: true, in: a.window),
                       key(76, repeated: true, in: a.window), key(36, in: a.window), key(0, characters: "x", in: a.window), key(53, in: a.window)]
        for event in pressed {
            // The shell's own key handling hands it on, as under the card, or drops a repeat of a press it never saw.
            guard let passed = shop.model.shellMonitorEvent(event) else { continue }
            XCTAssertTrue(passed === event)
            a.window.firstResponder?.keyDown(with: passed)
        }
        XCTAssertTrue(a.page.keys.isEmpty, "no key reached the page")
        XCTAssertEqual(a.page.tookKeyboard, 0)
        XCTAssertEqual(shop.model.pendingProfileMove?.ids, [shop.tab.id], "and none answered the question: it has not been seen")
        XCTAssertFalse(shop.moved)

        // The card takes over from the hold.
        let keys = try waitForCard(in: a, read: false)
        XCTAssertTrue(holds(in: a).isEmpty, "the hold has gone")
        XCTAssertNil(DarniQuestions.shared.hold(in: a.window))
        XCTAssertEqual(a.page.tookKeyboard, 0, "the page never had the keyboard in between")
        XCTAssertFalse(keys.takesConfirm, "Return waits from when the card took the keyboard")
        keys.keyDown(with: key(36))
        XCTAssertFalse(shop.moved)
        clock.now += 1
        keys.keyDown(with: key(53))
        XCTAssertNil(shop.model.pendingProfileMove)
        XCTAssertTrue(a.pageHasKeyboard, "answered: whoever had the keyboard before the hold has it again")
        XCTAssertEqual(a.page.tookKeyboard, 1)
    }

    /// Answered or withdrawn before its card was drawn: the window is let go at once.
    func testAHeldWindowIsLetGoWhenTheQuestionGoesBeforeItsCardComes() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        shop.ask()
        XCTAssertTrue(a.question?.isHold == true)
        shop.model.pendingProfileMove = nil
        XCTAssertTrue(a.pageHasKeyboard, "the page has the keyboard back in the same call")
        XCTAssertTrue(holds(in: a).isEmpty)
        XCTAssertFalse(DarniQuestions.shared.isUp(in: a.window))
        XCTAssertTrue(ShellMenus.keyWindowTakesCommands(shop.model))
        settle()
        assertNothingIsAsked(in: a, shop)
    }

    /// A card that never comes does not keep the window: the hold ends by itself.
    func testAHoldEndsByItselfWhenNoCardComes() throws {
        let shop = makeShop()
        let a = open(shop)
        let lifetime = DarniQuestions.holdLifetime
        DarniQuestions.holdLifetime = 0.05
        addTeardownBlock { @MainActor in DarniQuestions.holdLifetime = lifetime }
        DarniQuestions.shared.expect(in: a.window) { true }
        XCTAssertTrue(a.question?.isHold == true, "held")
        XCTAssertTrue(DarniQuestions.shared.isUp(in: a.window))
        XCTAssertTrue(TestWait.until("the hold ended", timeout: 5) { a.pageHasKeyboard })
        XCTAssertTrue(holds(in: a).isEmpty)
        XCTAssertFalse(DarniQuestions.shared.isUp(in: a.window))
        XCTAssertTrue(a.window.makeFirstResponder(nil), "and the keyboard is free again")
    }

    /// Asked for again while the card is up: the card has the keyboard and no hold is added.
    func testNoHoldIsAddedWhereTheCardAlreadyIs() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        shop.ask()
        let keys = try waitForCard(in: a)
        shop.model.expectBrowserQuestion()
        becomeKey(a, shop)
        XCTAssertTrue(holds(in: a).isEmpty)
        XCTAssertTrue(keys.holdsKeyboard)
    }

    // MARK: The keyboard is the question's in the call that makes its window key again (r3, finding 3)

    /// On screen: each time the question's window became the key one again, the page under
    /// the card had the keyboard for 36 to 54 ms before the card took it back.
    func testWhenTheQuestionsWindowBecomesKeyAgainNoPageHasTheKeyboardBeforeTheCard() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        try waitForCard(in: a)

        // The other window comes forward: the question shows there, held from the same call.
        becomeKey(b, shop)
        XCTAssertTrue(b.question?.isHold == true, "the other window is held before its card is drawn")
        try waitForCard(in: b)
        waitForNoCard(in: a)
        XCTAssertTrue(a.pageHasKeyboard, "the first window's page has its keyboard back while it waits behind")
        XCTAssertEqual(b.page.tookKeyboard, 0)
        let before = a.page.tookKeyboard

        // The first window is the key one again. Nothing has run since AppKit said so.
        becomeKey(a, shop)
        let held = try XCTUnwrap(a.question, "a question's key view has the keyboard in the call that made the window key")
        XCTAssertNil(card(in: a), "its card is not back yet")
        XCTAssertTrue(held.isHold)
        XCTAssertFalse(a.window.makeFirstResponder(a.page), "the page is refused the keyboard")
        for event in [key(0, characters: "x", in: a.window), key(36, in: a.window), key(36, repeated: true, in: a.window)] {
            XCTAssertTrue(shop.model.shellMonitorEvent(event) === event, "a press and its own repeat are handed on")
            a.window.firstResponder?.keyDown(with: event)
        }
        XCTAssertTrue(a.page.keys.isEmpty, "a key pressed as the window came forward reached no page")
        XCTAssertFalse(shop.moved, "and answered nothing")

        // Until the card has the keyboard the page never does.
        var pageHadKeyboard = false
        XCTAssertTrue(TestWait.until("the card is back in the first window with the keyboard", timeout: 5) {
            if a.pageHasKeyboard { pageHadKeyboard = true }
            return self.card(in: a)?.holdsKeyboard == true
        })
        XCTAssertFalse(pageHadKeyboard)
        XCTAssertEqual(a.page.tookKeyboard, before, "the page was not given the keyboard between the window becoming key and the card")
        XCTAssertTrue(holds(in: a).isEmpty)
        let keys = try XCTUnwrap(card(in: a))
        XCTAssertFalse(keys.takesConfirm, "the question is read again before Return answers it")

        // The other window is let go: its page has its keyboard back.
        waitForNoCard(in: b)
        XCTAssertTrue(TestWait.until("the other window's page has the keyboard", timeout: 5) { b.pageHasKeyboard })
        XCTAssertTrue(holds(in: b).isEmpty)

        clock.now += 1
        keys.keyDown(with: key(53))
        XCTAssertNil(shop.model.pendingProfileMove)
        XCTAssertTrue(a.pageHasKeyboard, "answered: the page under the card has the keyboard again")
        XCTAssertFalse(shop.moved)
    }

    /// Back and forth faster than a card is drawn: the window left behind is let go in the
    /// same call, and the window in front is the question's all along.
    func testAWindowHeldForACardIsLetGoWhenAnotherWindowIsTheKeyOneFirst() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        shop.ask()
        let keys = try waitForCard(in: a)
        let before = a.page.tookKeyboard

        becomeKey(b, shop)
        XCTAssertTrue(b.question?.isHold == true)
        becomeKey(a, shop)
        XCTAssertTrue(b.pageHasKeyboard, "the other window is let go in the same call")
        XCTAssertTrue(holds(in: b).isEmpty)
        XCTAssertFalse(DarniQuestions.shared.isUp(in: b.window))
        XCTAssertTrue(a.question != nil, "the first window is the question's")
        XCTAssertTrue(keys.holdsKeyboard || holds(in: a).count == 1)

        // Whatever SwiftUI did with the card in between, the page never had the keyboard.
        var pageHadKeyboard = false
        let until = Date().addingTimeInterval(0.6)
        XCTAssertTrue(TestWait.until("the cards have settled", timeout: 5) {
            if a.pageHasKeyboard { pageHadKeyboard = true }
            return Date() > until
        })
        XCTAssertFalse(pageHadKeyboard)
        XCTAssertEqual(a.page.tookKeyboard, before)
        XCTAssertEqual(card(in: a)?.holdsKeyboard, true, "the card has the keyboard in the first window")
        XCTAssertTrue(holds(in: a).isEmpty)
        XCTAssertNil(card(in: b))
        XCTAssertNotNil(shop.model.pendingProfileMove)
    }

    /// A card that is in its window and has not taken the keyboard yet takes it in the
    /// call that says the window is key (security's item 3), and Return waits from then.
    func testACardInItsWindowTakesTheKeyboardInTheCallThatMakesTheWindowKey() throws {
        let shop = makeShop()
        let a = open(shop)
        let keys = DarniConfirmKeyView(frame: .zero)
        a.window.contentView?.addSubview(keys)
        addTeardownBlock { @MainActor in
            keys.answered()
            keys.removeFromSuperview()
        }
        XCTAssertTrue(a.pageHasKeyboard, "it takes the keyboard a turn after it is in the window: not yet")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: a.window)
        XCTAssertTrue(keys.holdsKeyboard, "the window is key: the question has the keyboard in that call")
        XCTAssertFalse(keys.takesConfirm)
        clock.now += DarniConfirmKeyView.confirmDelay + 0.01
        XCTAssertTrue(keys.takesConfirm)
        keys.answered()
        XCTAssertTrue(a.pageHasKeyboard)
    }

    /// A question that leaves a window where another is still asked hands that one the
    /// keyboard: the page under them does not have it for a moment in between.
    func testAQuestionThatLeavesHandsTheKeyboardToAnotherAskedInTheSameWindow() throws {
        let shop = makeShop()
        let a = open(shop)
        let first = DarniConfirmKeyView(frame: .zero), second = DarniConfirmKeyView(frame: .zero)
        a.window.contentView?.addSubview(first)
        first.takeKeyboard()
        a.window.contentView?.addSubview(second)
        second.takeKeyboard()
        addTeardownBlock { @MainActor in
            for view in [first, second] {
                view.answered()
                view.removeFromSuperview()
            }
        }
        XCTAssertTrue(first.holdsKeyboard, "the first keeps it while it is asked")
        XCTAssertFalse(second.holdsKeyboard)

        first.answered()
        XCTAssertTrue(second.holdsKeyboard, "the second has it in the same call")
        XCTAssertEqual(a.page.tookKeyboard, 0, "the page did not have it in between")
        XCTAssertTrue(DarniQuestions.shared.isUp(in: a.window))
        second.answered()
        XCTAssertTrue(a.pageHasKeyboard, "and the last one gives it back to whoever had it before the first")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: a.window))
    }

    // MARK: A key held to choose the menu row that asks (r4, check 4; security's condition b)

    /// What the app does with one key event, as AppKit sends it to a window: the shell's
    /// monitor first, then whoever has the keyboard. False: the monitor kept it.
    @discardableResult
    private func send(_ event: NSEvent, to win: Win, _ shop: Shop) -> Bool {
        guard let passed = shop.model.shellMonitorEvent(event) else { return false }
        win.window.firstResponder?.keyDown(with: passed)
        return true
    }

    /// Return held: one press, then repeats 30 ms apart from 30 ms on, as in r4's fastest hold.
    private func heldReturn(in window: NSWindow, from start: TimeInterval, count: Int) -> [NSEvent] {
        (1 ... count).map { key(36, repeated: true, characters: "\r", in: window, at: start + 0.03 * Double($0)) }
    }

    /// On screen (r4): Return held on Move to Profile › Beta › Beta One, a stock context
    /// menu. The menu read the press in its own loop; its repeats at 30, 58 and 103 ms
    /// came to the window before the row's action had asked the question, and page T1
    /// took them as Enter. Here the menu is AppKit's notification that a menu began, and
    /// its press is never sent, as AppKit's own loop keeps it.
    func testTheRepeatsOfAReturnThatChoseAStockMenuRowReachNoPage() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        // Control: a key pressed and held in the page reaches it, its repeats too.
        XCTAssertTrue(send(key(125, in: a.window, at: 1), to: a, shop))
        XCTAssertTrue(send(key(125, repeated: true, in: a.window, at: 1.3), to: a, shop))
        XCTAssertEqual(a.page.keys, [125, 125], "a key the page saw go down repeats there")
        a.page.keys = []

        // The row's menu opens (a right-click), and Return goes down inside its loop.
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu(title: "T6"))
        // Its repeats, before the menu's action has run: nothing is asked yet.
        let repeats = heldReturn(in: a.window, from: 2, count: 8)
        for event in repeats.prefix(4) { XCTAssertFalse(send(event, to: a, shop), "a repeat of the menu's press is the menu's") }
        XCTAssertNil(shop.model.pendingProfileMove, "the action has not run")
        // The row's action: Move to Profile asks, and the window is held for the card.
        shop.ask()
        for event in repeats.suffix(4) { send(event, to: a, shop) }
        XCTAssertTrue(a.page.keys.isEmpty, "no repeat reached the page, before the action or after it")
        XCTAssertEqual(a.page.tookKeyboard, 0)

        // Repeats go on after the card has come: none answers it, none reaches the page.
        let keys = try waitForCard(in: a)
        for event in heldReturn(in: a.window, from: 3, count: 20) { send(event, to: a, shop) }
        XCTAssertNotNil(shop.model.pendingProfileMove, "the question still waits")
        XCTAssertFalse(shop.moved)
        XCTAssertTrue(a.page.keys.isEmpty)
        // A new press is a press: Return now answers the question (r2, H7).
        XCTAssertTrue(send(key(36, characters: "\r", in: a.window, at: 5), to: a, shop))
        XCTAssertTrue(shop.moved)
        XCTAssertNil(shop.model.pendingProfileMove)
        _ = keys
        // The page has its keyboard back; a key pressed there repeats there again.
        XCTAssertTrue(send(key(125, in: a.window, at: 6), to: a, shop))
        XCTAssertTrue(send(key(125, repeated: true, in: a.window, at: 6.3), to: a, shop))
        XCTAssertEqual(a.page.keys, [125, 125])
    }

    /// The same press held while a key went down in the page before the menu: the page's
    /// key does not let the menu's repeats through, even when it is the same key.
    func testAPressThePageSawBeforeTheMenuOpenedLetsNoRepeatThrough() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        XCTAssertTrue(send(key(36, characters: "\r", in: a.window, at: 1), to: a, shop), "Return pressed in the page")
        XCTAssertEqual(a.page.keys, [36])
        a.page.keys = []
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu(title: "T6"))
        for event in heldReturn(in: a.window, from: 2, count: 3) { XCTAssertFalse(send(event, to: a, shop)) }
        XCTAssertTrue(a.page.keys.isEmpty)
    }

    /// A Darni menu reads its keys in a loop of its own too (`DarniMenuPresenter.track`):
    /// the row's action runs inside it, and the repeats after it reach no page either.
    func testTheRepeatsOfAReturnThatChoseADarniMenuRowReachNoPage() throws {
        let shop = makeShop()
        let a = open(shop)
        becomeKey(a, shop)
        XCTAssertTrue(send(key(125, in: a.window, at: 1), to: a, shop))
        a.page.keys = []

        let presenter = DarniMenuPresenter()
        addTeardownBlock { @MainActor in presenter.close() }
        let state = try XCTUnwrap(presenter.show([DarniMenuItem("Beta One") { shop.ask() }], label: "Move to Profile",
                                                 anchor: .point(.zero), from: a.page, highlighted: 0))
        // Return goes down in the menu's loop: the menu chooses, closes, and the row asks.
        XCTAssertTrue(presenter.takes(key(36, characters: "\r", in: a.window, at: 2)), "the press is the menu's")
        XCTAssertTrue(state.isClosed)
        XCTAssertNotNil(shop.model.pendingProfileMove, "the row asked")
        for event in heldReturn(in: a.window, from: 2, count: 8) { XCTAssertFalse(send(event, to: a, shop), "its repeats go nowhere") }
        XCTAssertTrue(a.page.keys.isEmpty)
        try waitForCard(in: a)
        XCTAssertFalse(shop.moved)
        XCTAssertTrue(a.page.keys.isEmpty)
    }

    func testTheGateListensForEveryMenuAndTheMonitorAsksIt() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let monitor = try String(contentsOf: sources.appendingPathComponent("BrowserViewModel+CommandBarRouting.swift"), encoding: .utf8)
        let gate = try XCTUnwrap(monitor.range(of: "guard KeyRepeatGate.shared.passes(event) else { return nil }"))
        let question = try XCTUnwrap(monitor.range(of: "if questionTakesKey(event) { return event }"))
        XCTAssertTrue(gate.lowerBound < question.lowerBound, "before any of the shell's key handling")
        XCTAssertTrue(monitor.contains("_ = KeyRepeatGate.shared"), "listening from the moment the monitor is")
        let menu = try String(contentsOf: sources.appendingPathComponent("DarniMenu/DarniMenuPanel.swift"), encoding: .utf8)
        XCTAssertTrue(menu.contains("KeyRepeatGate.shared.menuOpened()"), "a Darni menu says it opened")
        let code = try String(contentsOf: sources.appendingPathComponent("KeyRepeatGate.swift"), encoding: .utf8)
        XCTAssertTrue(code.contains("forName: NSMenu.didBeginTrackingNotification, object: nil"), "every stock menu")
    }

    // MARK: A row's tooltip (r4, found on the way 2)

    /// On screen (r4): the row's own tooltip, its title and full address, still showed
    /// over the dimming. A row asks the same rule as the hover card.
    func testARowShowsNoTooltipWhileAQuestionDimsItsWindow() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        XCTAssertFalse(shop.model.questionCovers(sidebar: a.id))
        shop.ask()
        XCTAssertTrue(shop.model.questionCovers(sidebar: a.id), "from the call that asks")
        XCTAssertFalse(shop.model.questionCovers(sidebar: b.id), "another window's rows keep theirs")
        try waitForCard(in: a).keyDown(with: key(53))
        XCTAssertFalse(shop.model.questionCovers(sidebar: a.id), "answered: the tooltips are back")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let row = try String(contentsOf: sources.appendingPathComponent("Sidebar/TabRowView.swift"), encoding: .utf8)
        XCTAssertFalse(row.contains(".help("), "every tooltip of the row goes through rowHelp")
        XCTAssertTrue(row.contains(".rowHelp(showsHelp, tooltip)"), "the title and address")
        XCTAssertTrue(row.contains("help(shown ? text : \"\")"))
        let section = try String(contentsOf: sources.appendingPathComponent("Sidebar/TabSectionView.swift"), encoding: .utf8)
        XCTAssertTrue(section.contains("showsHelp: !model.questionCovers(sidebar: window)"), "a browser window's rows")
        let privateRows = try String(contentsOf: sources.appendingPathComponent("Private/PrivateBrowserView.swift"), encoding: .utf8)
        XCTAssertTrue(privateRows.contains("showsHelp: !model.questionCovers(sidebar: window.sidebarID)"), "a private window's rows")
    }

    // MARK: A row's hover card (r3, finding 4)

    func testARowsHoverCardDoesNotShowOverAQuestion() throws {
        let shop = makeShop()
        let a = open(shop), b = open(shop)
        becomeKey(a, shop)
        XCTAssertFalse(SidebarHoverPreview.questionCovers(a.page))
        shop.ask()
        XCTAssertTrue(SidebarHoverPreview.questionCovers(a.page), "from the call that asks")
        XCTAssertFalse(SidebarHoverPreview.questionCovers(b.page), "another window's rows show theirs")
        XCTAssertFalse(SidebarHoverPreview.questionCovers(nil))
        try waitForCard(in: a).keyDown(with: key(53))
        XCTAssertFalse(SidebarHoverPreview.questionCovers(a.page), "answered: the rows show their cards again")

        let code = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ReArc/Sidebar/SidebarHoverPreview.swift"), encoding: .utf8)
        XCTAssertTrue(code.contains("guard !Self.questionCovers(cell), let previewKind"), "a row the pointer enters starts no card")
        XCTAssertTrue(code.contains("cell.window != nil, !Self.questionCovers(cell),"), "a card that was due does not show")
        XCTAssertTrue(code.contains("contains(where: { Self.questionCovers(anchors[$0]?.value) }) { return cancel() }"), "and an open one closes")
    }
}
