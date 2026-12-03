import AppKit
import SwiftUI
import XCTest
@testable import ReArc

/// Darni's own menu (`DarniMenu/`): where the keys move the highlight, what
/// a choice does, how the panel takes its keys, where it opens, what opens
/// it, and what VoiceOver is given. Nothing is ever on screen
/// (`DarniMenuTesting`).
@MainActor
final class DarniMenuTests: XCTestCase {

    private var picked: [String] = []

    /// Copy, Paste (off), a line, Rename, Close (off), a line, Delete.
    private func items() -> [DarniMenuItem] {
        func item(_ title: String, on: Bool = true) -> DarniMenuItem {
            DarniMenuItem(title, isEnabled: on) { [weak self] in self?.picked.append(title) }
        }
        return [item("Copy"), item("Paste", on: false), .separator, item("Rename"), item("Close", on: false), .separator, item("Delete")]
    }

    private func state(highlighted: Int? = nil) -> DarniMenuState {
        DarniMenuState(label: "Test menu", items: items(), highlighted: highlighted)
    }

    // MARK: The highlight

    func testTheArrowsStepOverRowsThatAreOffAndTheLinesBetweenGroups() {
        let items = items()
        XCTAssertEqual(DarniMenuNavigation.step(from: nil, by: 1, in: items), 0, "↓ with no highlight: the first row")
        XCTAssertEqual(DarniMenuNavigation.step(from: nil, by: -1, in: items), 6, "↑ with no highlight: the last row")
        XCTAssertEqual(DarniMenuNavigation.step(from: 0, by: 1, in: items), 3, "over Paste (off) and the line")
        XCTAssertEqual(DarniMenuNavigation.step(from: 3, by: 1, in: items), 6, "over Close (off) and the line")
        XCTAssertEqual(DarniMenuNavigation.step(from: 6, by: 1, in: items), 6, "the last row: it stays")
        XCTAssertEqual(DarniMenuNavigation.step(from: 6, by: -1, in: items), 3)
        XCTAssertEqual(DarniMenuNavigation.step(from: 3, by: -1, in: items), 0)
        XCTAssertEqual(DarniMenuNavigation.step(from: 0, by: -1, in: items), 0, "the first row: it stays")
        XCTAssertEqual(DarniMenuNavigation.first(in: items), 0)
        XCTAssertEqual(DarniMenuNavigation.last(in: items), 6)
    }

    func testAMenuWithNothingToChooseHasNoHighlight() {
        let off = [DarniMenuItem("One", isEnabled: false) {}, .separator, DarniMenuItem("Two", isEnabled: false) {}]
        XCTAssertNil(DarniMenuNavigation.step(from: nil, by: 1, in: off))
        XCTAssertNil(DarniMenuNavigation.step(from: 0, by: 1, in: off))
        XCTAssertNil(DarniMenuNavigation.first(in: off))
        XCTAssertNil(DarniMenuNavigation.step(from: nil, by: 1, in: []))
        XCTAssertNil(DarniMenuState(label: "", items: off, highlighted: 0).highlighted, "a row that is off is never the start")
    }

    func testALetterGoesToTheNextRowThatStartsWithIt() {
        let items = items()
        XCTAssertEqual(DarniMenuNavigation.match("c", after: nil, in: items), 0, "Copy; Close is off")
        XCTAssertEqual(DarniMenuNavigation.match("C", after: 0, in: items), 0, "round the menu, back to Copy")
        XCTAssertEqual(DarniMenuNavigation.match("d", after: 0, in: items), 6)
        XCTAssertEqual(DarniMenuNavigation.match("r", after: 6, in: items), 3, "it wraps")
        XCTAssertNil(DarniMenuNavigation.match("p", after: nil, in: items), "Paste is off")
        XCTAssertNil(DarniMenuNavigation.match("z", after: nil, in: items))
    }

    // MARK: The keys

    func testWhatEachKeyMeans() {
        func key(_ code: UInt16, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) -> DarniMenuKey? {
            DarniMenuKey(keyCode: code, characters: characters, modifiers: modifiers)
        }
        XCTAssertEqual(key(126), .up)
        XCTAssertEqual(key(125), .down)
        XCTAssertEqual(key(126, "", [.function, .numericPad]), .up, "an arrow key's own flags do not change it")
        XCTAssertEqual(key(126, "", .command), .first)
        XCTAssertEqual(key(125, "", .option), .last)
        XCTAssertEqual(key(115), .first, "Home")
        XCTAssertEqual(key(119), .last, "End")
        XCTAssertEqual(key(36, "\r"), .pick, "Return")
        XCTAssertEqual(key(76, "\u{3}"), .pick, "Enter")
        XCTAssertEqual(key(49, " "), .pick, "Space")
        XCTAssertEqual(key(53, "\u{1B}"), .close, "Escape")
        XCTAssertEqual(key(47, ".", .command), .close, "⌘.")
        XCTAssertEqual(key(35, "p"), .type("p"))
        XCTAssertEqual(key(35, "p", .shift), .type("p"))
        XCTAssertNil(key(35, "p", .command), "a shortcut is not a letter")
        XCTAssertNil(key(48, "\t"), "Tab")
    }

