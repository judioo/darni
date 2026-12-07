import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A Little Darni window in front has a page that takes the keyboard.
///
/// On screen, 2026-12-07 (Darni 2458): a Little Darni window opened for a link from another
/// app was the key window, its own window object stayed first responder, and typing reached
/// nothing until a click on the page. The same after "Open N more links?" was answered on a
/// Little Darni window whose page never had the keyboard.
///
/// Real windows, off every screen and never ordered in, with the real `LittleArcWindowView`
/// and real pages (WebKit's, kept in no profile, showing local files only). A window "becomes
/// key" by AppKit's own notification, posted here. No event is posted.
@MainActor
final class LittleDarniPageKeyboardTests: XCTestCase {

    /// Opens a real off-screen window for every Little Darni window asked for.
    private final class WindowPresenter: BrowserWindowPresenting {
        weak var model: BrowserViewModel?
        var front: FrontWindow?
        var windows: [LittleArcWindow.ID: NSWindow] = [:]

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
        func focusBrowserWindow(_ id: SidebarWindowID) { front = .browser(id) }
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
        let folder: URL
        var store: SidebarStore { model.store }

        func window(_ id: LittleArcWindow.ID) -> NSWindow? { presenter.windows[id] }

        /// The page view of a Little Darni window, once its engine was made.
        func page(_ id: LittleArcWindow.ID) -> WKWebView? {
            guard let record = store.littleArcWindow(withID: id) else { return nil }
            return (model.engineHost.existingLittleArcEngine(id, profileID: record.profileID) as? WKEngine)?.webView
        }

        func pageHasKeyboard(_ id: LittleArcWindow.ID) -> Bool {
            guard let page = page(id), let window = window(id) else { return false }
            return window.firstResponder === page
        }

        /// A local page: nothing here loads from a network.
        func link(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent("\(name).html")
            try Data("<!doctype html><title>\(name)</title><p>\(name)</p>".utf8).write(to: url)
            return url
        }
    }

    private let clock = Clock()

    /// Who has the keyboard in `window`, for a failure's words.
    private func keyboardOwner(of window: NSWindow?) -> String {
        guard let window, let responder = window.firstResponder else { return "nobody" }
        return responder === window ? "the window itself" : NSStringFromClass(type(of: responder))
    }

