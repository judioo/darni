import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// "Open N more links?" is drawn where the person will see it (on screen, 2026-12-06, shipped
/// 2326: seven links that open in Little Darni put five Little Darni windows over the browser
/// window, and the card showed on the browser window under them).
///
/// Real windows, off every screen and never ordered in: a browser window wired as `BrowserView`
/// wires its questions (`QuestionWindowContent`), and the real `LittleArcWindowView` in each
/// Little Darni window the model asks its presenter for. The presenter says which window is in
/// front the way the Chromium shell does: the last one shown in front. A window "becomes key"
/// by AppKit's own notification, posted here, and closes by `close()`.
///
/// The model's side of the same rules, with no window: `IncomingLinkShellTests`.
@MainActor
final class HeldLinksCardFrontTests: XCTestCase {

    /// Opens a real off-screen window for every Little Darni window asked for.
    private final class WindowPresenter: BrowserWindowPresenting {
        weak var model: BrowserViewModel?
        var front: FrontWindow?
        var windows: [LittleArcWindow.ID: NSWindow] = [:]
        var focused: [SidebarWindowID] = []

        func presentLittleArcWindow(_ id: LittleArcWindow.ID, inFront: Bool) {
            guard let model else { return }
            if windows[id] == nil {
                windows[id] = MainActor.assumeIsolated {
                    let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 760, height: 500),
                                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = NSHostingView(rootView: LittleArcWindowView(model: model, windowID: id))
                    return window
                }
            }
            if inFront { front = .littleArc(id) }
        }

