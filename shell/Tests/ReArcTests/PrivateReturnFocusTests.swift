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

    private func inputEvent(_ type: NSEvent.EventType, at timestamp: TimeInterval) throws -> NSEvent {
        if type == .keyDown || type == .keyUp {
            return try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: 0,
                                                  context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        }
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: 0,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// The field gets the keyboard back by nobody's doing while the address loads (the engine
    /// hid the page view that had it, and AppKit took the next key view): the page has it again.
    func testTheFieldTakingTheKeyboardByItselfAfterReturnGivesItBackToThePage() throws {
        let opened = try openedAfterReturn()
        let taken = opened.takenBack
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))
        XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host))

        XCTAssertTrue(TestWait.until("the page has the keyboard again", timeout: 5) { opened.pageHasKeyboard },
                      "the keyboard stayed with \(opened.holder)")
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, taken + 1, "counted, for the self-test's record")
        waitOutTheClaim()
        XCTAssertTrue(opened.pageHasKeyboard, "and it stays there: the keyboard ended with \(opened.holder)")
    }

    /// What AppKit does when the view that has the keyboard is hidden, which is what the
    /// engine does to the old page's view when a load commits: it gives the keyboard to the
    /// next key view, here the address field. The page has it again once its view is back.
    func testAPageViewHiddenWhileItHasTheKeyboardGetsItBack() throws {
        let opened = try openedAfterReturn()
        opened.page.isHidden = true
        XCTAssertFalse(opened.pageHasKeyboard, "AppKit took the keyboard from the hidden view")
        let after = opened.holder
        opened.page.isHidden = false

        XCTAssertTrue(TestWait.until("the page has the keyboard again", timeout: 5) { opened.pageHasKeyboard },
                      "AppKit gave the keyboard to \(after), and it stayed with \(opened.holder)")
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

    /// A click or a key after Return is the person's: the field they clicked keeps the keyboard.
    func testAClickInTheFieldAfterReturnKeepsTheKeyboardThere() throws {
        for type in [NSEvent.EventType.leftMouseDown, .keyDown] {
            let opened = try openedAfterReturn()
            let event = try inputEvent(type, at: ProcessInfo.processInfo.systemUptime + 1)
            opened.model.lastEventProvider = { event }
            XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))

            waitOutTheClaim()
            XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host), "after \(type.rawValue) the keyboard is with \(opened.holder)")
            XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack)
        }
    }

    /// The Return itself, its key going up and a pointer that moves are not the person
    /// putting the keyboard somewhere: the page still gets it back.
    func testWhatIsNoActOfThePersonsLeavesTheClaimStanding() throws {
        let opened = try openedAfterReturn()
        let moved = try inputEvent(.mouseMoved, at: ProcessInfo.processInfo.systemUptime + 1)
        opened.model.lastEventProvider = { moved }
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))

        XCTAssertTrue(TestWait.until("the page has the keyboard again", timeout: 5) { opened.pageHasKeyboard },
                      "the keyboard stayed with \(opened.holder)")
    }

    func testOnlyAKeyOrAButtonPressedAfterReturnIsThePersonsAct() throws {
        let since = 100.0
        XCTAssertFalse(BrowserViewModel.personActed(nil, since: since), "no event at all")
        for type in [NSEvent.EventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            XCTAssertTrue(BrowserViewModel.personActed(try inputEvent(type, at: since + 0.01), since: since), "\(type.rawValue) after Return")
            XCTAssertFalse(BrowserViewModel.personActed(try inputEvent(type, at: since), since: since), "\(type.rawValue) at Return: the Return itself")
            XCTAssertFalse(BrowserViewModel.personActed(try inputEvent(type, at: since - 1), since: since), "\(type.rawValue) before Return")
        }
        for type in [NSEvent.EventType.keyUp, .leftMouseUp, .mouseMoved, .leftMouseDragged] {
            XCTAssertFalse(BrowserViewModel.personActed(try inputEvent(type, at: since + 0.01), since: since), "\(type.rawValue) moves no keyboard")
        }
    }

    /// ⌘L after Return: the field has the keyboard and keeps it.
    func testCommandLAfterReturnKeepsTheKeyboardInTheField() throws {
        let opened = try openedAfterReturn()
        opened.model.focusPrivateAddress(in: opened.privateWindow)

        XCTAssertTrue(TestWait.until("⌘L put the keyboard in the address field", timeout: 5) { PrivateAddressFieldProbe.hasKeyboard(in: opened.host) },
                      "after ⌘L the keyboard is with \(opened.holder)")
        waitOutTheClaim()
        XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host), "the keyboard ended with \(opened.holder)")
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack)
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
    }

    /// The claim ends with its ask when the address is no longer loading: the keyboard is
    /// taken from nobody later on.
    func testTheClaimEndsWhenItsTimeIsUp() throws {
        let opened = try openedAfterReturn()
        waitOutTheClaim()
        XCTAssertFalse(opened.privateWindow.engine.isLoading, "about:blank is loaded")
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))

        waitOutTheClaim()
        XCTAssertTrue(PrivateAddressFieldProbe.hasKeyboard(in: opened.host), "the keyboard is with \(opened.holder)")
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack)
    }

    /// A closed window asks for nothing more.
    func testAClosedWindowsClaimEnds() throws {
        let opened = try openedAfterReturn()
        opened.model.privateWindowClosed(opened.privateWindow.id)
        XCTAssertTrue(opened.host.makeFirstResponder(try field(in: opened)))

        waitOutTheClaim()
        XCTAssertEqual(opened.privateWindow.keyboardReturnsToPage, opened.takenBack, "the keyboard is with \(opened.holder)")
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
        XCTAssertTrue(release.contains("\"$APP/Contents/MacOS/ReArc\" ${loop_times:+\"\(SelfTestPrivateReturnLoop.flagPrefix)$loop_times\"}"),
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
