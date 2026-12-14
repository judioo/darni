import AppKit
import SwiftUI

/// A Darni menu's window: a borderless panel over the window it came from.
/// It never takes the keyboard from Darni's window, as a stock menu never
/// does: that window stays the key window, so the page in it is told
/// nothing (no blur) while the menu is open. The menu's keys come to it
/// from `DarniMenuPresenter`, which reads Darni's events while a menu is
/// open and keeps the keys: ↑ ↓ move, Return, Enter and Space choose, Esc
/// and ⌘. close, a letter goes to its row, and no key reaches the window
/// under it.
///
/// The one time the panel is the key window is a menu opened while Darni is
/// in the background (a right-click on a window of an app that is not in
/// front). No window of Darni's has the keyboard then, so there is no page
/// to tell, and a panel that does not activate its app is the only way the
/// arrows can reach the menu (`takesKeyboard`).
final class DarniMenuPanel: NSPanel {
    let state: DarniMenuState
    /// Set by `DarniMenuPresenter` for a menu opened while Darni is in the background.
    fileprivate(set) var takesKeyboard = false

    /// Above every stock tooltip: a tooltip is never drawn over an open menu.
    static let menuLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.helpWindow)) + 1)

    init(state: DarniMenuState, minWidth: CGFloat = DarniMenuMetrics.minWidth) {
        self.state = state
        super.init(contentRect: NSRect(x: 0, y: 0, width: minWidth, height: DarniMenuMetrics.rowHeight),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        level = Self.menuLevel
        // Set by hand, so the panel has the pointer over its whole frame, its clear
        // corners too: nothing under an open menu is pointed at through them.
        ignoresMouseEvents = false
        animationBehavior = .none
        title = state.label
        let host = DarniMenuHostingView(rootView: DarniMenuList(state: state, minWidth: minWidth))
        // The rows' own size, read before the view is the window's: the menu never changes size while open.
        let size = host.fittingSize
        host.sizingOptions = []
        contentView = host
        setContentSize(size)
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }

    /// `DarniMenuLayout` places it; AppKit does not move it again.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    // A key that reaches the panel itself (a background menu's, before the
    // presenter's loop has started) is the menu's all the same.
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

/// The menu's rows in its panel. The panel is not the key window, and a
/// click on a row must still choose it at once.
final class DarniMenuHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows one Darni menu at a time and closes it: on a choice, Esc, a click
/// anywhere else, another window taking the keyboard, Darni going to the
/// background or coming forward, or its window closing or changing size.
///
/// While a menu is open the presenter reads Darni's events itself, in a
/// loop of its own (`track`), as a stock menu does; the panel is not the key
/// window. Each event is the menu's or is passed on to the app (`takes`):
/// - a key is the menu's and goes no further: not to the window that still
///   has the keyboard, the page in it, the shell's shortcuts or the main
///   menu;
/// - a click off the menu closes it and does nothing else: what is under
///   the pointer gets no part of that click, its release included.
/// An event the loop keeps is never sent, so nothing can see it: no window,
/// and none of the shell's event monitors. (A monitor of the menu's own
/// could not promise that: AppKit runs monitors in no fixed order.)
@MainActor
@Observable
final class DarniMenuPresenter {
    static let shared = DarniMenuPresenter()

    /// A menu is open. `View.darniHelp` reads it: a view shows no tooltip meanwhile.
    private(set) var isOpen = false
    /// The open menu's panel.
    @ObservationIgnored private(set) var panel: DarniMenuPanel?
    @ObservationIgnored private weak var parent: NSWindow?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The button of a click that closed a menu, until it comes up: the rest of that click goes nowhere either.
    @ObservationIgnored private var closingButton: Int?
    /// Loops waiting for their next event now (a menu opened while another's loop waits has its loop inside that one).
    @ObservationIgnored private var waiting = 0

    /// Darni is the app in front; tests replace it.
    @ObservationIgnored var appIsActive: () -> Bool = { NSApp.isActive }
    /// The next event for an open menu's loop, waiting for one; nil ends the loop. Tests replace it.
    @ObservationIgnored var nextEvent: () -> NSEvent? = DarniMenuPresenter.nextAppEvent
    /// Sends on an event that is not the menu's; tests replace it.
    @ObservationIgnored var passOn: (NSEvent) -> Void = DarniMenuPresenter.sendToApp

    /// Darni's next event, as a stock menu waits for its own.
    static let nextAppEvent: () -> NSEvent? = {
        NSApp.nextEvent(matching: .any, until: .distantFuture, inMode: .eventTracking, dequeue: true)
    }
    static let sendToApp: (NSEvent) -> Void = { NSApp.sendEvent($0) }

    /// The open menu.
    var state: DarniMenuState? { panel?.state }

    /// Opens a menu of `items` for `view`, at `anchor` (screen coordinates).
    /// `highlighted` is the row the keyboard starts on: a pop-up's choice in
    /// effect, the first row of a menu the keyboard opened, none for the
    /// pointer's. A menu with nothing to choose is not shown. The panel goes
    /// on screen only over a window that is on screen. It returns with the
    /// menu open; the menu's event loop starts on the run loop's next pass.
    @discardableResult
    func show(_ items: [DarniMenuItem], label: String, anchor: DarniMenuAnchor, from view: NSView,
              minWidth: CGFloat = DarniMenuMetrics.minWidth, highlighted: Int? = nil) -> DarniMenuState? {
        close()
        closingButton = nil
        guard let window = view.window, items.contains(where: { !$0.isSeparator }) else { return nil }
        // The keys are the menu's from here: a key held to choose a row sends its repeats nowhere after it.
        KeyRepeatGate.shared.menuOpened()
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
        isOpen = true
        guard window.isVisible else { return state }
        window.addChildWindow(panel, ordered: .above)
        // AppKit gives a child window its parent's level as it is added: the menu's own is set again.
        panel.level = DarniMenuPanel.menuLevel
        if appIsActive() {
            // Darni's window keeps the keyboard: the page in it is told nothing.
            panel.orderFront(nil)
        } else {
            // In the background no window of Darni's has the keyboard to keep.
            panel.takesKeyboard = true
            panel.makeKeyAndOrderFront(nil)
        }
        watch(panel, over: window)
        // Not from here: what asked for the menu (a click, VoiceOver's Show Menu) gets its answer first. A run
        // loop block, not a main-queue one: the main queue goes on being served inside the loop.
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak panel] in
            MainActor.assumeIsolated {
                if let self, let panel { self.track(panel) }
            }
        }
        return state
    }

    func close() { panel?.state.close() }

    /// The open menu's event loop: every event of Darni's comes here first,
    /// until the menu has closed and the click that closed it is over.
    private func track(_ panel: DarniMenuPanel) {
        guard self.panel === panel else { return }
        while self.panel === panel || closingButton != nil {
            waiting += 1
            let event = nextEvent()
            waiting -= 1
            guard let event else { break }
            if !takes(event) { passOn(event) }
        }
        closingButton = nil
    }

    /// One event while a menu is open, or while the click that closed one is
    /// still down. True: it is the menu's and goes no further.
    /// - A key going down moves, chooses or closes (`DarniMenuPanel.handleKey`);
    ///   a key going up and a modifier are dropped with it, so the window
    ///   with the keyboard, and the page in it, see no key at all.
    /// - A button going down on the menu is passed on, to the row under it.
    ///   Anywhere else it closes the menu, and that button's drags and its
    ///   release are dropped too: nothing gets a release with no press.
    /// - A new press while that click is still held, or the pointer moving
    ///   with no button down, ends the hold (the release was lost) and goes on.
    /// - Everything else is passed on: the pointer moving, a scroll, the app's own events.
    func takes(_ event: NSEvent) -> Bool {
        if Self.isWake(event) { return true }
        guard let panel else { return takesRestOfClosingClick(event) }
        switch event.type {
        case .keyDown:
            panel.handleKey(event)
            return true
        case .keyUp, .flagsChanged:
            return true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard event.window !== panel else { return false }
            panel.state.close()
            closingButton = Self.button(of: event)
            return true
        default:
            return false
        }
    }

    private func takesRestOfClosingClick(_ event: NSEvent) -> Bool {
        guard let button = closingButton else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            closingButton = nil
            return false
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            guard Self.button(of: event) == button else { return false }
            closingButton = nil
            return true
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return Self.button(of: event) == button
        case .mouseMoved:
            // The pointer moves, not drags: no button is down any more.
            closingButton = nil
            return false
        default:
            return false
        }
    }

    /// 0 the left button, 1 the right, the event's own number for any other.
    private static func button(of event: NSEvent) -> Int {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: 0
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: 1
        default: event.buttonNumber
        }
    }

    // A menu closed while its loop waits for an event (its window closing,
    // Darni leaving the front): this event, which the loop drops, lets it
    // see that the menu is gone.
    private static let wakeSubtype: Int16 = 0x444D
    private static let wakeData = 0x4D454E55

    private static func isWake(_ event: NSEvent) -> Bool {
        event.type == .applicationDefined && event.subtype.rawValue == wakeSubtype && event.data1 == wakeData
    }

    private func wakeLoop() {
        guard waiting > 0,
              let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                            context: nil, subtype: Self.wakeSubtype, data1: Self.wakeData, data2: 0) else { return }
        NSApp.postEvent(wake, atStart: true)
    }

    private func watch(_ panel: DarniMenuPanel, over window: NSWindow) {
        let center = NotificationCenter.default
        // Another window taking the keyboard, in front or (the menu's own panel) in the background.
        let closes: [(Notification.Name, AnyObject?)] = [
            (NSWindow.didBecomeKeyNotification, nil),
            (NSWindow.didResignKeyNotification, window),
            (NSWindow.didResignKeyNotification, panel),
            (NSApplication.didResignActiveNotification, nil),
            (NSApplication.didBecomeActiveNotification, nil),
            (NSWindow.willCloseNotification, window),
            (NSWindow.didResizeNotification, window),
        ]
        observers = closes.map { name, object in
            center.addObserver(forName: name, object: object, queue: nil) { [weak panel] notification in
                MainActor.assumeIsolated {
                    // The menu's own panel taking the keyboard (a background menu) is not another window.
                    if name == NSWindow.didBecomeKeyNotification, (notification.object as AnyObject?) === panel { return }
                    panel?.state.close()
                }
            }
        }
    }

    private func dismiss(_ panel: DarniMenuPanel) {
        guard self.panel === panel else { return }
        self.panel = nil
        isOpen = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        let window = parent
        parent = nil
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
        wakeLoop()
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
                                       highlighted: rows.firstIndex { $0.isChecked && $0.canPick })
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