    func testTheKeysMoveChooseAndClose() {
        let menu = state()
        var closes = 0
        menu.onClose = { closes += 1 }
        XCTAssertNil(menu.highlighted, "the pointer's menu starts with no highlight")
        menu.handle(.pick)
        XCTAssertFalse(menu.isClosed, "Return with no highlight chooses nothing")
        menu.handle(.down)
        XCTAssertEqual(menu.highlighted, 0)
        menu.handle(.down)
        XCTAssertEqual(menu.highlighted, 3)
        menu.handle(.last)
        XCTAssertEqual(menu.highlighted, 6)
        menu.handle(.first)
        XCTAssertEqual(menu.highlighted, 0)
        menu.handle(.type("r"))
        XCTAssertEqual(menu.highlighted, 3)
        menu.handle(.type("z"))
        XCTAssertEqual(menu.highlighted, 3, "a letter no row starts with leaves the highlight")
        menu.handle(.up)
        XCTAssertEqual(menu.highlighted, 0)
        XCTAssertEqual(picked, [])
        menu.handle(.pick)
        XCTAssertEqual(picked, ["Copy"])
        XCTAssertTrue(menu.isClosed)
        XCTAssertEqual(closes, 1)
        menu.handle(.pick)
        menu.close()
        XCTAssertEqual(picked, ["Copy"], "a closed menu chooses nothing more")
        XCTAssertEqual(closes, 1, "and closes once")
    }

    func testAChoiceClosesTheMenuBeforeItsCommandRuns() {
        var order: [String] = []
        let menu = DarniMenuState(label: "", items: [DarniMenuItem("Go") { order.append("command") }])
        menu.onClose = { order.append("closed") }
        menu.pick(0)
        XCTAssertEqual(order, ["closed", "command"])
    }

    func testARowThatIsOffCannotBeChosenAndEscapeChoosesNothing() {
        let menu = state()
        menu.pick(1)
        menu.pick(2)
        menu.pick(99)
        XCTAssertEqual(picked, [])
        XCTAssertFalse(menu.isClosed, "the menu stays open on a row that is off")
        menu.handle(.down)
        menu.handle(.close)
        XCTAssertTrue(menu.isClosed)
        XCTAssertEqual(picked, [], "Escape closes and runs nothing")
    }

    func testThePointerAndTheKeysShareOneHighlight() {
        let menu = state()
        menu.hover(3, inside: true)
        XCTAssertEqual(menu.highlighted, 3)
        menu.handle(.down)
        XCTAssertEqual(menu.highlighted, 6, "the keys go on from the pointer's row")
        menu.hover(1, inside: true)
        XCTAssertNil(menu.highlighted, "a row that is off takes no highlight")
        menu.hover(0, inside: true)
        menu.hover(3, inside: false)
        XCTAssertEqual(menu.highlighted, 0, "leaving another row changes nothing")
        menu.hover(0, inside: false)
        XCTAssertNil(menu.highlighted)
    }

    // MARK: The panel

