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

    func testThePanelTakesTheKeyboardAndIsNeverTheMainWindow() {
        let panel = DarniMenuPanel(state: state())
        XCTAssertTrue(panel.canBecomeKey, "the arrows, Return and Escape are its own")
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "opening a menu never activates Darni")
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

    func testAClickAwayClosesTheMenuAndGoesOnButNotOnAPopUpsOwnButton() throws {
        let (host, area) = try mountedCard()
        let window = try XCTUnwrap(host.window)
        let presenter = DarniMenuPresenter.shared
        let away = DarniMenuTesting.click(.leftMouseDown, at: NSPoint(x: 5, y: 5), in: window)
        XCTAssertTrue(presenter.mouseDown(away) === away, "no menu is open: the click is not the menu's business")

        // A right-click menu: a click anywhere closes it and goes where it was going.
        area.openFromKeyboard()
        let panel = try XCTUnwrap(presenter.panel)
        let onMenu = DarniMenuTesting.click(.leftMouseDown, at: NSPoint(x: 5, y: 5), in: panel)
        XCTAssertTrue(presenter.mouseDown(onMenu) === onMenu)
        XCTAssertNotNil(presenter.state, "a click on the menu is the menu's")
        let onCard = DarniMenuTesting.click(.rightMouseDown, at: area.convert(NSPoint(x: 10, y: 10), to: nil), in: window)
        XCTAssertTrue(presenter.mouseDown(onCard) === onCard, "the click goes on, so another right-click opens a menu at once")
        XCTAssertNil(presenter.state)

        // A pop-up: the click on its own button closes the menu and does not press the button again.
        area.openBelow(items(), label: "Pop-up")
        XCTAssertNotNil(presenter.state)
        let onButton = DarniMenuTesting.click(.leftMouseDown, at: area.convert(NSPoint(x: 10, y: 10), to: nil), in: window)
        XCTAssertNil(presenter.mouseDown(onButton), "the click that closes a pop-up's menu on its button goes no further")
        XCTAssertNil(presenter.state)
        area.openBelow(items(), label: "Pop-up")
        XCTAssertTrue(presenter.mouseDown(away) === away, "any other click goes on")
        XCTAssertNil(presenter.state)
        XCTAssertEqual(picked, [])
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