extension View {
    /// `help`, for a sidebar row or tile, a view that opens a Darni menu, and the
    /// controls inside it. Its tooltip is off:
    /// - while a Darni menu is open. A stock menu stops tooltips while it is open; under
    ///   Darni's, the tooltip of the card the pointer still rests on would come up beside
    ///   the menu;
    /// - while a question of Darni's dims its window (`questionCoversWindow`): no tooltip
    ///   over the dimming, as no hover card (`SidebarHoverPreview.questionCovers`).
    func darniHelp(_ text: String) -> some View {
        DarniHelp(text: text, content: self)
    }
}

private struct DarniHelp<Content: View>: View {
    let text: String
    let content: Content
    @Environment(\.questionCoversWindow) private var questionCovers

    var body: some View {
        content.help(DarniMenuPresenter.shared.isOpen || questionCovers ? "" : text)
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
    /// `more`: rows that are no choice, after the choices and a line.
    static func items<Value: Hashable>(_ options: [(value: Value, title: String)], selection: Value,
                                       unavailable: Set<Value> = [], more: [DarniMenuItem] = [],
                                       choose: @escaping (Value) -> Void) -> [DarniMenuItem] {
        let choices = options.map { option in
            DarniMenuItem(option.title, isEnabled: !unavailable.contains(option.value), isChecked: option.value == selection) {
                choose(option.value)
            }
        }
        return more.isEmpty ? choices : choices + (choices.isEmpty ? [] : [.separator]) + more
    }
}

/// A button that opens a Darni menu of actions under itself, in place of a
/// stock `Menu`: the one place that holds the menu's host and its keys. A
/// click opens the menu; so do Space, ↓ and ↑ while the keyboard is on the
/// button, and VoiceOver's press and Show Menu. `items` is read as the menu
/// opens. VoiceOver reads `label`. The button's look is the caller's
/// (`buttonStyle` on this view), as are its help, identifier and value.
struct DarniMenuButton<Content: View>: View {
    let label: String
    /// The open menu's own label, where it says more than the button's (a Site Controls row's state).
    var menuLabel: String?
    /// A ⌄ after the content: a push button that opens a menu (Add to Easel).
    var chevron = false
    /// What a click does in place of the menu, for a control with one thing to do (a Site Controls row with one action).
    var click: (() -> Void)?
    let items: () -> [DarniMenuItem]
    @ViewBuilder var content: () -> Content
    @State private var opener = DarniMenuOpener()