        func dismissLittleArcWindow(_ id: LittleArcWindow.ID) {
            let window = windows.removeValue(forKey: id)
            MainActor.assumeIsolated { window?.close() }
        }
        func presentPrivateWindow(_ window: PrivateWindowModel) {}
        func focusBrowserWindow(_ id: SidebarWindowID) {
            focused.append(id)
            front = .browser(id)
        }
        func frontWindow() -> FrontWindow? { front }
        func window(forLittleArc id: LittleArcWindow.ID) -> NSWindow? { windows[id] }
    }

    private final class Clock {
        var now: TimeInterval = 1000
    }

    private struct Shop {
        let model: BrowserViewModel
        let presenter: WindowPresenter
        let browser: NSWindow
        let browserID: SidebarWindowID
        var store: SidebarStore { model.store }

        func window(_ id: LittleArcWindow.ID) -> NSWindow? { presenter.windows[id] }
    }

    private let clock = Clock()

    /// A model whose links open in Little Darni, one browser window that is the key one, and
    /// the presenter that says it is in front.
    private func makeShop() throws -> Shop {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-held-links-front-\(UUID().uuidString)")
        addTeardownBlock { @MainActor in _ = try? FileManager.default.removeItem(at: folder) }
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-held-links-front-\(UUID().uuidString)"))
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-held-links-front-unload-\(UUID().uuidString)"))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in IncomingLinkShellTests.LinkEngine() }
        model.externalLinkDestination = .littleArc
        let presenter = WindowPresenter()
        presenter.model = model
        model.windowPresenter = presenter
        let realClock = DarniConfirmKeyView.clock
        DarniConfirmKeyView.clock = { [clock] in clock.now }

        let browser = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
        browser.isReleasedWhenClosed = false
        let id = SidebarWindowID()
        store.registerWindow(id, spaceID: store.activeSpaceID)
        browser.contentView = NSHostingView(rootView: QuestionWindowContent(model: model, id: id))
        addTeardownBlock { @MainActor in
            DarniConfirmKeyView.clock = realClock
            model.answerHeldLinks(open: false)
            for window in presenter.windows.values { window.close() }
            browser.close()
            model.windowPresenter = nil
            // The presenter lives as long as the model's use of it.
            _ = presenter
        }
        XCTAssertTrue(TestWait.until("the browser window is on the model's record", timeout: 5) { model.sidebarWindowID(of: browser) == id })
        let shop = Shop(model: model, presenter: presenter, browser: browser, browserID: id)
        becomeKey(browser, shop)
        XCTAssertEqual(store.keyWindowID, id)
        presenter.front = .browser(id)
        return shop
    }

    /// AppKit's report that `window` is the key window now.
    private func becomeKey(_ window: NSWindow, _ shop: Shop) {
        shop.model.keyWindowProvider = { [weak window] in window }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    private func links(_ count: Int, from first: Int = 0) -> [URL] {
        (first ..< first + count).map { URL(string: "https://burst.example/\($0)")! }
    }

    private func all<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The card's own key view in a window; a hold is not a card.
    private func card(in window: NSWindow?) -> DarniConfirmKeyView? {
        all(DarniConfirmKeyView.self, in: window?.contentView).first { !$0.isHold && $0.isAsked }
    }

    private func holds(in window: NSWindow?) -> [DarniConfirmKeyView] {
        all(DarniConfirmKeyView.self, in: window?.contentView).filter(\.isHold)
    }

    @discardableResult
    private func waitForCard(in window: NSWindow?, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws -> DarniConfirmKeyView {
        XCTAssertTrue(TestWait.until("the card has the keyboard in \(what)", timeout: 5, file: file, line: line) {
            self.card(in: window)?.holdsKeyboard == true
        }, file: file, line: line)
        return try XCTUnwrap(card(in: window), file: file, line: line)
    }

    private func waitForNoCard(in window: NSWindow?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TestWait.until("the card left \(what)", timeout: 5, file: file, line: line) { self.card(in: window) == nil },
                      file: file, line: line)
    }

    /// Long enough for a card that was coming to have come.
    private func settle() {
        TestWait.forMainQueue(turns: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    private func key(_ keyCode: UInt16, in window: NSWindow?) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }

    private func button(_ label: String, under root: Any) -> AnyObject? {
        AccessibilityTree.elements(labelled: label, in: root, maxDepth: 20).first { ($0.accessibilityRole?() as NSAccessibility.Role?) == .button }
    }

    /// Seven links, as `open` hands them over: five Little Darni windows and the question.
    private func burst(_ shop: Shop, count: Int = 7) throws -> [LittleArcWindow.ID] {
        for url in links(count) { shop.model.openExternalURL(url, at: Date()) }
        let little = shop.store.littleArcLiveWindows.map(\.id)
        XCTAssertEqual(little.count, 5)
        XCTAssertEqual(Set(shop.presenter.windows.keys), Set(little), "a window for each")
        XCTAssertEqual(shop.model.heldExternalLinks?.urls.count, count - 5)
        return little
    }

    // MARK: The card is in the window in front

    /// The reported case. The card is drawn in the fifth Little Darni window, the one in
    /// front, and nowhere else: not in the browser window under them. No window had reported
    /// the keyboard: the presenter's word is enough.
    func testABurstIntoLittleDarniDrawsTheCardInTheLittleDarniWindowInFront() throws {
        let shop = try makeShop()
        let little = try burst(shop)
        let front = try XCTUnwrap(shop.window(little[4]))
        XCTAssertNil(shop.model.keyLittleArcID, "no Little Darni window has reported the keyboard yet")

        // Held for the card in the call that asked, as a browser window is.
        XCTAssertEqual(holds(in: front).count, 1, "the front window is held for its card in the call that asks")
        XCTAssertTrue(holds(in: shop.browser).isEmpty, "the browser window is held for no card it will not draw")
        XCTAssertTrue(DarniQuestions.shared.isUp(in: front), "the front window's commands are the question's")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: shop.browser))

        let card = try waitForCard(in: front, "the Little Darni window in front")
        XCTAssertTrue(holds(in: front).isEmpty, "the card took over from the hold")
        settle()
        XCTAssertNil(self.card(in: shop.browser), "the browser window under the Little Darni windows draws no card")
        for id in little.dropLast() { XCTAssertNil(self.card(in: shop.window(id)), "one card, in the front window only") }
        XCTAssertTrue(shop.presenter.focused.isEmpty, "the browser window is not brought over the windows the links opened")

        // Don't Open is the default, and Return answers only once the card has been up 0.3 s.
        card.keyDown(with: key(36, in: front))
        XCTAssertEqual(shop.model.heldExternalLinks?.urls.count, 2, "a Return on its way when the card came answers nothing")
        clock.now += DarniQuestions.confirmDelay + 0.01
        card.keyDown(with: key(36, in: front))
        XCTAssertNil(shop.model.heldExternalLinks, "Return is Don't Open")
        XCTAssertEqual(shop.store.littleArcLiveWindows.count, 5, "the held links did not open")
        waitForNoCard(in: front, "the front window")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: front), "the window's commands are its own again")
    }

    /// Esc is Don't Open at once, on a Little Darni window as on a browser window.
    func testEscOnTheLittleDarniCardIsDontOpen() throws {
        let shop = try makeShop()
        let little = try burst(shop)
        let front = shop.window(little[4])
        let card = try waitForCard(in: front, "the Little Darni window in front")
        card.keyDown(with: key(53, in: front))
        XCTAssertNil(shop.model.heldExternalLinks)
        XCTAssertEqual(shop.store.littleArcLiveWindows.count, 5)
    }

    /// Open takes a click on its own button, in a Little Darni window as in a browser
    /// window: the held links open as the others did. Both buttons are there to press.
    func testOpenOnTheLittleDarniCardOpensTheHeldLinks() throws {
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        let shop = try makeShop()
        let little = try burst(shop)
        try waitForCard(in: shop.window(little[4]), "the Little Darni window in front")
        let host = try XCTUnwrap(shop.window(little[4])?.contentView)
        XCTAssertTrue(TestWait.until("the card's buttons are in the accessibility tree", timeout: 5) { self.button("Open", under: host) != nil })
        XCTAssertNotNil(button("Don't Open", under: host), "Don't Open is always shown")
        XCTAssertNotNil(AccessibilityTree.element(labelled: "Open 2 more links?", in: host, maxDepth: 20), "the count, and nothing of the links")
        XCTAssertEqual(button("Open", under: host)?.accessibilityPerformPress?(), true)
        XCTAssertNil(shop.model.heldExternalLinks)
        XCTAssertEqual(shop.store.littleArcLiveWindows.count, 7)
        XCTAssertNil(shop.model.heldLinksLittleArcID)
        waitForNoCard(in: shop.window(little[4]), "the window that asked")
        settle()
        for window in shop.presenter.windows.values { XCTAssertNil(self.card(in: window)) }
        XCTAssertNil(self.card(in: shop.browser))
    }

    // MARK: The card follows the keyboard

    /// The person goes to the browser window, and back to a Little Darni window: the card
    /// is in the window they are in, and in one window at a time.
    func testTheCardGoesToTheWindowThatTakesTheKeyboard() throws {
        let shop = try makeShop()
        let little = try burst(shop)
        let front = try XCTUnwrap(shop.window(little[4]))
        try waitForCard(in: front, "the Little Darni window in front")

        becomeKey(shop.browser, shop)
        XCTAssertEqual(holds(in: shop.browser).count, 1, "the browser window is held for the card in the call that makes it key")
        try waitForCard(in: shop.browser, "the browser window")
        waitForNoCard(in: front, "the Little Darni window")
        XCTAssertFalse(DarniQuestions.shared.isUp(in: front))

        let second = try XCTUnwrap(shop.window(little[1]))
        becomeKey(second, shop)
        XCTAssertEqual(shop.model.keyLittleArcID, little[1], "the real window's view reported the keyboard")
        try waitForCard(in: second, "the second Little Darni window")
        waitForNoCard(in: shop.browser, "the browser window")
        XCTAssertTrue(holds(in: shop.browser).isEmpty)
        XCTAssertEqual(shop.model.heldExternalLinks?.urls.count, 2, "nothing was answered on the way")

        // The keyboard goes to another app: the card stays in the window that drew it.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: second)
        XCTAssertNil(shop.model.keyLittleArcID)
        settle()
        XCTAssertNotNil(self.card(in: second))
        XCTAssertNil(self.card(in: shop.browser))
    }

    // MARK: The question goes with the window that draws it

    /// The close button of the Little Darni window that draws the card: Don't Open.
    func testClosingTheLittleDarniWindowThatDrawsTheCardWithdrawsTheQuestion() throws {
        let shop = try makeShop()
        let little = try burst(shop, count: 9)
        let front = try XCTUnwrap(shop.window(little[4]))
        try waitForCard(in: front, "the Little Darni window in front")

        // Another window of the burst closes: the question stays where it is.
        shop.window(little[0])?.close()
        XCTAssertEqual(shop.model.heldExternalLinks?.urls.count, 4)

        front.close()
        XCTAssertNil(shop.model.heldExternalLinks, "withdrawn as Don't Open")
        settle()
        XCTAssertNil(self.card(in: shop.browser), "and never shown in another window afterwards")
        for id in little.dropFirst().dropLast() { XCTAssertNil(self.card(in: shop.window(id))) }
        XCTAssertEqual(shop.presenter.windows.count, 5, "no held link opened a window")
    }

    /// The browser window that asked closes while a Little Darni window draws the card: the
    /// question goes with it, as before.
    func testClosingTheBrowserWindowThatAskedTakesTheCardOffTheLittleDarniWindow() throws {
        let shop = try makeShop()
        let little = try burst(shop)
        let front = shop.window(little[4])
        try waitForCard(in: front, "the Little Darni window in front")
        shop.browser.close()
        XCTAssertNil(shop.model.heldExternalLinks)
        waitForNoCard(in: front, "the Little Darni window")
        XCTAssertEqual(shop.store.littleArcLiveWindows.count, 5)
    }

    // MARK: Links that open as tabs

    /// Links that open in the current space ask in the browser window, as they did. When
    /// another window is in front of it, it comes forward for the question.
    func testABurstIntoTheCurrentSpaceAsksInTheBrowserWindowAndBringsItForward() throws {
        let shop = try makeShop()
        shop.model.externalLinkDestination = .activeSpace
        shop.presenter.front = .other
        for url in links(7) { shop.model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(shop.presenter.focused, [shop.browserID])
        try waitForCard(in: shop.browser, "the browser window")
        XCTAssertNil(shop.model.heldLinksLittleArcID)
    }

    // MARK: One rule, written once

    /// A Little Darni window draws the card by the model's rule, and a browser window by
    /// `showsQuestion`, which stands back while a Little Darni window draws it.
    func testBothPromptsAskTheModel() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let prompt = try String(contentsOf: sources.appendingPathComponent("Prompts/HeldLinksPrompt.swift"), encoding: .utf8)
        XCTAssertTrue(prompt.contains("model.showsQuestion(.heldLinks, in: window)"))
        XCTAssertTrue(prompt.contains("model.showsHeldLinks(inLittleArc: windowID)"))
        XCTAssertTrue(prompt.contains("cancelIsDefault: true"), "Don't Open is the default in every window")
        XCTAssertEqual(prompt.components(separatedBy: "DarniConfirm(").count - 1, 1, "one card for both kinds of window")
        let little = try String(contentsOf: sources.appendingPathComponent("LittleArc/LittleArcWindowView.swift"), encoding: .utf8)
        XCTAssertTrue(little.contains(".modifier(LittleArcHeldLinksPrompt(model: model, windowID: windowID))"))
        XCTAssertTrue(little.contains("model.withdrawQuestions(closingLittleArc: windowID)"), "a closing window withdraws the card it draws")
    }

    /// The self-test's step for this hands its burst over as the other link steps do: Apple
    /// Events to the copy's own process number (`SelfTestLinkHandOver`, security QD-02), never
    /// a command LaunchServices routes. It runs right after the burst into the current space.
    func testTheSelfTestStepSendsItsBurstByProcessNumber() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let selfTest = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        let start = try XCTUnwrap(selfTest.range(of: "private func incomingLinkLittleDarniBurstChecks("))
        let end = try XCTUnwrap(selfTest.range(of: "\n    }\n", range: start.upperBound ..< selfTest.endIndex))
        let step = String(selfTest[start.lowerBound ..< end.upperBound])
        XCTAssertTrue(step.contains("model.externalLinkDestination = .littleArc"), "links open in Little Darni for the step")
        XCTAssertTrue(step.contains("let how = try handOverAsAnotherApp(burst)"), "the burst goes through the one hand-over")
        XCTAssertFalse(step.contains("Process("), "the step starts no command of its own")
        XCTAssertFalse(step.contains("ExternalLinkRouter.shared.receive"), "and does not skip the Apple Event")
        let handOver = try XCTUnwrap(selfTest.range(of: "private func handOverAsAnotherApp("))
        let handOverEnd = try XCTUnwrap(selfTest.range(of: "\n    }\n", range: handOver.upperBound ..< selfTest.endIndex))
        XCTAssertTrue(selfTest[handOver.lowerBound ..< handOverEnd.upperBound]
            .contains("SelfTestLinkHandOver.send(links, toProcess: ProcessInfo.processInfo.processIdentifier, runningFrom: Bundle.main.bundleURL)"))
        XCTAssertTrue(selfTest.contains("""
                try await incomingLinkGuardChecks(model: model, store: store, base: base, window: window)
                try await incomingLinkLittleDarniBurstChecks(model: model, store: store, base: base, window: window)
        """), "the step runs, after the burst into the current space")
    }
}