    /// A model whose links open in Little Darni, one browser window that is the key one, and
    /// the presenter that says it is in front.
    private func makeShop() throws -> Shop {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-little-keyboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { @MainActor in _ = try? FileManager.default.removeItem(at: folder) }
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-little-keyboard-\(UUID().uuidString)"))
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-little-keyboard-unload-\(UUID().uuidString)"))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in
            WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
        }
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
        let shop = Shop(model: model, presenter: presenter, browser: browser, folder: folder)
        becomeKey(browser, shop)
        presenter.front = .browser(id)
        return shop
    }

    /// AppKit's report that `window` is the key window now.
    private func becomeKey(_ window: NSWindow, _ shop: Shop) {
        shop.model.keyWindowProvider = { [weak window] in window }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// Long enough for every time the model would still ask the page.
    private func waitOutTheAsks() {
        let asked = Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval
        RunLoop.main.run(until: Date().addingTimeInterval(asked + 0.5))
    }

    /// One link from another app: its Little Darni window, with the page's view in it.
    private func openLink(_ shop: Shop, _ name: String = "link") throws -> (id: LittleArcWindow.ID, window: NSWindow) {
        let before = Set(shop.store.littleArcLiveWindows.map(\.id))
        shop.model.openExternalURL(try shop.link(name), at: Date())
        let id = try XCTUnwrap(shop.store.littleArcLiveWindows.map(\.id).first { !before.contains($0) }, "the link opened no Little Darni window")
        let window = try XCTUnwrap(shop.window(id))
        XCTAssertTrue(TestWait.until("the page's view is in the Little Darni window", timeout: 10) { shop.page(id)?.window === window })
        return (id, window)
    }

    private func all<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func card(in window: NSWindow?) -> DarniConfirmKeyView? {
        all(DarniConfirmKeyView.self, in: window?.contentView).first { !$0.isHold && $0.isAsked }
    }

    private func key(_ keyCode: UInt16, in window: NSWindow?) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }

    // MARK: The window in front

    /// The reported case: the link's window becomes the key window and nobody has the keyboard
    /// in it. Its page takes it.
    func testALinksLittleDarniWindowGivesItsPageTheKeyboardWhenItBecomesKey() throws {
        let shop = try makeShop()
        let (id, window) = try openLink(shop)
        XCTAssertFalse(shop.pageHasKeyboard(id), "nothing has asked yet: \(keyboardOwner(of: window)) has the keyboard")

        becomeKey(window, shop)
        XCTAssertTrue(TestWait.until("the page has the keyboard in its Little Darni window", timeout: 5) { shop.pageHasKeyboard(id) },
                      "\(keyboardOwner(of: window)) has the keyboard")
        XCTAssertEqual(shop.model.keyLittleArcID, id)
    }

    /// Asked before the page's view is in the window (the link's page is made a turn or more
    /// after its window): the page is asked again until it is there.
    func testThePageIsAskedAgainUntilItsViewIsInTheWindow() throws {
        let shop = try makeShop()
        shop.model.openExternalURL(try shop.link("late"), at: Date())
        let id = try XCTUnwrap(shop.store.littleArcLiveWindows.first?.id)
        let window = try XCTUnwrap(shop.window(id))
        // At once, in the call that opened the window.
        shop.model.littleDarniPageTakesKeyboardNobodyHas(id)
        XCTAssertFalse(shop.pageHasKeyboard(id))
        XCTAssertTrue(TestWait.until("the page has the keyboard in its Little Darni window", timeout: 5) { shop.pageHasKeyboard(id) },
                      "\(keyboardOwner(of: window)) has the keyboard")
    }

    /// Whoever has the keyboard keeps it: a field in the window is not robbed.
    func testAFieldThatHasTheKeyboardKeepsIt() throws {
        let shop = try makeShop()
        let (id, window) = try openLink(shop)
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 120, height: 22))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder)
        XCTAssertFalse(editor === window)

        becomeKey(window, shop)
        waitOutTheAsks()
        XCTAssertTrue(window.firstResponder === editor, "\(keyboardOwner(of: window)) has the keyboard, not the field")
        XCTAssertFalse(shop.pageHasKeyboard(id))
    }

    /// A window that never becomes the key one (a program opened it behind the others) is
    /// asked nothing: its page takes no keyboard.
    func testAWindowThatNeverBecomesKeyIsAskedNothing() throws {
        let shop = try makeShop()
        let (id, window) = try openLink(shop)
        waitOutTheAsks()
        XCTAssertFalse(shop.pageHasKeyboard(id), "\(keyboardOwner(of: window)) has the keyboard")
        XCTAssertNil(shop.model.littleDarniKeyboardAsks[id])
    }

    /// A closed window has no page to ask, and is forgotten.
    func testAClosedWindowIsForgotten() throws {
        let shop = try makeShop()
        let (id, window) = try openLink(shop)
        becomeKey(window, shop)
        XCTAssertNotNil(shop.model.littleDarniKeyboardAsks[id])
        shop.model.closeLittleArcWindow(id)
        XCTAssertNil(shop.model.littleDarniKeyboardAsks[id])
        waitOutTheAsks()
        XCTAssertNil(shop.model.littleDarniKeyboardAsks[id], "an ask on its way put the window back on record")
        // Asking for a window that is gone is nothing.
        shop.model.littleDarniPageTakesKeyboardNobodyHas(id)
        XCTAssertNil(shop.model.littleDarniKeyboardAsks[id])
    }

    // MARK: Under "Open N more links?"

    /// Seven links: the card on the fifth window keeps the keyboard while it is up, whatever
    /// the window reports, and after Don't Open the window's page has it. Before, the keyboard
    /// went back to the window itself (the page never had it).
    func testThePageTakesTheKeyboardOnlyAfterTheHeldLinksCardIsAnswered() throws {
        let shop = try makeShop()
        for index in 0 ..< 7 { shop.model.openExternalURL(try shop.link("burst-\(index)"), at: Date()) }
        let little = shop.store.littleArcLiveWindows.map(\.id)
        XCTAssertEqual(little.count, 5)
        XCTAssertEqual(shop.model.heldExternalLinks?.urls.count, 2)
        let id = try XCTUnwrap(little.last)
        let front = try XCTUnwrap(shop.window(id))

        becomeKey(front, shop)
        XCTAssertTrue(TestWait.until("the card has the keyboard in the Little Darni window in front", timeout: 5) {
            self.card(in: front)?.holdsKeyboard == true
        })
        XCTAssertTrue(TestWait.until("the page's view is in the window", timeout: 10) { shop.page(id)?.window === front })
        waitOutTheAsks()
        let card = try XCTUnwrap(self.card(in: front))
        XCTAssertTrue(card.holdsKeyboard, "the page took the keyboard from the card: \(keyboardOwner(of: front)) has it")
        XCTAssertFalse(shop.pageHasKeyboard(id))

        clock.now += DarniQuestions.confirmDelay + 0.01
        card.keyDown(with: key(36, in: front))
        XCTAssertNil(shop.model.heldExternalLinks, "Return is Don't Open")
        XCTAssertEqual(shop.store.littleArcLiveWindows.count, 5, "the held links did not open")
        XCTAssertTrue(TestWait.until("the page has the keyboard after the answer", timeout: 5) { shop.pageHasKeyboard(id) },
                      "\(keyboardOwner(of: front)) has the keyboard")
    }
}
