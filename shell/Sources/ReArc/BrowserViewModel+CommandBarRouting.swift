import AppKit
import SidebarModel
import SwiftUI

/// Wave 26 command bar: the site a typed word completes to, result routing on
/// ⌘↩ / ⌥↩ / ⇧↩, and the Ctrl+Tab recent-tab switcher (COMMAND-BAR §3,
/// §6.3; SIDEBAR-SPEC §4.7).
extension BrowserViewModel {

    // MARK: - Row icons

    /// The icon a command bar row draws: an open tab's row draws that tab's
    /// own (`favicon(for:)`, as its sidebar row), any other row its site's,
    /// a search row none.
    func commandBarIcon(for result: CommandBarSearch.Result) -> NSImage? {
        guard result.kind != .search else { return nil }
        if let id = result.tabID, let tab = store.tab(withID: id) { return favicon(for: tab) }
        return result.destinationURL.flatMap(faviconStore.image(for:))
    }

    // MARK: - Completion

    /// The site the typed text is the start of (visited hosts, then the
    /// bundled list): "instagram.com" for "inst". None for commands, site
    /// searches and URL prompts.
    ///
    /// It is never put in the field and never what Return opens (owner's
    /// report, 2026-12-13: the field filled in "instagram.com" and there was
    /// no way to search for "inst"). It is a row under the typed text's own
    /// (`CommandBarSearch.results`), it names the site Tab would search
    /// (`commandBarSiteSearchSuggestion`), and Tab takes it into the field.
    var commandBarCompletion: String? {
        commandBarCompletionCache.value {
            guard isCommandBarPresented, !commandBarText.isEmpty, !commandBarText.hasPrefix(">"),
                  commandBarSiteSearch == nil, commandBarURLIntent == nil else { return nil }
            let candidates = commandBarDomainCache.value { DomainCompletion.candidates(history: visitHistory(for: store.activeProfileID)) }
            return DomainCompletion.complete(commandBarText, candidates: candidates)
        }
    }

    /// What Tab would add to the typed text: the rest of the site's name,
    /// or with a chip the rest of the best earlier query.
    var commandBarCompletionSuffix: String? {
        if commandBarSiteSearch != nil {
            return commandBarSiteSearchCompletion.flatMap { SiteSearchQueries.suffix(typed: commandBarText, completion: $0) }
        }
        return commandBarCompletion.flatMap { DomainCompletion.suffix(typed: commandBarText, completion: $0) }
    }

    /// Tab: the completion goes into the field, as if typed. The rows then
    /// follow the new text, and Return opens it.
    @discardableResult
    func acceptCommandBarCompletion() -> Bool {
        guard let suffix = commandBarCompletionSuffix else { return false }
        commandBarText += suffix
        return true
    }

    /// The row whose text Tab would take into the field: it shows a Tab
    /// keycap. nil while Tab does something else (it enters a site search
    /// the field offers) and when that row is not listed.
    var commandBarTabCompletionRowID: CommandBarSearch.Result.ID? {
        guard commandBarSiteSearchSuggestion == nil, !(commandBarCompletionSuffix ?? "").isEmpty else { return nil }
        if let engine = commandBarSiteSearch {
            return commandBarSiteSearchCompletion.map { CommandBarSearch.siteSearchRowID(engine, text: $0) }
        }
        return commandBarCompletion.map(CommandBarSearch.completionID)
    }

    // MARK: - The typed text

    /// What the typed text is, by the first row's own rule and the engine's
    /// answer for this text (`CommandBarSearch.typedDestination`): what
    /// Return does when the bar has no rows, and what Instant Links asks.
    /// A refused address is `refused` here too, never a search (security CB-01).
    ///
    /// The URL prompts (Peek at URL…, a Little Darni window) do not ask
    /// here. They want an address or "Enter a valid URL", so they stay on
    /// `URLEntry.resolve`.
    var commandBarTypedDestination: URLEntry.Typed {
        let live = commandBarLive.flatMap { $0.applies(to: commandBarText) ? $0 : nil }
        return CommandBarSearch.typedDestination(commandBarText, classification: live?.classification,
                                                 engine: engineHost.navigationSchemes, provider: searchProvider)
    }

    // MARK: - Routing

