import AppKit
import SwiftUI

/// A Darni menu's window: a borderless panel over the window it came from.
/// It takes the keyboard while it is open, as a menu does, without making
/// Darni the active app or its window the main one: ↑ ↓ move, Return, Enter
/// and Space choose, Esc and ⌘. close, a letter goes to its row. No key
/// reaches the window under it. The shell's own key routing leaves a
/// panel's keys alone (`ShortcutRouter`, `ShellKeyMonitor`).
final class DarniMenuPanel: NSPanel {
    let state: DarniMenuState

    init(state: DarniMenuState, minWidth: CGFloat = DarniMenuMetrics.minWidth) {
        self.state = state
        super.init(contentRect: NSRect(x: 0, y: 0, width: minWidth, height: DarniMenuMetrics.rowHeight),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .popUpMenu
        animationBehavior = .none
        title = state.label
        let host = NSHostingView(rootView: DarniMenuList(state: state, minWidth: minWidth))
        // The rows' own size, read before the view is the window's: the menu never changes size while open.
        let size = host.fittingSize
        host.sizingOptions = []
        contentView = host
        setContentSize(size)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// `DarniMenuLayout` places it; AppKit does not move it again.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            handleKey(event)
        } else {
            super.sendEvent(event)
        }
    }

    /// A shortcut pressed over an open menu is the menu's too.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKey(event)
        return true
    }

    override func cancelOperation(_ sender: Any?) { state.close() }

    /// A key the menu knows moves, chooses or closes. Any other shortcut
    /// closes the menu and goes no further; any other key does nothing.
    func handleKey(_ event: NSEvent) {
        if let key = DarniMenuKey(event) {
            state.handle(key)
        } else if event.modifierFlags.contains(.command) {
            state.close()
        }
    }
}

/// Shows one Darni menu at a time and closes it: on a choice, Esc, a click
/// anywhere else, another window taking the keyboard, Darni going to the
/// background, or its window closing or changing size.
@MainActor
final class DarniMenuPresenter {
    static let shared = DarniMenuPresenter()

    /// The open menu's panel.
    private(set) var panel: DarniMenuPanel?
    private weak var parent: NSWindow?
    private var parentWasKey = false
    /// A pop-up's own button: a click on it while its menu is open closes the menu and does no more.
    private weak var button: NSView?
    private var mouseMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// The open menu.
    var state: DarniMenuState? { panel?.state }

    /// Opens a menu of `items` for `view`, at `anchor` (screen coordinates).
    /// `highlighted` is the row the keyboard starts on: a pop-up's choice in
    /// effect, the first row of a menu the keyboard opened, none for the
    /// pointer's. A menu with nothing to choose is not shown. The panel goes
    /// on screen only over a window that is on screen. `isButton`: `view` is
    /// the button the menu hangs from (`mouseDown`).
    @discardableResult
    func show(_ items: [DarniMenuItem], label: String, anchor: DarniMenuAnchor, from view: NSView,
              minWidth: CGFloat = DarniMenuMetrics.minWidth, highlighted: Int? = nil, isButton: Bool = false) -> DarniMenuState? {
        close()
        guard let window = view.window, items.contains(where: { !$0.isSeparator }) else { return nil }
        var width = minWidth
        if case .below(let control) = anchor { width = max(width, control.width) }
        let state = DarniMenuState(label: label, items: items, highlighted: highlighted)
        let panel = DarniMenuPanel(state: state, minWidth: width)
        // The window's look, or the view's own where a space or a private window sets one.
        panel.appearance = view.effectiveAppearance
        panel.setFrame(DarniMenuLayout.frame(size: panel.frame.size, anchor: anchor, screen: window.screen?.visibleFrame), display: false)
        state.onClose = { [weak self, weak panel] in
            if let panel { self?.dismiss(panel) }
        }
        self.panel = panel
        parent = window
        button = isButton ? view : nil
        guard window.isVisible else { return state }
        parentWasKey = window.isKeyWindow
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        watch(panel, over: window)
        return state
    }

    func close() { panel?.state.close() }

    /// A mouse button went down while a menu is open. On the menu it is the
    /// menu's. Anywhere else it closes the menu and goes where it was going:
    /// a click on another control works at once, and a right-click on
    /// another card opens that card's menu. The one click that goes no
    /// further is on a pop-up's own button, which would open the menu again.
    func mouseDown(_ event: NSEvent) -> NSEvent? {
        guard let panel, event.window !== panel else { return event }
        let onButton = button.map { button in
            button.window != nil && event.window === button.window && button.bounds.contains(button.convert(event.locationInWindow, from: nil))
        } ?? false
        panel.state.close()
        return onButton ? nil : event
    }

    private func watch(_ panel: DarniMenuPanel, over window: NSWindow) {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            let goesOn = MainActor.assumeIsolated { self.mouseDown(event) != nil }
            return goesOn ? event : nil
        }
        let center = NotificationCenter.default
        let closes: [(Notification.Name, AnyObject?)] = [
            (NSWindow.didResignKeyNotification, panel),
            (NSApplication.didResignActiveNotification, nil),
            (NSWindow.willCloseNotification, window),
            (NSWindow.didResizeNotification, window),
        ]
        observers = closes.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { [weak self, weak panel] _ in
                MainActor.assumeIsolated {
                    // A window that is closing is not given the keyboard back.
                    if name == NSWindow.willCloseNotification { self?.parentWasKey = false }
                    panel?.state.close()
                }
            }
        }
    }

    private func dismiss(_ panel: DarniMenuPanel) {
        guard self.panel === panel else { return }
        self.panel = nil
        button = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        let hadKeyboard = panel.isKeyWindow
        let window = parent
        parent = nil
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
        // The keyboard goes back where it was before the command runs.
        if hadKeyboard, parentWasKey { window?.makeKey() }
    }
}