    static var chevronSymbol: String { "chevron.down" }

    var body: some View {
        if click == nil {
            button
                .onKeyPress(.downArrow) { open(); return .handled }
                .onKeyPress(.upArrow) { open(); return .handled }
                .accessibilityAction(.showMenu, open)
        } else {
            // One thing to do and no menu: no key opens one and VoiceOver is offered none.
            button
        }
    }

    private var button: some View {
        Button(action: click ?? open) {
            if chevron {
                HStack(spacing: 5) {
                    content()
                    Image(systemName: Self.chevronSymbol)
                        .font(.system(size: 9, weight: .bold))
                        .accessibilityHidden(true)
                }
            } else {
                content()
            }
        }
        .background(DarniMenuHost(opener: opener).accessibilityHidden(true))
        .accessibilityLabel(label)
    }

    private func open() {
        opener.view?.openBelow(items(), label: menuLabel ?? label)
    }
}

/// A button that opens a Darni menu of choices under itself, in place of a
/// stock pop-up button (`Menu` with a `Picker`): `DarniMenuButton` with the
/// choices as its rows, the one in effect checked. VoiceOver reads `label`
/// and the choice in effect as its value. `more` are rows after the choices,
/// under a line: what the pop-up offers besides a choice (New Profile…).
struct DarniPopUpButton<Value: Hashable, Content: View>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var unavailable: Set<Value> = []
    var more: [DarniMenuItem] = []
    @ViewBuilder var content: () -> Content

    var body: some View {
        let selection = $selection
        let options = options
        let unavailable = unavailable
        let more = more
        DarniMenuButton(label: label, items: {
            DarniPopUp.items(options, selection: selection.wrappedValue, unavailable: unavailable, more: more) { selection.wrappedValue = $0 }
        }, content: content)
            .buttonStyle(.plain)
            .accessibilityValue(options.first { $0.value == selection.wrappedValue }?.title ?? "")
    }
}