    /// Opens a command-bar page where `route` says, then closes the bar.
    func routeCommandBar(to url: URL, _ route: CommandBarRoute) {
        guard NavigationURLPolicy.allows(url, engine: engineHost.navigationSchemes) else {
            commandBarError = "That URL scheme is not allowed"
            return
        }
        // ⌘T's own blank tab is the new tab; with ⌘L the bar's target is a real page.
        let target = commandBarTargetID.flatMap { store.tab(withID: $0) }
        let blankTarget = target.flatMap { $0.url.absoluteString == "about:blank" ? $0 : nil }
        switch route {
        case .current:
            navigateCommandBar(to: url)
        case .newTab:
            if blankTarget != nil {
                navigateCommandBar(to: url)
            } else {
                openInNewTab(url)
            }
        case .splitView:
            let anchorID = commandBarCreatesNewTab || blankTarget != nil ? commandBarSplitAnchorID : target?.id
            guard let anchorID, let anchor = store.tab(withID: anchorID), anchor.kind != .favorite else {
                if blankTarget == nil { openInNewTab(url) } else { navigateCommandBar(to: url) }
                break
            }
            let paneID: Tab.ID
            if let blankTarget {
                store.updateTab(blankTarget.id, title: url.host() ?? "New Tab", url: url)
                paneID = blankTarget.id
            } else {
                let space = store.spaceContaining(tabID: anchorID)
                paneID = store.addTab(kind: anchor.kind == .pinned ? .pinned : .today, title: url.host() ?? "New Tab", url: url, in: space).id
            }
            if store.personsGroupEdit({ store.splitTab(paneID, with: anchorID) }) == nil {
                if store.isSplitFull(joining: anchorID) { showSplitFullToast() }
                store.selectTab(paneID)
            } else if let split = store.splitContaining(tabID: paneID)?.split {
                store.selectSplit(split.id, focusTabID: paneID)
            }
            loadSelectedIfNeeded()
        case .littleArc:
            openLittleArc(url: url)
            if let blankTarget {
                // The bar's empty new tab has nothing to show.
                let previous = commandBarSplitAnchorID
                deleteTab(blankTarget.id)
                if let previous, store.tab(withID: previous) != nil { store.focusTab(previous) }
                loadSelectedIfNeeded()
            }
        }
        dismissCommandBar()
    }

    // MARK: - Tab switcher (Ctrl+Tab)

    /// Ctrl+Tab / Ctrl+Shift+Tab: opens the switcher one step from the
    /// current tab, or steps it while it is open. Without Control held (the
    /// menu) it switches at once.
    func cycleRecentTabs(forward: Bool, controlHeld: Bool = NSEvent.modifierFlags.contains(.control)) {
        // ⌃Tab in a private window steps through its own tabs, in the list's order (no switcher card).
        if let window = keyPrivateWindow {
            cancelTabSwitcher()
            window.selectTab(offset: forward ? 1 : -1)
            return
        }
        guard keyBrowserWindowIsFront, !isCommandBarPresented else {
            cancelTabSwitcher()
            return
        }
        PerfSignposts.interaction(.tabSwitcher, tabSwitcher == nil ? "open" : "step")
        if tabSwitcher != nil {
            tabSwitcher?.step(forward: forward)
            if !controlHeld { commitTabSwitcher() }
            return
        }
        guard let session = TabSwitcherSession(items: store.recentTabSwitcherItems(onScreenOnly: true), forward: forward),
              session.items.count > 1 else { return }
        tabSwitcher = session
        if !controlHeld {
            commitTabSwitcher()
            return
        }
        // The page being left, for its card: a hidden page cannot be captured.
        TabThumbnails.shared.captureSelectedTab(of: self, olderThan: TabThumbnails.leavingAge)
    }

    /// Control released: show the highlighted tab.
    func commitTabSwitcher() {
        guard let session = tabSwitcher else { return }
        tabSwitcher = nil
        if store.focusTab(session.highlighted.id) { loadSelectedIfNeeded() }
    }

    func cancelTabSwitcher() { tabSwitcher = nil }

    func selectTabSwitcherItem(_ id: Tab.ID) {
        guard let session = tabSwitcher, session.items.contains(where: { $0.id == id }) else { return }
        tabSwitcher = nil
        if store.focusTab(id) { loadSelectedIfNeeded() }
    }

    /// One app-wide monitor sees Ctrl+Tab before the page or a menu does,
    /// and Control's release ends the switcher. It also notes each click's keys,
    /// notes that the user pressed a key or a button (`noteUserInput`, for
    /// `ExtensionFocusGate`), closes the command bar for a click in another browser window,
    /// takes Esc for the downloads tray and the Library and routes shortcuts
    /// pressed while a page has focus (`ShortcutRouter`).
    func installTabSwitcherMonitor() {
        guard tabSwitcherMonitor == nil else { return }
        // Listening for menus from now (`KeyRepeatGate`).
        KeyRepeatGate.shared.start()
        tabSwitcherMonitor = ShellKeyMonitor(handle: { [weak self] event in
            guard let self else { return event }
            return self.shellMonitorEvent(event)
        }, onInterrupt: { [weak self] in self?.cancelTabSwitcher() })
        shortcutRouter.onPrompt = { [weak self] in self?.showShortcutPrompt($0) }
    }