// MARK: - Where a menu comes from

/// The AppKit view of a control that opens a Darni menu: it knows where the
/// control is on screen. Over a card it also takes the click that asks for a
/// menu (a right-click, or a click with Control held) and no other event.
final class DarniMenuHostView: NSView {
    var label = ""
    var items: (() -> [DarniMenuItem])?
    var opensOnMenuClick = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        opensOnMenuClick && DarniContextMenuView.asksForMenu(NSApp.currentEvent) ? super.hitTest(point) : nil
    }

    override func rightMouseDown(with event: NSEvent) { openAtPointer(event) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { openAtPointer(event) } else { super.mouseDown(with: event) }
    }

    /// Never a stock menu.
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    /// The pointer asked: the menu's corner is at the pointer and no row is highlighted.
    func openAtPointer(_ event: NSEvent) {
        guard let window, let items else { return }
        DarniMenuPresenter.shared.show(items(), label: label, anchor: .point(window.convertPoint(toScreen: event.locationInWindow)), from: self)
    }

    /// The keyboard or VoiceOver asked: the menu opens on the card with its first row highlighted.
    func openFromKeyboard() {
        guard let items, let rect = screenRect else { return }
        let rows = items()
        DarniMenuPresenter.shared.show(rows, label: label, anchor: .point(NSPoint(x: rect.minX + 16, y: rect.midY)), from: self,
                                       highlighted: DarniMenuNavigation.first(in: rows))
    }

    /// A pop-up: the menu opens under the control, at least as wide, on the choice in effect.
    func openBelow(_ rows: [DarniMenuItem], label: String) {
        guard let rect = screenRect else { return }
        DarniMenuPresenter.shared.show(rows, label: label, anchor: .below(rect), from: self,
                                       highlighted: rows.firstIndex { $0.isChecked && $0.canPick }, isButton: true)
    }

    private var screenRect: NSRect? {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) }
    }
}

/// How a SwiftUI control reaches its `DarniMenuHostView`.
@MainActor
final class DarniMenuOpener {
    weak var view: DarniMenuHostView?
}

struct DarniMenuHost: NSViewRepresentable {
    let opener: DarniMenuOpener
    var label = ""
    var items: (() -> [DarniMenuItem])?
    var opensOnMenuClick = false

    func makeNSView(context: Context) -> DarniMenuHostView {
        let view = DarniMenuHostView()
        update(view)
        return view
    }

    func updateNSView(_ view: DarniMenuHostView, context: Context) { update(view) }

    private func update(_ view: DarniMenuHostView) {
        view.label = label
        view.items = items
        view.opensOnMenuClick = opensOnMenuClick
        opener.view = view
    }
}

extension View {
    /// A Darni menu for this view, in place of `contextMenu`. It opens on a
    /// right-click or a click with Control held, at the pointer; on
    /// VoiceOver's Show Menu (VO-⇧M); and on ⌃Return while the keyboard is on
    /// a control inside the view (macOS's Show Contextual Menu). `items` is
    /// read as the menu opens. Every other event goes to the view itself.
    /// Put it after the view's accessibility element and label, so Show Menu
    /// is that element's.
    func darniMenu(_ label: String, items: @escaping () -> [DarniMenuItem]) -> some View {
        modifier(DarniMenuModifier(label: label, items: items))
    }
}

private struct DarniMenuModifier: ViewModifier {
    let label: String
    let items: () -> [DarniMenuItem]
    @State private var opener = DarniMenuOpener()

    func body(content: Content) -> some View {
        content
            .accessibilityAction(.showMenu) { opener.view?.openFromKeyboard() }
            .overlay(DarniMenuHost(opener: opener, label: label, items: items, opensOnMenuClick: true).accessibilityHidden(true))
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard press.modifiers == .control else { return .ignored }
                opener.view?.openFromKeyboard()
                return .handled
            }
    }
}

// MARK: - A pop-up of choices

enum DarniPopUp {
    /// A pop-up's rows: every choice in its order, the one in effect checked,
    /// the ones that cannot be chosen now off.
    static func items<Value: Hashable>(_ options: [(value: Value, title: String)], selection: Value,
                                       unavailable: Set<Value> = [], choose: @escaping (Value) -> Void) -> [DarniMenuItem] {
        options.map { option in
            DarniMenuItem(option.title, isEnabled: !unavailable.contains(option.value), isChecked: option.value == selection) {
                choose(option.value)
            }
        }
    }
}

/// A button that opens a Darni menu of choices under itself, in place of a
/// stock pop-up button (`Menu` with a `Picker`). A click opens it; so do
/// Space, ↓ and ↑ while the keyboard is on the button, and VoiceOver's press
/// and Show Menu. VoiceOver reads `label` and the choice in effect as its value.
struct DarniPopUpButton<Value: Hashable, Content: View>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var unavailable: Set<Value> = []
    @ViewBuilder var content: () -> Content
    @State private var opener = DarniMenuOpener()

    var body: some View {
        Button(action: open) { content() }
            .buttonStyle(.plain)
            .background(DarniMenuHost(opener: opener).accessibilityHidden(true))
            .onKeyPress(.downArrow) { open(); return .handled }
            .onKeyPress(.upArrow) { open(); return .handled }
            .accessibilityLabel(label)
            .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
            .accessibilityAction(.showMenu, open)
    }

    private func open() {
        let selection = $selection
        opener.view?.openBelow(DarniPopUp.items(options, selection: selection.wrappedValue, unavailable: unavailable) {
            selection.wrappedValue = $0
        }, label: label)
    }
}
