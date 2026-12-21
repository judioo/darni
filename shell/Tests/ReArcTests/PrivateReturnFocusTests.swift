import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The self-test's step "Return in a new private window's address field: the page has the
/// keyboard" failed in RC 2024's run (2026-12-04: "the keyboard is with the window itself") and
/// twice in RC 2299's (2026-12-06: "the keyboard is with …SystemTextFieldFieldEditor").
///
/// The cause, reproduced here with the window's real view and a real page view, off screen:
/// after Return an AppKit text field sends its action and then selects its text again, so its
/// editor is first responder again in the same turn, after `submitPrivateAddress` took the
/// keyboard out of it. The page was asked once, a turn later, and stood back because somebody
/// (the field) had the keyboard. Which of three things followed depended on the order of two
/// turns of the main queue, the field's own request for the keyboard as its sidebar appears
/// and SwiftUI's write of the field's focus:
/// - Return a while after the field's request (a person typing): SwiftUI let the field go a few
///   milliseconds after the page was asked, and the keyboard was the window's (RC 2024's line);
/// - Return before the field's request (the self-test types at once): nothing let the field go,
///   and its editor kept the keyboard (RC 2299's line);
/// - Return in the turn after the request: the page took it. That was the only order that passed.
///
/// A real Return here is the field editor's own `insertNewline:`, which is what a Return key
/// does in it. The windows are far off screen and never ordered in.
@MainActor
final class PrivateReturnFocusTests: XCTestCase {
    private struct Opened {
        let model: BrowserViewModel
        /// Kept here: the model holds its presenter weakly.
        let presenter: RecordingWindowPresenter
        let privateWindow: PrivateWindowModel
        let host: NSWindow
        let page: NSView
        /// How often the keyboard had been taken back from the address field when the page
        /// first had it after Return (`openedAfterReturn`): the first look after Return counts.
        var takenBack = 0

        var pageHasKeyboard: Bool { host.firstResponder === page }
        var holder: String {
            guard let responder = host.firstResponder else { return "nobody" }
            return responder === host ? "the window itself" : NSStringFromClass(type(of: responder))
        }
    }