    /// What the app-wide monitor does with an event: nil when the shell took it.
    func shellMonitorEvent(_ event: NSEvent) -> NSEvent? {
        // A key or a button going down is the user's: an extension may follow it (`ExtensionFocusGate`).
        if [.keyDown, .leftMouseDown, .rightMouseDown].contains(event.type) { noteUserInput() }
        // A click outside an open Peek's card closes it and goes no further.
        if handlePeekMouse(event) { return nil }
        if event.type != .leftMouseDown, event.type.isMouse { return event }
        if event.type == .leftMouseDown {
            // ⌥⌘-click routing on Chromium reads this (BrowserViewModel+LittleArcChrome).
            noteMouseDown(modifiers: event.modifierFlags)
            // A click in a Little Darni window a link opened is the person's: no wait for its page (LDK-01).
            littleDarniLinkWaitEndsForClick(in: event.window)
            // A click in another browser window closes the bar and brings that window forward.
            handleCommandBarMouseDown(in: event.window)
            return event
        }
        // The repeats of a key that went down in a menu go nowhere: the row it chose may be
        // asking a question of this window, and the page under it gets none of them.
        guard KeyRepeatGate.shared.passes(event) else { return nil }
        if questionTakesKey(event) { return event }
        if handleFullscreenEscape(event) { return nil }
        if handlePeekEscape(event) { return nil }
        if handleCommandBarKey(event) { return nil }
        if handleAddressFieldCopy(event) { return nil }
        if handleTabSwitcherEvent(event) { return nil }
        if handleDownloadsTrayEscape(event) { return nil }
        if handleLibraryEscape(event, pageHasFocus: shortcutRouter.pageHasFocus(event)) { return nil }
        return shortcutRouter.handleKeyDown(event) ? nil : event
    }

    /// A key pressed in a window a question of Darni's is up in is the question's, as it
    /// was the sheet's: Return, Esc and ⌘. reach its key view, and nothing of the shell's
    /// takes the key first (the tab switcher's ⌃Tab, the Esc of a Peek, the Library or
    /// the downloads tray, the shortcut router). Each of those stood back for a sheet.
    func questionTakesKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, DarniQuestions.shared.isUp(in: event.window) else { return false }
        cancelTabSwitcher()
        return true
    }

    /// True when the event was the switcher's.
    func handleTabSwitcherEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // A missed Control release (synthetic input, or focus lost mid-switch)
        // must not let an abandoned session take the next field's Return/Esc.
        // Use this event's flags, never the process-wide physical key state.
        if let window = keyPrivateWindow {
            // The page has the keyboard and would take ⌃Tab itself: the private window's tabs step here.
            cancelTabSwitcher()
            guard Self.isTabSwitcherKey(type: event.type, keyCode: event.keyCode, flags: flags),
                  !(event.window is NSPanel), event.window?.attachedSheet == nil else { return false }
            window.selectTab(offset: flags.contains(.shift) ? -1 : 1)
            return true
        }
        guard keyBrowserWindowIsFront, !isCommandBarPresented,
              !(event.window is NSPanel), event.window?.attachedSheet == nil else {
            cancelTabSwitcher()
            return false
        }
        if event.type == .keyDown, !flags.contains(.control) {
            cancelTabSwitcher()
            return false
        }
        switch event.type {
        case .keyDown where Self.isTabSwitcherKey(type: event.type, keyCode: event.keyCode, flags: flags):
            cycleRecentTabs(forward: !flags.contains(.shift), controlHeld: true)
            return true
        case .keyDown where event.keyCode == 53 && tabSwitcher != nil:
            cancelTabSwitcher()
            return true
        case .keyDown where event.keyCode == 36 && tabSwitcher != nil:
            commitTabSwitcher()
            return true
        case .flagsChanged where tabSwitcher != nil && !flags.contains(.control):
            commitTabSwitcher()
            return false
        case .keyDown:
            // Any other shortcut or edit belongs to its normal destination.
            cancelTabSwitcher()
            return false
        default:
            return false
        }
    }

    /// ⌃Tab or ⌃⇧Tab, with neither ⌘ nor ⌥.
    static func isTabSwitcherKey(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        type == .keyDown && keyCode == 48 && flags.contains(.control) && !flags.contains(.command) && !flags.contains(.option)
    }

    /// The tab switcher's card belongs to browser windows: a private window steps through its own tabs.
    private var keyBrowserWindowIsFront: Bool {
        keyPrivateWindow == nil && keyLittleArcID == nil
    }
}

/// App-wide shell routing outlives each switcher: it also handles the downloads
/// tray, Library and page shortcuts. Its owner removes all registrations when
/// released; focus changes cancel the session even if Control's release is lost.
final class ShellKeyMonitor {
    private let monitor: Any?
    private let observers: [NSObjectProtocol]

    init(handle: @escaping (NSEvent) -> NSEvent?, onInterrupt: @escaping () -> Void) {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp], handler: handle)
        observers = [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in onInterrupt() }
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

private extension NSEvent.EventType {
    var isMouse: Bool { [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(self) }
}