    func testThePanelNeverTakesTheKeyboardFromDarnisWindow() {
        let panel = DarniMenuPanel(state: state())
        XCTAssertFalse(panel.canBecomeKey, "Darni's window keeps the keyboard, as under a stock menu: the page in it gets no blur")
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "opening a menu never activates Darni")
        panel.makeKey()
        XCTAssertFalse(panel.isKeyWindow, "asked to, it still does not")
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertFalse(panel.isVisible, "made, not shown")
        XCTAssertEqual(panel.title, "Test menu")
        // Five rows, two lines, the panel's padding; at least the least width.
        XCTAssertEqual(panel.frame.height, 5 * DarniMenuMetrics.rowHeight + 2 * DarniMenuMetrics.padding + 2 * 9, accuracy: 2)
        XCTAssertGreaterThanOrEqual(panel.frame.width, DarniMenuMetrics.minWidth)
        XCTAssertLessThanOrEqual(panel.frame.width, DarniMenuMetrics.maxWidth)
        let wide = DarniMenuPanel(state: state(), minWidth: 300)
        XCTAssertEqual(wide.frame.width, 300, accuracy: 1, "a pop-up's menu is as wide as its button")
    }

    func testKeyEventsSentToThePanelMoveChooseAndClose() {
        let menu = state()
        let panel = DarniMenuPanel(state: menu)
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.down, in: panel))
        XCTAssertEqual(menu.highlighted, 0)
        panel.sendEvent(T.key(T.down, in: panel))
        XCTAssertEqual(menu.highlighted, 3)
        panel.sendEvent(T.key(T.up, in: panel))
        XCTAssertEqual(menu.highlighted, 0)
        panel.sendEvent(T.key(2, "d", in: panel))
        XCTAssertEqual(menu.highlighted, 6, "a letter")
        panel.sendEvent(T.key(48, "\t", in: panel))
        XCTAssertEqual(menu.highlighted, 6, "Tab does nothing")
        XCTAssertFalse(menu.isClosed)
        panel.sendEvent(T.key(T.returnKey, "\r", in: panel))
        XCTAssertEqual(picked, ["Delete"])
        XCTAssertTrue(menu.isClosed)
    }

    func testEscapeAndAnyShortcutCloseThePanelsMenuAndGoNoFurther() {
        typealias T = DarniMenuTesting
        var menu = state()
        var panel = DarniMenuPanel(state: menu)
        panel.sendEvent(T.key(T.escape, "\u{1B}", in: panel))
        XCTAssertTrue(menu.isClosed)

        menu = state()
        panel = DarniMenuPanel(state: menu)
        panel.cancelOperation(nil)
        XCTAssertTrue(menu.isClosed, "AppKit's cancel")

        menu = state()
        panel = DarniMenuPanel(state: menu)
        XCTAssertTrue(panel.performKeyEquivalent(with: T.key(17, "t", modifiers: .command, in: panel)), "⌘T is not passed on")
        XCTAssertTrue(menu.isClosed, "a shortcut closes the menu")
        XCTAssertEqual(picked, [])

        // A key equivalent that is a menu key is handled once, as that key.
        menu = state(highlighted: 0)
        panel = DarniMenuPanel(state: menu)
        XCTAssertTrue(panel.performKeyEquivalent(with: T.key(T.returnKey, "\r", in: panel)))
        XCTAssertEqual(picked, ["Copy"])
    }

    // MARK: Where it opens

    func testAMenuOpensDownAndToTheTrailingSideOfThePointer() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 200, height: 150)
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .point(NSPoint(x: 300, y: 500)), screen: screen),
                       NSRect(x: 300, y: 350, width: 200, height: 150), "its top leading corner is at the pointer")
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .point(NSPoint(x: 300, y: 100)), screen: screen),
                       NSRect(x: 300, y: 100, width: 200, height: 150), "no room below: it opens up")
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .point(NSPoint(x: 1400, y: 500)), screen: screen),
                       NSRect(x: 1200, y: 350, width: 200, height: 150), "no room to the trailing side: it opens to the leading side")
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .point(NSPoint(x: 100, y: 500)), screen: nil),
                       NSRect(x: 100, y: 350, width: 200, height: 150), "a window on no screen: where the anchor puts it")
    }

    func testAPopUpsMenuOpensUnderItsButton() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 200, height: 150)
        let gap = DarniMenuMetrics.gap
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .below(NSRect(x: 400, y: 600, width: 150, height: 24)), screen: screen),
                       NSRect(x: 400, y: 600 - gap - 150, width: 200, height: 150))
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .below(NSRect(x: 400, y: 60, width: 150, height: 24)), screen: screen),
                       NSRect(x: 400, y: 84 + gap, width: 200, height: 150), "no room below: above the button")
        XCTAssertEqual(DarniMenuLayout.frame(size: size, anchor: .below(NSRect(x: 1300, y: 600, width: 120, height: 24)), screen: screen),
                       NSRect(x: 1220, y: 600 - gap - 150, width: 200, height: 150), "trailing edges in line at the screen's edge")
    }

    func testAMenuNeverLeavesItsScreen() {
        let screen = NSRect(x: 100, y: 50, width: 800, height: 600)
        for anchor in [DarniMenuAnchor.point(NSPoint(x: -500, y: 5000)), .point(NSPoint(x: 5000, y: -500)),
                       .below(NSRect(x: 2000, y: 2000, width: 80, height: 24)), .below(NSRect(x: -900, y: -900, width: 80, height: 24))] {
            let frame = DarniMenuLayout.frame(size: NSSize(width: 220, height: 180), anchor: anchor, screen: screen)
            XCTAssertTrue(screen.contains(frame), "\(anchor): \(frame)")
        }
        // Taller than the screen: its top stays on it.
        let tall = DarniMenuLayout.frame(size: NSSize(width: 220, height: 900), anchor: .point(NSPoint(x: 300, y: 300)), screen: screen)
        XCTAssertEqual(tall.maxY, screen.maxY)
    }

    // MARK: What opens it

    private struct Card: View {
        let items: () -> [DarniMenuItem]
        var body: some View {
            Text("Card")
                .frame(width: 200, height: 40)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("The card")
                .darniMenu("Card menu", items: items)
        }
    }

    private func mountedCard() throws -> (NSView, DarniMenuHostView) {
        let host = DarniMenuTesting.mount(Card(items: { [unowned self] in self.items() }).frame(width: 240, height: 80),
                                          size: NSSize(width: 240, height: 80), test: self)
        return (host, try XCTUnwrap(DarniMenuTesting.menuHosts(in: host).first, "the card has its menu's view over it"))
    }

    func testARightClickOpensTheMenuAtThePointerWithNoHighlight() throws {
        let (host, area) = try mountedCard()
        let window = try XCTUnwrap(host.window)
        XCTAssertNil(DarniMenuPresenter.shared.state)
        area.rightMouseDown(with: DarniMenuTesting.click(.rightMouseDown, at: NSPoint(x: 60, y: 40), in: window))
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(menu.label, "Card menu")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Copy", "Paste", "—", "Rename", "Close", "—", "Delete"])
        XCTAssertNil(menu.highlighted)
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        let pointer = window.convertPoint(toScreen: NSPoint(x: 60, y: 40))
        XCTAssertEqual(panel.frame.minX, pointer.x, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, pointer.y, accuracy: 0.5, "the menu's top leading corner is at the pointer")
        XCTAssertFalse(panel.isVisible, "its window is not on screen, so neither is the menu")
        XCTAssertNil(area.menu(for: DarniMenuTesting.click(.rightMouseDown, at: .zero, in: window)), "never a stock menu")
    }

    func testAClickWithControlHeldOpensItAndNoOtherEventIsTheMenus() throws {
        let (host, area) = try mountedCard()
        let window = try XCTUnwrap(host.window)
        XCTAssertNil(area.hitTest(NSPoint(x: 10, y: 10)), "with no menu click under way the card's own views get the event")
        XCTAssertTrue(DarniContextMenuView.asksForMenu(DarniMenuTesting.click(.rightMouseDown, at: .zero, in: window)))
        XCTAssertTrue(DarniContextMenuView.asksForMenu(DarniMenuTesting.click(.leftMouseDown, at: .zero, modifiers: .control, in: window)))
        XCTAssertFalse(DarniContextMenuView.asksForMenu(DarniMenuTesting.click(.leftMouseDown, at: .zero, in: window)))
        area.mouseDown(with: DarniMenuTesting.click(.leftMouseDown, at: NSPoint(x: 20, y: 20), modifiers: .control, in: window))
        XCTAssertNotNil(DarniMenuPresenter.shared.state)
    }

    func testTheKeyboardOpensTheMenuOnItsFirstRowAndWorksItToAChoice() throws {
        let (_, area) = try mountedCard()
        area.openFromKeyboard()
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        XCTAssertEqual(menu.highlighted, 0, "the keyboard's menu starts on its first row")
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.down, in: panel))
        panel.sendEvent(T.key(T.returnKey, "\r", in: panel))
        XCTAssertEqual(picked, ["Rename"])
        XCTAssertNil(DarniMenuPresenter.shared.state, "the choice closed the menu")
        XCTAssertNil(DarniMenuPresenter.shared.panel)

        area.openFromKeyboard()
        let again = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        again.sendEvent(T.key(T.escape, "\u{1B}", in: again))
        XCTAssertNil(DarniMenuPresenter.shared.state, "Escape closed it")
        XCTAssertEqual(picked, ["Rename"])
    }

    func testVoiceOversShowMenuOpensTheMenuOfTheCard() throws {
        let (host, _) = try mountedCard()
        let card = try XCTUnwrap(AccessibilityTree.element(labelled: "The card", in: host, maxDepth: 24))
        XCTAssertTrue((card.accessibilityPerformShowMenu?() as Bool?) ?? false, "the card takes Show Menu")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(menu.label, "Card menu")
        XCTAssertEqual(menu.highlighted, 0)
    }

    func testOneMenuAtATimeAndAnEmptyOneIsNotShown() throws {
        let (_, area) = try mountedCard()
        area.openFromKeyboard()
        let first = try XCTUnwrap(DarniMenuPresenter.shared.state)
        area.openFromKeyboard()
        let second = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertTrue(first.isClosed, "opening another menu closes the one that was open")
        XCTAssertFalse(second.isClosed)
        XCTAssertFalse(first === second)
        XCTAssertNil(DarniMenuPresenter.shared.show([.separator], label: "", anchor: .point(.zero), from: area))
        XCTAssertNil(DarniMenuPresenter.shared.state, "and a menu with nothing in it is not shown")
        XCTAssertTrue(second.isClosed)
        XCTAssertNil(DarniMenuPresenter.shared.show(items(), label: "", anchor: .point(.zero), from: NSView()), "a view in no window has no menu")
    }

    // MARK: The keyboard and the pointer while a menu is open

    /// The fault this pins: opening a menu made its panel the key window, so
    /// Darni's window lost the keyboard and the page in it got a `window`
    /// blur. Here the menu is brought up for real (`frontWindow`) and its
    /// loop is given the keys a person would press.
    ///
    /// What a test can see of "Darni's window stays the key window": the
    /// panel is at no moment the key window, no window is told it got or
    /// lost the keyboard, and the window under the menu is never told to
    /// give it up. (The test process is never the app in front, so no
    /// window of its own is the key window to begin with; the page's own
    /// log is the on-screen check.)
    func testDarnisWindowKeepsTheKeyboardWhileAMenuIsOpenAndTheMenuGetsItsKeys() throws {
        typealias T = DarniMenuTesting
        let window = T.frontWindow(test: self)
        let keyboard = T.EventLog()
        let center = NotificationCenter.default
        let watchers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { note in
                keyboard.notes.append("\(name.rawValue) \(type(of: note.object as AnyObject))")
            }
        }
        defer { watchers.forEach(center.removeObserver) }
        let presenter = DarniMenuPresenter.shared
        let content = try XCTUnwrap(window.contentView)

        let menu = try XCTUnwrap(presenter.show(items(), label: "Test menu", anchor: .point(window.frame.origin), from: content))
        let panel = try XCTUnwrap(presenter.panel)
        XCTAssertTrue(panel.isVisible, "the menu is up")
        XCTAssertTrue(window.childWindows?.contains(panel) ?? false)
        func checkKeyboard(_ moment: String) {
            XCTAssertFalse(panel.isKeyWindow, "the panel is not the key window (\(moment))")
            XCTAssertFalse(panel.canBecomeKey, moment)
            XCTAssertFalse(NSApp.keyWindow === panel, moment)
            XCTAssertEqual(keyboard.notes, [], "no window got or lost the keyboard (\(moment))")
            XCTAssertEqual(window.keyboardCalls, [], "Darni's window was not told to give the keyboard up, or to take it back (\(moment))")
        }
        checkKeyboard("open")
        // AppKit puts a child window at its parent's level as it is added (0 here); the menu is above every tooltip all the same.
        XCTAssertEqual(window.level, .normal)
        XCTAssertEqual(panel.level, DarniMenuPanel.menuLevel, "shown over its window, the menu still has its own level")

        let keys = T.EventScript()
        keys.send(T.key(T.down, in: window)) { XCTAssertEqual(menu.highlighted, 0, "↓") }
        keys.send(T.key(T.down, in: window)) { XCTAssertEqual(menu.highlighted, 3) }
        keys.send(T.key(T.up, in: window)) { XCTAssertEqual(menu.highlighted, 0, "↑") }
        keys.send(T.key(2, "d", in: window)) { XCTAssertEqual(menu.highlighted, 6, "a letter") }
        keys.send(T.key(48, "\t", in: window)) { XCTAssertEqual(menu.highlighted, 6, "Tab does nothing, and goes nowhere") }
        keys.send(T.key(2, "d", type: .keyUp, in: window))
        keys.send(T.key(55, type: .flagsChanged, modifiers: .command, in: window)) {
            XCTAssertFalse(menu.isClosed)
            checkKeyboard("after the keys")
        }
        keys.send(T.key(T.returnKey, "\r", in: window))
        T.drive(keys)
        XCTAssertEqual(keys.left, 0, "the loop read every key")
        XCTAssertEqual(picked, ["Delete"], "Return chose the highlighted row")
        XCTAssertNil(presenter.state)
        XCTAssertFalse(panel.isVisible)
        checkKeyboard("closed")
        XCTAssertEqual(keys.passedOn, [], "no key left the menu's loop, pressed, released or a modifier: no window, monitor or page saw one")
        XCTAssertEqual(window.events, [])

        // Enter, Space, Escape, ⌘. and any other shortcut, each on a menu of its own, open on Rename.
        picked = []
        let ways: [(String, NSEvent, [String])] = [
            ("Enter", T.key(76, "\u{3}", in: window), ["Rename"]),
            ("Space", T.key(T.space, " ", in: window), ["Rename"]),
            ("Escape", T.key(T.escape, "\u{1B}", in: window), []),
            ("⌘.", T.key(47, ".", modifiers: .command, in: window), []),
            ("⌘T", T.key(17, "t", modifiers: .command, in: window), []),
        ]
        for (name, key, chosen) in ways {
            picked = []
            let menu = try XCTUnwrap(presenter.show(items(), label: "Test menu", anchor: .point(window.frame.origin), from: content, highlighted: 3))
            let script = T.EventScript()
            script.send(key)
            T.drive(script)
            XCTAssertTrue(menu.isClosed, "\(name) closes the menu")
            XCTAssertEqual(picked, chosen, name)
            XCTAssertEqual(script.passedOn, [], "\(name) is not passed on: no shortcut runs, and the page sees no key")
        }
        checkKeyboard("after every way to close")

        // What is not a key or a press is the app's as ever: the pointer moving, a scroll.
        let open = try XCTUnwrap(presenter.show(items(), label: "Test menu", anchor: .point(window.frame.origin), from: content))
        let rest = T.EventScript()
        rest.send(T.click(.mouseMoved, at: NSPoint(x: 10, y: 10), in: window)) { XCTAssertFalse(open.isClosed) }
        rest.send(T.key(T.escape, "\u{1B}", in: window))
        T.drive(rest)
        XCTAssertEqual(rest.passedOn, [.mouseMoved])
        XCTAssertTrue(open.isClosed)

        // With no menu open a key is none of the presenter's business.
        XCTAssertFalse(presenter.takes(T.key(T.down, in: window)))
    }

    /// The fault this pins: a click off the menu closed it and went on to
    /// what was under the pointer (a page's button got mousedown, mouseup
    /// and click; a tab row switched; another pop-up opened). A stock menu
    /// takes that click.
    func testAClickOffTheMenuOnlyClosesItAndNothingUnderItGetsTheClick() throws {
        typealias T = DarniMenuTesting
        let window = T.frontWindow(test: self)
        let presenter = DarniMenuPresenter.shared
        let content = try XCTUnwrap(window.contentView)
        let at = NSPoint(x: 150, y: 100)

        for (down, drag, up) in [(NSEvent.EventType.leftMouseDown, NSEvent.EventType.leftMouseDragged, NSEvent.EventType.leftMouseUp),
                                 (.rightMouseDown, .rightMouseDragged, .rightMouseUp)] {
            let menu = try XCTUnwrap(presenter.show(items(), label: "Test menu", anchor: .point(window.frame.origin), from: content))
            let panel = try XCTUnwrap(presenter.panel)
            let click = T.EventScript()
            // On the menu first: that press is the row's, and the menu stays.
            click.send(T.click(down, at: NSPoint(x: 5, y: 5), in: panel)) { XCTAssertFalse(menu.isClosed, "a press on the menu is the menu's") }
            click.send(T.click(up, at: NSPoint(x: 5, y: 5), in: panel)) { XCTAssertEqual(click.passedOn, [down, up]) }
            // Then off it, on the window under the menu.
            click.send(T.click(down, at: at, in: window)) {
                XCTAssertTrue(menu.isClosed, "the press closed the menu (\(down.rawValue))")
                XCTAssertNil(presenter.state)
            }
            click.send(T.click(drag, at: at, in: window))
            click.send(T.click(up, at: at, in: window))
            // The next click is an ordinary one: the loop has ended and does not read it.
            click.send(T.click(down, at: at, in: window))
            T.drive(click)
            XCTAssertEqual(click.passedOn, [down, up], "the window under the menu got no press, no drag and no release (\(down.rawValue))")
            XCTAssertEqual(click.left, 1, "the loop read on to the release of that click, and no further")
            XCTAssertFalse(presenter.takes(T.click(down, at: at, in: window)), "the click after it goes where it is aimed")
            XCTAssertFalse(presenter.takes(T.click(up, at: at, in: window)))
            XCTAssertNil(presenter.state, "and opens nothing")
            XCTAssertEqual(picked, [])
            XCTAssertEqual(window.events, [])
        }
    }

    func testWhichClicksAreTheMenusAndWhichCloseIt() throws {
        let (host, area) = try mountedCard()
        let window = try XCTUnwrap(host.window)
        let presenter = DarniMenuPresenter.shared
        let away = DarniMenuTesting.click(.leftMouseDown, at: NSPoint(x: 5, y: 5), in: window)
        XCTAssertFalse(presenter.takes(away), "no menu is open: the click is not the menu's business")

        area.openFromKeyboard()
        let panel = try XCTUnwrap(presenter.panel)
        XCTAssertFalse(presenter.takes(DarniMenuTesting.click(.leftMouseDown, at: NSPoint(x: 5, y: 5), in: panel)))
        XCTAssertNotNil(presenter.state, "a click on the menu is the menu's")
        // On the card the menu came from: a right-click there closes the menu and opens no second one.
        XCTAssertTrue(presenter.takes(DarniMenuTesting.click(.rightMouseDown, at: area.convert(NSPoint(x: 10, y: 10), to: nil), in: window)),
                      "it goes no further")
        XCTAssertNil(presenter.state)

        // A pop-up: a click on its own button closes the menu and does not press the button again; so does a click anywhere else.
        area.openBelow(items(), label: "Pop-up")
        XCTAssertNotNil(presenter.state)
        XCTAssertTrue(presenter.takes(DarniMenuTesting.click(.leftMouseDown, at: area.convert(NSPoint(x: 10, y: 10), to: nil), in: window)))
        XCTAssertNil(presenter.state)
        area.openBelow(items(), label: "Pop-up")
        XCTAssertTrue(presenter.takes(away))
        XCTAssertNil(presenter.state)
        XCTAssertEqual(picked, [])
    }

    func testTheRestOfTheClickThatClosedAMenuGoesNowhereAndNoOtherClickIsHeld() throws {
        typealias T = DarniMenuTesting
        let (host, area) = try mountedCard()
        let window = try XCTUnwrap(host.window)
        let presenter = DarniMenuPresenter.shared
        let up = T.click(.leftMouseUp, at: .zero, in: window)
        XCTAssertFalse(presenter.takes(up), "no menu was closed by a click: a release is not held")

        area.openFromKeyboard()
        XCTAssertTrue(presenter.takes(T.click(.leftMouseDown, at: .zero, in: window)))
        XCTAssertFalse(presenter.takes(T.click(.rightMouseUp, at: .zero, in: window)), "another button's release is its own")
        XCTAssertTrue(presenter.takes(T.click(.leftMouseDragged, at: .zero, in: window)), "the drag of the closing click")
        XCTAssertTrue(presenter.takes(up), "and its release")
        XCTAssertFalse(presenter.takes(up), "the click is over: the next release goes on")

        // A release that never comes: the next press ends the hold and goes on. So does the pointer
        // moving where it would drag with the button down.
        area.openFromKeyboard()
        XCTAssertTrue(presenter.takes(T.click(.leftMouseDown, at: .zero, in: window)))
        XCTAssertFalse(presenter.takes(T.click(.leftMouseDown, at: .zero, in: window)))
        XCTAssertFalse(presenter.takes(up))
        area.openFromKeyboard()
        XCTAssertTrue(presenter.takes(T.click(.leftMouseDown, at: .zero, in: window)))
        XCTAssertFalse(presenter.takes(T.click(.mouseMoved, at: .zero, in: window)))
        XCTAssertFalse(presenter.takes(up))

        // A choice is no closing click: nothing is held after it. Nor after a menu that opens over a held click.
        area.openFromKeyboard()
        try XCTUnwrap(presenter.state).pick(0)
        XCTAssertFalse(presenter.takes(up))
        area.openFromKeyboard()
        XCTAssertTrue(presenter.takes(T.click(.leftMouseDown, at: .zero, in: window)))
        area.openFromKeyboard()
        presenter.close()
        XCTAssertFalse(presenter.takes(up))
    }

    /// The loop on Darni's real event queue, as it runs in the app: it waits
    /// there like a stock menu's, the main queue goes on being served under
    /// it, and a menu closed by something that is no event ends it.
    func testTheLoopWaitsOnTheAppsQueueAndEndsWhenTheMenuIsClosedFromOutside() throws {
        typealias T = DarniMenuTesting
        let window = T.frontWindow(test: self)
        let presenter = DarniMenuPresenter.shared
        let log = T.EventLog()
        let menu = try XCTUnwrap(presenter.show(items(), label: "Test menu", anchor: .point(window.frame.origin), from: try XCTUnwrap(window.contentView)))
        presenter.nextEvent = DarniMenuPresenter.nextAppEvent
        presenter.passOn = { log.events.append($0.type) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated {
                log.notes.append("closed from outside")
                DarniMenuPresenter.shared.close()
            }
        }
        // Should the loop not end by itself, an event of no meaning ends its wait, and the test says so.
        let rescue = Timer(timeInterval: 4, repeats: false) { _ in
            MainActor.assumeIsolated {
                log.notes.append("rescued")
                DarniMenuPresenter.shared.close()
                if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                  context: nil, subtype: 1, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
            }
        }
        RunLoop.main.add(rescue, forMode: .common)
        let started = Date()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        rescue.invalidate()
        XCTAssertEqual(log.notes, ["closed from outside"], "a block on the main queue ran while the loop waited, and the loop ended with the menu")
        XCTAssertTrue(menu.isClosed)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.15, "the loop waited for the menu to close")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(log.events.filter { $0 == .keyDown || $0 == .leftMouseDown }, [])
    }

    // MARK: Tooltips

    /// The fault this pins: with the pointer resting on the media strip
    /// after the right-click, the strip's tooltip came up in front of the
    /// open menu.
    func testAnOpenMenuIsAboveEveryTooltipAndHasThePointerOverItsWholeFrame() {
        let panel = DarniMenuPanel(state: state())
        XCTAssertGreaterThan(panel.level.rawValue, Int(CGWindowLevelForKey(.helpWindow)), "a tooltip's window is never in front of the menu")
        XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.popUpMenu.rawValue)
        XCTAssertFalse(panel.ignoresMouseEvents, "the pointer over the menu is over nothing under it")
    }

    private struct HelpCard: View {
        let items: () -> [DarniMenuItem]
        var body: some View {
            VStack {
                Button("Inner") {}
                    .darniHelp("Inner tip")
                Button("Card") {}
                    .darniHelp("Card tip")
            }
            .darniMenu("Card menu", items: items)
        }
    }

    func testTheViewThatOpenedAMenuAndTheControlsInItShowNoTooltipWhileItIsOpen() throws {
        typealias T = DarniMenuTesting
        let host = T.mount(HelpCard(items: { [unowned self] in self.items() }).frame(width: 240, height: 80),
                           size: NSSize(width: 240, height: 80), test: self)
        let area = try XCTUnwrap(T.menuHosts(in: host).first)
        func tips() throws -> [String?] {
            T.settle(host)
            _ = host.accessibilityChildren()
            return [T.help(of: try XCTUnwrap(AccessibilityTree.element(labelled: "Card", in: host, maxDepth: 24))),
                    T.help(of: try XCTUnwrap(AccessibilityTree.element(labelled: "Inner", in: host, maxDepth: 24)))]
        }
        func none(_ tip: String?) -> Bool { (tip ?? "").isEmpty }
        XCTAssertFalse(DarniMenuPresenter.shared.isOpen)
        XCTAssertEqual(try tips(), ["Card tip", "Inner tip"], "with no menu open each has its tooltip")
        area.rightMouseDown(with: T.click(.rightMouseDown, at: NSPoint(x: 60, y: 40), in: try XCTUnwrap(host.window)))
        XCTAssertTrue(DarniMenuPresenter.shared.isOpen)
        XCTAssertTrue(try tips().allSatisfy(none), "the menu is open: neither has one")
        DarniMenuPresenter.shared.close()
        XCTAssertFalse(DarniMenuPresenter.shared.isOpen)
        XCTAssertEqual(try tips(), ["Card tip", "Inner tip"], "closed: they have them again")
    }

    func testTheCardsThatOpenAMenuUseTheTooltipThatAMenuTurnsOff() throws {
        for path in ["ReArc/Sidebar/MediaControlsStackView.swift", "ReArc/Sidebar/LivePlayerView.swift"] {
            let code = try DarniMenuTesting.code(path)
            XCTAssertNil(code.range(of: #"(?<![A-Za-z])\.help\("#, options: .regularExpression), "\(path): every tooltip in a card with a Darni menu is `darniHelp`")
            XCTAssertNotNil(code.range(of: ".darniHelp("), path)
        }
    }

    /// A row of the menu itself has no tooltip (it would be under the menu); what it would say is VoiceOver's hint.
    func testTheRowsFollowThePointerWhateverWindowHasTheKeyboard() throws {
        let menu = state()
        let host = DarniMenuTesting.mount(DarniMenuList(state: menu), size: NSSize(width: 260, height: 220), test: self)
        let rows = DarniMenuTesting.rowPointers(in: host)
        XCTAssertEqual(rows.count, 5, "one for each row; none for a line")
        let event = DarniMenuTesting.click(.mouseMoved, at: .zero, in: try XCTUnwrap(host.window))
        for row in rows {
            row.updateTrackingAreas()
            XCTAssertEqual(row.trackingAreas.count, 1)
            XCTAssertTrue(row.trackingAreas.allSatisfy { $0.options.contains(.activeAlways) }, "live in a window that is not the key window")
            XCTAssertNil(row.hitTest(.zero), "the click is the row's button's")
        }
        rows[2].mouseEntered(with: event)
        XCTAssertEqual(menu.highlighted, 3, "Rename, the third row")
        rows[1].mouseEntered(with: event)
        XCTAssertNil(menu.highlighted, "Paste is off: no highlight")
        rows[4].mouseEntered(with: event)
        XCTAssertEqual(menu.highlighted, 6)
        rows[4].mouseExited(with: event)
        XCTAssertNil(menu.highlighted, "the pointer left the menu")
        XCTAssertNil(try DarniMenuTesting.code("ReArc/DarniMenu/DarniMenuList.swift").range(of: #"\.help\("#, options: .regularExpression),
                     "a row has no tooltip")
    }

    // MARK: VoiceOver

    func testVoiceOverGetsTheMenusNameEveryRowsTitleAndAPress() throws {
        let menu = DarniMenuState(label: "Test menu", items: [
            DarniMenuItem("Copy") { [weak self] in self?.picked.append("Copy") },
            DarniMenuItem("Paste", isEnabled: false, help: "Nothing to paste") {},
            .separator,
            DarniMenuItem("Large", isChecked: true) {},
        ])
        let host = DarniMenuTesting.mount(DarniMenuList(state: menu), size: NSSize(width: 260, height: 160), test: self)
        XCTAssertNotNil(AccessibilityTree.element(labelled: "Test menu", in: host, maxDepth: 24), "the menu has its name")
        let copy = try XCTUnwrap(AccessibilityTree.element(labelled: "Copy", in: host, maxDepth: 24))
        let paste = try XCTUnwrap(AccessibilityTree.element(labelled: "Paste", in: host, maxDepth: 24))
        XCTAssertNotNil(AccessibilityTree.element(labelled: "Large", in: host, maxDepth: 24))
        XCTAssertEqual(copy.isAccessibilityEnabled?(), true)
        XCTAssertEqual(paste.isAccessibilityEnabled?(), false, "a row that is off is read as dimmed")
        XCTAssertEqual(paste.accessibilityHelp?(), "Nothing to paste", "and says why")
        XCTAssertTrue((copy.accessibilityPerformPress?() as Bool?) ?? false)
        DarniMenuTesting.settle(host)
        XCTAssertEqual(picked, ["Copy"])
        XCTAssertTrue(menu.isClosed)
    }

    // MARK: The look

    /// The menu in light and dark: the highlight is the + menu's grey chip
    /// (never the accent colour of a stock menu), a row that is off is
    /// dimmed, and the panel is Darni's own surface with rounded corners.
    func testTheMenuIsDrawnAsDarnisOwnInLightAndDark() throws {
        for dark in [false, true] {
            let menu = DarniMenuState(label: "Test menu", items: [
                DarniMenuItem("Back to Tab") {}, DarniMenuItem("Pause") {}, DarniMenuItem("Next Track", isEnabled: false) {},
                .separator, DarniMenuItem("Close Mini Player") {},
            ], highlighted: 1)
            let rep = try DarniMenuTesting.picture(of: menu, dark: dark)
            try DarniMenuTesting.keep(rep, "component-\(dark ? "dark" : "light")")
            // The picture is the panel with 20 pt of backdrop round it.
            let inset: CGFloat = 20 + DarniMenuMetrics.padding
            let plainRow = try XCTUnwrap(DarniMenuTesting.color(rep, at: NSPoint(x: inset + 4, y: inset + DarniMenuMetrics.rowHeight / 2)))
            let chip = try XCTUnwrap(DarniMenuTesting.color(rep, at: NSPoint(x: inset + 4, y: inset + DarniMenuMetrics.rowHeight * 1.5)))
            let backdrop = try XCTUnwrap(DarniMenuTesting.color(rep, at: NSPoint(x: 3, y: 3)))
            let corner = try XCTUnwrap(DarniMenuTesting.color(rep, at: NSPoint(x: 21, y: 21)))
            func luma(_ color: NSColor) -> CGFloat { 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent }
            func spread(_ color: NSColor) -> CGFloat {
                max(color.redComponent, color.greenComponent, color.blueComponent) - min(color.redComponent, color.greenComponent, color.blueComponent)
            }
            XCTAssertNotEqual(luma(plainRow), luma(backdrop), accuracy: 0.02, "the panel has its own surface (\(dark))")
            if dark {
                XCTAssertLessThan(luma(plainRow), 0.3, "a dark panel in a dark window")
                XCTAssertGreaterThan(luma(chip), luma(plainRow) + 0.02, "the highlight is lighter than the panel")
            } else {
                XCTAssertGreaterThan(luma(plainRow), 0.9, "a near white panel in a light window")
                XCTAssertLessThan(luma(chip), luma(plainRow) - 0.02, "the highlight is darker than the panel")
            }
            XCTAssertLessThan(spread(chip), 0.06, "the highlight is grey, never a stock menu's accent colour (\(dark))")
            XCTAssertEqual(luma(corner), luma(backdrop), accuracy: 0.02, "rounded corners: the backdrop shows at the panel's corner (\(dark))")
        }
    }

    /// A menu of choices: the check mark's column, and images and shortcuts where rows have them.
    func testChecksImagesAndShortcutsAreDrawn() throws {
        let menu = DarniMenuState(label: "Choices", items: [
            DarniMenuItem("Picture in Picture", isChecked: true) {},
            DarniMenuItem("In the sidebar (not available yet)", isEnabled: false) {},
            DarniMenuItem("Controls only") {},
        ], highlighted: 0)
        XCTAssertTrue(menu.showsChecks)
        XCTAssertFalse(menu.showsImages)
        let commands = DarniMenuState(label: "Commands", items: [
            DarniMenuItem("New Tab", systemImage: "plus", shortcut: "⌘T") {},
            DarniMenuItem("New Folder", systemImage: "folder") {},
        ])
        XCTAssertFalse(commands.showsChecks)
        XCTAssertTrue(commands.showsImages)
        for dark in [false, true] {
            try DarniMenuTesting.keep(try DarniMenuTesting.picture(of: menu, dark: dark), "component-choices-\(dark ? "dark" : "light")")
            try DarniMenuTesting.keep(try DarniMenuTesting.picture(of: commands, dark: dark), "component-commands-\(dark ? "dark" : "light")")
        }
        // The check mark is ink in its column on the checked row, and nothing on the others.
        let rep = try DarniMenuTesting.picture(of: menu, dark: false)
        let inset: CGFloat = 20 + DarniMenuMetrics.padding
        func darkest(row: Int) throws -> CGFloat {
            var least: CGFloat = 1
            let y = inset + DarniMenuMetrics.rowHeight * (CGFloat(row) + 0.5)
            for dx in stride(from: CGFloat(0), through: 12, by: 0.5) {
                for dy in stride(from: CGFloat(-5), through: 5, by: 0.5) {
                    let color = try XCTUnwrap(DarniMenuTesting.color(rep, at: NSPoint(x: inset + DarniMenuMetrics.rowInset + dx, y: y + dy)))
                    least = min(least, color.redComponent)
                }
            }
            return least
        }
        XCTAssertLessThan(try darkest(row: 0), 0.5, "the choice in effect has its check mark")
        XCTAssertGreaterThan(try darkest(row: 2), 0.8, "another choice has none")
    }
}