    /// A new private window as ⇧⌘N opens it, its view laid out in a window. No turn of the
    /// main queue has run: the field's own request for the keyboard is still to come.
    private func open() throws -> Opened {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-return-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let privateWindow = model.openPrivateWindow()
        XCTAssertTrue(privateWindow.selectedTab.isBlank, "⇧⌘N opens a blank tab")
        let host = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1000, height: 700),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = NSHostingView(rootView: PrivateBrowserWindowView(model: model, window: privateWindow))
        addTeardownBlock { @MainActor in host.close() }
        host.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(privateWindow.hostWindow === host, "the window's view names its window")
        let page = try XCTUnwrap((privateWindow.engine as? WKEngine)?.webView, "a WebKit page in this test run")
        XCTAssertTrue(page.window === host, "the page's view is in the window")
        return Opened(model: model, presenter: presenter, privateWindow: privateWindow, host: host, page: page)
    }

    private func field(in opened: Opened, file: StaticString = #filePath, line: UInt = #line) throws -> NSTextField {
        try XCTUnwrap(AddressFieldAutoFill.field(in: opened.host, placeholder: AddressFieldCopy.privateSidebarPlaceholder),
                      "no address field", file: file, line: line)
    }

    /// The address field's editor, with the keyboard. With `byAppKit` the window gives the
    /// field the keyboard here, before the field's own request: what a window that becomes
    /// the key one does for a key view of its choosing (these windows are never key, so the
    /// test does it). Otherwise the field must have taken it by its own request.
    private func editor(in opened: Opened, byAppKit: Bool, file: StaticString = #filePath, line: UInt = #line) throws -> NSTextView {
        let field = try field(in: opened, file: file, line: line)
        if byAppKit {
            XCTAssertNil(field.currentEditor(), "the field's own request has not run yet", file: file, line: line)
            XCTAssertTrue(opened.host.makeFirstResponder(field), file: file, line: line)
        }
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the address field has the keyboard", file: file, line: line)
        XCTAssertTrue(opened.host.firstResponder === editor, file: file, line: line)
        return editor
    }

    /// Types an address and presses Return, as a key does it in the field's editor.
    private func typeAndReturn(_ address: String, in editor: NSTextView, of opened: Opened, file: StaticString = #filePath, line: UInt = #line) {
        editor.insertText(address, replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(opened.privateWindow.addressText, address, "what is typed is the window's address", file: file, line: line)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// The page has the keyboard soon after Return, and still has it when every ask is over.
    private func expectThePageKeepsTheKeyboard(_ opened: Opened, after what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(opened.privateWindow.addressError, file: file, line: line)
        XCTAssertTrue(TestWait.until("the page has the keyboard after \(what)", timeout: 5, file: file, line: line) { opened.pageHasKeyboard },
                      "after \(what) the keyboard is with \(opened.holder)", file: file, line: line)
        RunLoop.main.run(until: Date().addingTimeInterval(Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval + 0.5))
        XCTAssertTrue(opened.pageHasKeyboard, "and it stays there: after \(what) the keyboard ended with \(opened.holder)", file: file, line: line)
    }

    private func settle(_ seconds: TimeInterval = 0.4) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Return in the three orders

    /// A person: the window opened, the field took the keyboard by its own request, and
    /// Return came a while later. Before the fix the keyboard ended with the window itself
    /// (RC 2024's failure line).
    func testReturnAWhileAfterTheWindowOpenedGivesThePageTheKeyboard() throws {
        let opened = try open()
        settle()
        let editor = try editor(in: opened, byAppKit: false)
        typeAndReturn("about:blank", in: editor, of: opened)
        expectThePageKeepsTheKeyboard(opened, after: "Return a while after the window opened")
    }

    /// The order that gives the self-test's line: the field has the keyboard before its own
    /// request, the address is typed and Return pressed before the main queue's next turn,
    /// in which the field asks for the keyboard itself. Before the fix the field's editor
    /// kept the keyboard for good (RC 2299's failure line).
    func testReturnBeforeTheFieldsOwnRequestGivesThePageTheKeyboard() throws {
        let opened = try open()
        let editor = try editor(in: opened, byAppKit: true)
        typeAndReturn("about:blank", in: editor, of: opened)
        expectThePageKeepsTheKeyboard(opened, after: "Return before the field's own request")
    }

    /// Return in the turn right after the field's own request: the one order that passed.
    func testReturnInTheTurnAfterTheFieldsOwnRequestGivesThePageTheKeyboard() throws {
        let opened = try open()
        let editor = try editor(in: opened, byAppKit: true)
        // On the main queue behind the field's request, which the view queued as it appeared.
        DispatchQueue.main.async { self.typeAndReturn("about:blank", in: editor, of: opened) }
        XCTAssertTrue(TestWait.forMainQueue())
        expectThePageKeepsTheKeyboard(opened, after: "Return in the turn after the field's own request")
    }

    // MARK: What stays as it was

    /// An address that cannot be read keeps the keyboard in the field, under its error, in
    /// both orders.
    func testAnAddressThatCannotBeReadKeepsTheKeyboardInTheField() throws {
        for byAppKit in [false, true] {
            let opened = try open()
            if !byAppKit { settle() }
            let editor = try editor(in: opened, byAppKit: byAppKit)
            typeAndReturn("   ", in: editor, of: opened)
            XCTAssertNotNil(opened.privateWindow.addressError, "nothing to load")
            settle(Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval + 0.5)
            XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host),
                          "the keyboard is with \(opened.holder) (the window gave the field the keyboard: \(byAppKit))")
        }
    }

    /// A new private window is still ready for typing: the field takes the keyboard by its
    /// own request when no Return came first.
    func testANewWindowsFieldStillTakesTheKeyboardByItself() throws {
        let opened = try open()
        XCTAssertNil(try field(in: opened).currentEditor(), "not in the turn the view appears")
        settle()
        XCTAssertNotNil(try field(in: opened).currentEditor(), "a turn later the address field has the keyboard")
    }

    // MARK: The page keeps the keyboard while the address loads (`pageKeepsKeyboardAfterSubmit`)

    /// A private window whose page had the keyboard after Return, the first ask done.
    private func openedAfterReturn() throws -> Opened {
        var opened = try open()
        settle()
        let editor = try editor(in: opened, byAppKit: false)
        typeAndReturn("about:blank", in: editor, of: opened)
        XCTAssertTrue(TestWait.until("the page has the keyboard after Return", timeout: 5) { opened.pageHasKeyboard },
                      "after Return the keyboard is with \(opened.holder)")
        opened.takenBack = opened.privateWindow.keyboardReturnsToPage
        return opened
    }

    private func waitOutTheClaim() {
        settle(Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval + 0.5)
    }

    /// An event as the app gets it from its queue, in no window: the app's local monitors
    /// see it, and nothing of the test's takes it.
    private func event(_ type: NSEvent.EventType) throws -> NSEvent {
        let now = ProcessInfo.processInfo.systemUptime
        if type == .keyDown || type == .keyUp {
            return try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: now, windowNumber: 0,
                                                  context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        }
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: now, windowNumber: 0,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// What the person does, through the app's own dispatch, as fast as a tap: every event
    /// of `types` in one turn, with no look of the claim between them.
    private func send(_ types: [NSEvent.EventType]) throws {
        for type in types { NSApp.sendEvent(try event(type)) }
    }

    /// The engine hides the page view that has the keyboard, as it does to the old page's
    /// view when a load commits. AppKit then gives the keyboard to the next key view, which
    /// is the address field.
    private func hidePageView(_ opened: Opened, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(opened.pageHasKeyboard, "the page has the keyboard", file: file, line: line)
        opened.page.isHidden = true
        XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host),
                      "AppKit gave the hidden view's keyboard to \(opened.holder)", file: file, line: line)
    }

    /// The claim took the keyboard from the address field for the page, once, and the page
    /// has it when its view is back.
    private func expectThePageGotTheKeyboardBack(_ opened: Opened, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TestWait.until("the keyboard is taken from the address field", timeout: 5, file: file, line: line) {
            opened.privateWindow.keyboardReturnsToPage == opened.takenBack + 1
        }, "the keyboard stayed with \(opened.holder)", file: file, line: line)
        opened.page.isHidden = false
        XCTAssertTrue(TestWait.until("the page has the keyboard again", timeout: 5, file: file, line: line) { opened.pageHasKeyboard },
                      "the keyboard is with \(opened.holder)", file: file, line: line)
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack + 1, file: file, line: line)
    }

    /// The claim is over and watches nothing; the address field kept the keyboard.
    private func expectTheFieldKeptTheKeyboard(_ opened: Opened, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        waitOutTheClaim()
        XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host), "\(why): the keyboard is with \(opened.holder)", file: file, line: line)
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack, "\(why): the keyboard was taken from the field", file: file, line: line)
        XCTAssertNil(opened.model.submittedPageKeyboards[opened.privateWindow.id], "\(why): the claim is over", file: file, line: line)
    }

    /// The claim stands from Return and watches the person's keys and buttons for all of
    /// its life; when its time is up it watches nothing.
    func testTheClaimWatchesFromReturnUntilItEnds() throws {
        let opened = try openedAfterReturn()
        let claim = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id], "a claim stands after Return")
        XCTAssertTrue(claim.isWatching)
        XCTAssertFalse(claim.personActed)
        waitOutTheClaim()
        XCTAssertFalse(opened.privateWindow.engine.isLoading, "about:blank is loaded")
        XCTAssertNil(opened.model.submittedPageKeyboards[opened.privateWindow.id], "its time is up")
        XCTAssertFalse(claim.isWatching, "and its monitor is gone")
        XCTAssertFalse(claim.personActed)
    }

    /// The keyboard of a page view the engine hid goes to the address field by AppKit's
    /// doing, with no act of the person's: the page has it again.
    func testAPageViewHiddenWhileItHasTheKeyboardGetsItBack() throws {
        let opened = try openedAfterReturn()
        hidePageView(opened)
        expectThePageGotTheKeyboardBack(opened)
    }

    /// Security PRF-01. A tap in the address field while the address loads: the button goes
    /// down and up between two looks of the claim, and the pointer may move after. The claim
    /// is over for good at the button down. Whatever then puts the keyboard in the field,
    /// even the engine hiding the page's view, it stays there, and what is typed is the field's.
    func testATapOrAQuickKeyAfterReturnEndsTheClaimForGood() throws {
        let acts: [(String, [NSEvent.EventType])] = [
            ("a button down and up", [.leftMouseDown, .leftMouseUp]),
            ("a button down and up, then the pointer moves", [.leftMouseDown, .leftMouseUp, .mouseMoved]),
            ("a key down and up", [.keyDown, .keyUp]),
            ("the other button", [.rightMouseDown, .rightMouseUp]),
            ("a third button", [.otherMouseDown, .otherMouseUp, .mouseMoved]),
        ]
        for (what, types) in acts {
            let opened = try openedAfterReturn()
            let claim = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id], what)
            try send(types)
            XCTAssertTrue(claim.personActed, "\(what) is the person's act")
            XCTAssertFalse(claim.isWatching, "\(what): the claim watches nothing more")
            hidePageView(opened)
            expectTheFieldKeptTheKeyboard(opened, what)
        }
    }

    /// The same with the keyboard put in the field by the click itself, the page's view still there.
    func testAClickInTheFieldAfterReturnKeepsTheKeyboardThere() throws {
        let opened = try openedAfterReturn()
        try send([.leftMouseDown, .leftMouseUp, .mouseMoved])
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))
        expectTheFieldKeptTheKeyboard(opened, "a click in the field")
    }

    /// What is no act of the person's leaves the claim standing: a pointer that moves, a key
    /// or a button that goes up with no press after Return.
    func testWhatIsNoActOfThePersonsLeavesTheClaimStanding() throws {
        let opened = try openedAfterReturn()
        let claim = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id])
        try send([.mouseMoved, .leftMouseUp, .keyUp, .mouseMoved])
        XCTAssertFalse(claim.personActed)
        XCTAssertTrue(claim.isWatching)
        hidePageView(opened)
        expectThePageGotTheKeyboardBack(opened)
    }

    func testOnlyAKeyOrAButtonGoingDownIsThePersonsAct() {
        let acts = SubmittedPageKeyboard.acts
        for type in [NSEvent.EventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            XCTAssertTrue(acts.contains(NSEvent.EventTypeMask(type: type)), "\(type.rawValue)")
        }
        for type in [NSEvent.EventType.keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp, .mouseMoved, .leftMouseDragged, .scrollWheel, .flagsChanged] {
            XCTAssertFalse(acts.contains(NSEvent.EventTypeMask(type: type)), "\(type.rawValue) puts the keyboard nowhere")
        }
    }

    /// A claim that ended takes no note of anything, and one act ends a claim for good.
    func testAnEndedClaimWatchesNothing() throws {
        let claim = SubmittedPageKeyboard(ask: 1, focusRequest: 0)
        XCTAssertFalse(claim.isWatching, "not before Return")
        claim.watch()
        XCTAssertTrue(claim.isWatching)
        claim.end()
        XCTAssertFalse(claim.isWatching)
        try send([.keyDown, .leftMouseDown])
        XCTAssertFalse(claim.personActed, "its monitor is removed")
        claim.watch()
        try send([.keyDown])
        XCTAssertTrue(claim.personActed)
        XCTAssertFalse(claim.isWatching, "one act ends it")
        claim.watch()
        XCTAssertFalse(claim.isWatching, "for good")
    }

    /// A field that gets the keyboard after the Return's own aftermath, with the page's view
    /// still there and no key or button pressed, was given it by the person some other way
    /// (VoiceOver): it keeps it.
    func testAFieldThatTakesTheKeyboardWhileThePageViewStaysKeepsIt() throws {
        let opened = try openedAfterReturn()
        settle(Double(BrowserViewModel.submittedFieldLooks) * BrowserViewModel.pageKeyboardInterval + 0.2)
        XCTAssertTrue(opened.pageHasKeyboard)
        XCTAssertNotNil(opened.model.submittedPageKeyboards[opened.privateWindow.id], "the claim still stands")
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))
        expectTheFieldKeptTheKeyboard(opened, "the page's view is still there")
    }

    /// Nobody has the keyboard after the page had it (its view left the window for a moment):
    /// the page takes it again. One hand-over used to be the end of the asking.
    func testNobodyHavingTheKeyboardAfterThePageHadItGivesItBackToThePage() throws {
        let opened = try openedAfterReturn()
        XCTAssertTrue(opened.host.makeFirstResponder(nil))
        XCTAssertTrue(opened.host.firstResponder === opened.host)

        XCTAssertTrue(TestWait.until("the page has the keyboard again", timeout: 5) { opened.pageHasKeyboard },
                      "the keyboard stayed with \(opened.holder)")
    }

    /// ⌘L after Return: the field has the keyboard and keeps it, whatever the page's view does.
    func testCommandLAfterReturnKeepsTheKeyboardInTheField() throws {
        let opened = try openedAfterReturn()
        opened.model.focusPrivateAddress(in: opened.privateWindow)

        XCTAssertTrue(TestWait.until("⌘L put the keyboard in the address field", timeout: 5) { PrivateAddressFieldProbe.hasKeyboard(in: opened.host) },
                      "after ⌘L the keyboard is with \(opened.holder)")
        opened.page.isHidden = true
        expectTheFieldKeptTheKeyboard(opened, "⌘L")
    }

    /// Whoever else has the keyboard keeps it, as before: a field that is not the address field.
    func testAnotherFieldKeepsTheKeyboard() throws {
        let opened = try openedAfterReturn()
        let other = NSTextField(frame: NSRect(x: 400, y: 300, width: 200, height: 24))
        opened.host.contentView?.addSubview(other)
        XCTAssertTrue(opened.host.makeFirstResponder(other))
        XCTAssertFalse(PrivateAddressFieldProbe.hasKeyboard(in: opened.host))

        waitOutTheClaim()
        XCTAssertTrue(other.currentEditor() != nil && opened.host.firstResponder === other.currentEditor(),
                      "the keyboard ended with \(opened.holder)")
        XCTAssertNil(opened.model.submittedPageKeyboards[opened.privateWindow.id])
    }

    /// The claim ends when its time is up and the address is no longer loading: the keyboard
    /// is taken from the field no more, even when the page's view goes.
    func testTheClaimEndsWhenItsTimeIsUp() throws {
        let opened = try openedAfterReturn()
        waitOutTheClaim()
        XCTAssertFalse(opened.privateWindow.engine.isLoading, "about:blank is loaded")
        hidePageView(opened)
        expectTheFieldKeptTheKeyboard(opened, "the claim's time is up")
    }

    /// A closed window's claim ends with it, at once, and watches nothing more.
    func testAClosedWindowsClaimEnds() throws {
        let opened = try openedAfterReturn()
        let claim = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id])
        opened.model.privateWindowClosed(opened.privateWindow.id)
        XCTAssertNil(opened.model.submittedPageKeyboards[opened.privateWindow.id])
        XCTAssertFalse(claim.isWatching)
        hidePageView(opened)
        expectTheFieldKeptTheKeyboard(opened, "the window closed")
    }

    /// A second Return in the window starts a claim of its own, and the first watches nothing more.
    func testASecondReturnStartsItsOwnClaim() throws {
        let opened = try openedAfterReturn()
        let first = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id])
        opened.privateWindow.addressText = "about:blank"
        opened.model.submitPrivateAddress(in: opened.privateWindow)
        let second = try XCTUnwrap(opened.model.submittedPageKeyboards[opened.privateWindow.id])
        XCTAssertFalse(first === second)
        XCTAssertFalse(first.isWatching)
        XCTAssertTrue(second.isWatching)
    }

    func testTheAddressFieldIsKnownByItsPlaceholder() throws {
        let host = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 200),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in host.close() }
        XCTAssertFalse(BrowserViewModel.addressFieldHasKeyboard(in: host), "the window itself")
        for (placeholder, isAddress) in [(AddressFieldCopy.privateSidebarPlaceholder, true), (AddressFieldCopy.privateWindowPlaceholder, true),
                                         ("Find in page", false)] {
            let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
            field.placeholderString = placeholder
            host.contentView?.addSubview(field)
            XCTAssertFalse(BrowserViewModel.addressFieldHasKeyboard(in: host), "\(placeholder): not while it has no keyboard")
            XCTAssertTrue(host.makeFirstResponder(field))
            XCTAssertEqual(BrowserViewModel.addressFieldHasKeyboard(in: host), isAddress, placeholder)
            XCTAssertTrue(host.makeFirstResponder(nil))
            field.removeFromSuperview()
        }
    }

    // MARK: The field's own request (`PrivateWindowModel.focusAddressAsItAppears`)

    private func privateWindow(showing url: URL?) -> PrivateWindowModel {
        PrivateWindowModel(session: UUID(), parentProfileID: UUID(), tab: PrivateTab(engine: KeyboardTestEngine(url: url)))
    }

    /// The race itself, with the main queue's turn in the test's hand: the field's request,
    /// then Return, then the turn. The turn asks for nothing.
    func testAFocusAskedForBeforeReturnIsNotGivenAfterIt() {
        let window = privateWindow(showing: nil)
        var turns: [() -> Void] = []
        var focused = 0
        window.focusAddressAsItAppears(later: { turns.append($0) }) { focused += 1 }
        XCTAssertEqual(turns.count, 1, "a blank window asks for the keyboard a turn later")
        XCTAssertEqual(focused, 0, "not in the turn its sidebar appears")

        window.addressText = "about:blank"
        window.submitAddress(schemes: NavigationURLPolicy.EngineSchemes.chromium)
        XCTAssertNil(window.addressError)
        XCTAssertEqual(window.addressSubmits, 1)
        turns.forEach { $0() }
        XCTAssertEqual(focused, 0, "Return came first: the keyboard is the page's")
    }

    func testAFocusAskedForIsGivenWhenNoReturnCame() {
        let window = privateWindow(showing: nil)
        var turns: [() -> Void] = []
        var focused = 0
        window.focusAddressAsItAppears(later: { turns.append($0) }) { focused += 1 }
        turns.forEach { $0() }
        XCTAssertEqual(focused, 1)
    }

    /// An address that could not be read is no Return that sent the keyboard to a page.
    func testAnUnreadableAddressLeavesTheRequestStanding() {
        let window = privateWindow(showing: nil)
        var turns: [() -> Void] = []
        var focused = 0
        window.focusAddressAsItAppears(later: { turns.append($0) }) { focused += 1 }
        window.addressText = "   "
        window.submitAddress(schemes: NavigationURLPolicy.EngineSchemes.chromium)
        XCTAssertNotNil(window.addressError)
        XCTAssertEqual(window.addressSubmits, 0)
        turns.forEach { $0() }
        XCTAssertEqual(focused, 1, "the keyboard stays in the field, under its error")
    }

    /// A window that shows a page asks for nothing as its sidebar appears, unless ⌘L or ⌘T
    /// asked while the sidebar was hidden.
    func testAWindowThatShowsAPageAsksOnlyForAnOpenRequest() {
        let window = privateWindow(showing: URL(string: "https://example.test/")!)
        var turns: [() -> Void] = []
        var focused = 0
        window.focusAddressAsItAppears(later: { turns.append($0) }) { focused += 1 }
        XCTAssertTrue(turns.isEmpty, "a page is shown: its sidebar appearing asks for nothing")

        window.addressFocusRequest += 1
        window.focusAddressAsItAppears(later: { turns.append($0) }) { focused += 1 }
        turns.forEach { $0() }
        XCTAssertEqual(focused, 1, "⌘L came before the field existed")
    }

    // MARK: The self-test's loop of the step (`SelfTestPrivateReturnLoop`)

    func testTheLoopFlagIsReadOnlyInASelfTestRun() {
        let app = "/Applications/Darni.app/Contents/MacOS/ReArc"
        let flag = SelfTestPrivateReturnLoop.flagPrefix
        XCTAssertEqual(flag, "--rearc-selftest-private-return-loop=")
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest"]), .times(1), "without the flag the step runs once")
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest", flag + "20"]), .times(20))
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest", flag + "1"]), .times(1))
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest", flag + "100"]), .times(SelfTestPrivateReturnLoop.limit))
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest", flag + "5", flag + "20"]), .times(20), "the last one counts")
        XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, flag + "20"]), .times(1), "not without the self-test's own flag")
        for bad in ["0", "101", "-3", "twenty", "", "2.5", "020", " 20"] {
            XCTAssertEqual(SelfTestPrivateReturnLoop.request([app, "--rearc-selftest", flag + bad]), .unreadable(bad), "'\(bad)' is no count")
        }
        // The flag alone still marks a launch as a self-test's, never the person's own (QD-01).
        XCTAssertEqual(ShellDataLocation.throwaway(arguments: [app, flag + "20"]), .selfTest)
    }

    func testTheLoopAddsItsTimeToTheLimit() {
        let app = "/Applications/Darni.app/Contents/MacOS/ReArc"
        let flag = SelfTestPrivateReturnLoop.flagPrefix
        XCTAssertEqual(SelfTestPrivateReturnLoop.extraSeconds([app, "--rearc-selftest"]), 0)
        XCTAssertEqual(SelfTestPrivateReturnLoop.extraSeconds([app, "--rearc-selftest", flag + "20"]), 19 * SelfTestPrivateReturnLoop.secondsPerRun)
        XCTAssertEqual(SelfTestPrivateReturnLoop.extraSeconds([app, "--rearc-selftest", flag + "x"]), 0)
        XCTAssertGreaterThan(SelfTestPrivateReturnLoop.secondsPerRun, 6, "a time that fails waits 6 s for the page")
    }

    /// The pieces that are compiled only with the engine or run only in a release, read as
    /// text: release.sh passes the flag and reads the count back, and the self-test's own
    /// limit grows by what release.sh's does.
    func testReleaseShAndTheSelfTestAgreeOnTheLoop() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let release = try String(contentsOf: shell.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        let selfTest = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        XCTAssertTrue(release.contains("--private-return-loop) PRIVATE_RETURN_LOOP=\"$2\""), "release.sh takes --private-return-loop N")
        // The self-test runs on the copy release.sh checks: the verify copy, or a --qa bundle kept for a listed step.
        XCTAssertTrue(release.contains("\"$CHECK_APP/Contents/MacOS/ReArc\" ${loop_times:+\"\(SelfTestPrivateReturnLoop.flagPrefix)$loop_times\"}"),
                      "and passes the self-test's flag in the start it checks, for more than one time only")
        XCTAssertTrue(release.contains("\nSELFTEST_TIMEOUT=$(( SELFTEST_TIMEOUT + (PRIVATE_RETURN_LOOP - 1) * \(Int(SelfTestPrivateReturnLoop.secondsPerRun)) ))\n"),
                      "release.sh's limit grows by the same seconds a time as the self-test's own")
        XCTAssertTrue(selfTest.contains("Self.watchdogSeconds + SelfTestPrivateReturnLoop.extraSeconds(CommandLine.arguments)"))
        // The count, in the words release.sh reads back.
        XCTAssertTrue(selfTest.contains("log(\"private Return loop: \\(times - failed.count)/\\(times) passed\")"))
        XCTAssertTrue(release.contains("grep -Eo \"private Return loop: [0-9]+/[0-9]+ passed\" \"$LOG\""))
        XCTAssertTrue(release.contains("\"private Return loop: $PRIVATE_RETURN_LOOP/$PRIVATE_RETURN_LOOP passed\""),
                      "a run that passes without the whole count is refused")
    }

    /// Both address fields of a private window let go when the model says the page has the keyboard.
    func testBothPrivateAddressFieldsLetGoWhenAsked() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc/Private")
        for file in ["PrivateBrowserView.swift", "PrivateWindow.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains(".onChange(of: window.addressBlurRequest) { _, _ in addressFocused = false }"), file)
        }
    }
}

/// A private window's address field is being edited: its field editor is first responder.
/// Written from AppKit's own terms, so these tests say the same thing before and after the fix.
@MainActor
enum PrivateAddressFieldProbe {
    static func hasKeyboard(in host: NSWindow) -> Bool {
        guard let editor = host.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSTextField else { return false }
        return AddressFieldCopy.isAddressField(field)
    }
}
