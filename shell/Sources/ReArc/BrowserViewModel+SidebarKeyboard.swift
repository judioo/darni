import AppKit
import SidebarModel

/// A Little Darni window that a link from another app opened, while its page still waits for
/// quiet input before it takes the keyboard (security LDK-01;
/// `BrowserViewModel.littleDarniPageTakesKeyboardNobodyHas`). Times are `KeyRepeatGate.clock`'s.
struct LittleDarniLinkArrival {
    /// When the link arrived, or when a question of Darni's left the window: a key that goes
    /// down after this ends the wait with the keyboard left where it is.
    var at: TimeInterval
    /// From when the input counts as quiet: `at`, or the last look that found a key held.
    var quietFrom: TimeInterval
    /// A look found a question of Darni's over the window: the wait starts again when it leaves, once.
    var questionUp = false
    /// A key went down during the wait, or the wait ran out: the page is given nothing by
    /// itself any more. The person's click in the window, or their coming back to it, ends this.
    var refused = false

    init(at time: TimeInterval) {
        at = time
        quietFrom = time
    }
}

/// The keyboard in the sidebar (owner, 2026-12-03): after a rename ended with Return the
/// keyboard stayed on the row and nothing showed it, and the arrow keys did not move it.
/// The row the keyboard is on draws a ring; ↑ and ↓ move it through the favourites and
/// the list, → and ← open and close a folder or a tab group, Return does what a click
/// does, and Esc gives the keyboard back to the page (`SidebarKeyboardStops`).
/// The page's claim on the keyboard after one Return in a private window's address field
/// (`BrowserViewModel.pageKeepsKeyboardAfterSubmit`).
///
/// It watches what the person does for as long as it stands: every key and every mouse
/// button pressed in the app, from Return on, through a local event monitor of its own. Any
/// one of them ends it for good. Looking at the app's last event each time the page is asked
/// was not enough (security PRF-01): a tap is a button down and up within a few milliseconds,
/// a quick key is shorter than the time between two asks, and a pointer that moves after a
/// click is the last event too. The claim then stood, the keyboard was taken from the address
/// field the person had just clicked, and what they typed next went to the page.
/// Used on the main thread only, as the model is.
final class SubmittedPageKeyboard {
    /// The window's ask this claim is (`pageKeyboardAsks`): a later ask ends it.
    let ask: Int
    /// The window's `addressFocusRequest` at Return: ⌘L or ⌘T after it ends the claim.
    let focusRequest: Int
    /// The person pressed a key or a mouse button after Return.
    private(set) var personActed = false
    /// The page view that had the keyboard when the claim last looked.
    private weak var pageView: NSView?
    private var sawPageView = false
    private var monitor: Any?

    /// What counts as the person's act: a key or any mouse button going down. A key or a
    /// button going up, a pointer that moves and a scroll put the keyboard nowhere.
    static let acts: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    init(ask: Int, focusRequest: Int) {
        self.ask = ask
        self.focusRequest = focusRequest
    }

    deinit { end() }

    /// Watching the person's keys and buttons; false once the claim has ended.
    var isWatching: Bool { monitor != nil }

    /// From Return on. The Return itself is past the monitors when its action runs.
    func watch() {
        guard monitor == nil, !personActed else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.acts) { [weak self] event in
            self?.personActed = true
            self?.end()
            return event
        }
    }

    /// The claim is over: nothing is watched any more.
    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The page's view has the keyboard at this look.
    func sees(pageView view: NSView) {
        pageView = view
        sawPageView = true
    }

    /// The page view that had the keyboard is hidden or out of `host`: the engine took it
    /// away (a load that commits hides the old page's view), and AppKit gave the keyboard
    /// of a hidden view to the next key view by itself.
    func pageViewIsGone(from host: NSWindow) -> Bool {
        guard sawPageView else { return false }
        guard let pageView else { return true }
        return pageView.window !== host || pageView.isHiddenOrHasHiddenAncestor
    }
}

extension BrowserViewModel {
    /// The row the keyboard is on in `window`'s sidebar; nil while that sidebar does
    /// not have the keyboard.
    func sidebarKeyboardRow(in window: SidebarWindowID?) -> UUID? { sidebarKeyboardRows[window] }

    func setSidebarKeyboardRow(_ id: UUID?, in window: SidebarWindowID?) {
        guard sidebarKeyboardRows[window] != id else { return }
        sidebarKeyboardRows[window] = id
    }

    /// A plain click on a row while the sidebar has the keyboard: the keyboard is on the
    /// clicked row from then on, as in Finder, so the ring and the next arrow key start
    /// from what was clicked. A sidebar without the keyboard does not take it for a click.
    func sidebarKeyboardFollowsClick(on id: UUID, in window: SidebarWindowID?) {
        guard sidebarKeyboardRows[window] != nil else { return }
        setSidebarKeyboardRow(id, in: window)
    }

    /// A plain click on a row or a tile, in a browser window's sidebar or a private one's:
    /// `show` is what the click does. The ring follows the click while the sidebar has the
    /// keyboard; without it, the page the click shows gets the keyboard.
    func plainSidebarClick(on id: UUID, in window: SidebarWindowID?, _ show: () -> Void) {
        sidebarKeyboardFollowsClick(on: id, in: window)
        show()
        shownPageTakesKeyboardNobodyHas(in: window)
    }

    /// A click on a tab's row in a private window's sidebar.
    func clickPrivateTabRow(_ id: PrivateTab.ID, in window: PrivateWindowModel) {
        plainSidebarClick(on: id, in: window.sidebarID) { window.select(id) }
    }

    /// How long the shown page still takes a keyboard nobody has: as long as a page's next
    /// host is owed its focus (`OwedPageFocus.lifetime`), asked this often.
    static let pageKeyboardAttempts = 40
    static let pageKeyboardInterval: TimeInterval = 0.05

    /// The keyboard is never left with nobody while a window shows a page.
    ///
    /// Another tab shows, the page that had the keyboard leaves the window, and the window
    /// itself is then first responder: an arrow key reaches neither a page nor the sidebar
    /// (QA, 2026-12-03). As in Arc and Chrome, the tab a window shows has the keyboard. So
    /// for a short while after the change, whenever nobody has the keyboard in that window,
    /// the page it shows takes it; that page's view is in the window a turn or more later,
    /// so this asks a bounded number of times and looks at who has the keyboard each time
    /// (PATTERNS.md, "Who keeps the keyboard").
    ///
    /// Asked after a plain click on a sidebar row (`plainSidebarClick`), whenever a window
    /// shows another tab by any other way (`shownPageFollowsSelection`: ⌥⌘↑ and ⌥⌘↓, ⌃Tab,
    /// ⌘1 to ⌘9, ⌘W, a switch of space). Return in a private window's address field asks
    /// for longer (`pageKeepsKeyboardAfterSubmit`).
    ///
    /// Whoever has the keyboard keeps it: the sidebar's rows while the ring shows (a click
    /// moved the ring to the clicked row), a selection, a field, the command bar. A page
    /// keeps it too, and a dialog over the shown page keeps it from that page. Nobody has it
    /// when the window itself does, and when a sidebar key view does that shows nothing
    /// (`keyboardIsNobodys`).
    func shownPageTakesKeyboardNobodyHas(in sidebar: SidebarWindowID?) {
        guard let host = hostWindow(ofSidebar: sidebar) else { return }
        let ask = (pageKeyboardAsks[sidebar] ?? 0) + 1
        pageKeyboardAsks[sidebar] = ask
        shownPageTakesKeyboardNobodyHas(in: host, sidebar: sidebar, ask: ask, attempts: Self.pageKeyboardAttempts)
    }

    private func shownPageTakesKeyboardNobodyHas(in host: NSWindow, sidebar: SidebarWindowID?, ask: Int, attempts: Int) {
        let delay = attempts == Self.pageKeyboardAttempts ? 0 : Self.pageKeyboardInterval
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak host] in
            // A later change in the same window asks for itself.
            guard let self, let host, ask == self.pageKeyboardAsks[sidebar],
                  !self.isCommandBarPresented, !self.sidebarFieldKeepsFocus else { return }
            // A question of Darni's over the window is somebody: it has the keyboard, or
            // takes it back, and the page under its dimming takes none.
            if DarniQuestions.shared.keepKeyboard(in: host) { return }
            if Self.keyboardIsNobodys(in: host) {
                // A Peek over the window has the page in front: the page under it takes nothing.
                if !self.peekCovers(sidebar), let engine = self.shownEngine(inSidebar: sidebar) {
                    // Its dialog took the keyboard from the page so that Return and Esc reach its buttons.
                    if engine.pagePrompts.permissionCovered { return }
                    if (engine as? PageFocusing)?.focusPage() == true { return }
                }
            } else if !ShortcutRouter.isWebContent(host.firstResponder) {
                return
            }
            // Nobody has it and the shown page is not in the window yet, or the page that is
            // about to leave still has it.
            guard attempts > 1 else { return }
            self.shownPageTakesKeyboardNobodyHas(in: host, sidebar: sidebar, ask: ask, attempts: attempts - 1)
        }
    }

    /// Nobody has the keyboard in `host`: the window itself is first responder, or a
    /// sidebar key view that shows nothing is.
    ///
    /// Tab from a page's last field lands on the sidebar's key views (`SidebarRowKeyView`,
    /// `SidebarSelectionKeyView`). With no row and no selection they draw nothing, and a key
    /// reaches no page (QA, 2026-12-03: Tab, then a click on a row, left the keyboard on a
    /// sidebar that showed no ring). ↓ still starts the ring from there; anything that shows
    /// a page gives that page the keyboard.
    static func keyboardIsNobodys(in host: NSWindow) -> Bool {
        guard let responder = host.firstResponder, responder !== host else { return true }
        if let rows = responder as? SidebarRowKeyView { return rows.rowID == nil }
        if let selection = responder as? SidebarSelectionKeyView { return !selection.holdsSelection() }
        return false
    }

    /// A window shows another tab, split or easel than when this was last asked for it,
    /// by whatever way (`loadSelectedIfNeeded` follows every one): its page takes a
    /// keyboard nobody has. Before, only a click on a row did that, and a tab shown by
    /// ⌥⌘↑ or ⌥⌘↓, ⌃Tab, ⌘1 to ⌘9, ⌘W or a switch of space left the keyboard with the
    /// bare window (QA, 2026-12-03; the same on main before the click fix).
    func shownPageFollowsSelection() {
        let window = store.keyWindowID
        let shown = selectedItemID(in: window)
        if let known = keyboardShownItems[window], known == shown { return }
        keyboardShownItems[window] = .some(shown)
        shownPageTakesKeyboardNobodyHas(in: window)
    }

    /// A private window shows another of its tabs (`PrivateWindowModel.select`): the same.
    func privateWindowShowsAnotherTab(_ window: PrivateWindowModel) {
        shownPageTakesKeyboardNobodyHas(in: window.sidebarID)
    }

    /// A Little Darni window's page takes a keyboard nobody has in that window.
    ///
    /// A window opened for a link from another app became the key window and its page got no
    /// keyboard: the window itself stayed first responder, and typing reached nothing until
    /// a click on the page (on screen, 2026-12-07, Darni 2458). A link that opens as a tab in
    /// the current space gives its page the keyboard, and so do Arc's and Chrome's windows.
    /// The same held after an answer to "Open N more links?" on a Little Darni window whose
    /// page never had the keyboard: the card gives the keyboard back to whoever had it, and
    /// that was nobody.
    ///
    /// Asked when the window reports that it is the key window (`LittleArcWindowView`) and
    /// when a card of Darni's leaves it (`littleDarniQuestionLeft`). As for a browser window
    /// (`shownPageTakesKeyboardNobodyHas(in:)`): the page's view is in the window a turn or
    /// more later, so this asks a bounded number of times; only the latest ask of a window
    /// still hands the keyboard over; and whoever has the keyboard keeps it (a field, the
    /// Open in list, the page, a question of Darni's over the window, a permission dialog
    /// over the page). A window a program opened behind the others never becomes the key
    /// window by itself, so its page takes nothing (`LittleArcWindowOrdering`).
    ///
    /// **A window a link from another app opened waits for quiet input** (security LDK-01,
    /// 2026-12-07). Little Darni is where such links go by default, and Darni comes forward
    /// for a link. The person may be typing in the other app at that moment, a password or
    /// a message, and the rest of it would go to a page that app chose, whose script reads
    /// every key. So for such a window (`littleDarniLinkArrivals`):
    /// - a key that goes down after the link arrived, in Darni or anywhere, leaves the
    ///   keyboard with nobody, as before this change, and no later ask hands it over by
    ///   itself (`LittleDarniLinkArrival.refused`): the person's click on the page gives it
    ///   the keyboard;
    /// - while a key is held, the page waits;
    /// - the page takes the keyboard once `littleDarniLinkQuiet` has passed since the link
    ///   arrived, and since a key was last seen held, with no key down in it.
    /// The keys are `KeyRepeatGate`'s, which sees every key on its way to a window of Darni's
    /// and asks the system for the rest. A window the person makes the key one themselves
    /// (a click, a switch back to it) is not such a window any more and is given the
    /// keyboard at once.
    func littleDarniPageTakesKeyboardNobodyHas(_ id: LittleArcWindow.ID) {
        guard store.littleArcWindow(withID: id) != nil,
              let host = windowPresenter?.window(forLittleArc: id) ?? keyWindowProvider() else { return }
        let ask = (littleDarniKeyboardAsks[id] ?? 0) + 1
        littleDarniKeyboardAsks[id] = ask
        littleDarniPageTakesKeyboardNobodyHas(id, in: host, ask: ask, attempts: Self.pageKeyboardAttempts)
    }

    /// How long the input is quiet before the page of a Little Darni window that a link from
    /// another app opened takes the keyboard (security LDK-01).
    static let littleDarniLinkQuiet: TimeInterval = 0.5

    private func littleDarniPageTakesKeyboardNobodyHas(_ id: LittleArcWindow.ID, in host: NSWindow, ask: Int, attempts: Int) {
        let delay = attempts == Self.pageKeyboardAttempts ? 0 : Self.pageKeyboardInterval
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak host] in
            // A later ask of the same window asks for itself; a closed window has no page.
            guard let self, let host, ask == self.littleDarniKeyboardAsks[id],
                  let record = self.store.littleArcWindow(withID: id) else { return }
            // A question of Darni's over the window has the keyboard, or takes it back. A
            // link's wait stands, and starts again when the question leaves.
            if DarniQuestions.shared.keepKeyboard(in: host) {
                self.littleDarniLinkArrivals[id]?.questionUp = true
                return
            }
            // Somebody has it: a field, the Open in list, or the page already (a click on it).
            if let responder = host.firstResponder, responder !== host {
                self.littleDarniLinkArrivals[id] = nil
                return
            }
            func again() {
                // The page's view is not in the window yet, or the input is not quiet yet. A
                // link's wait that runs out leaves the keyboard with nobody.
                guard attempts > 1 else {
                    self.littleDarniLinkArrivals[id]?.refused = true
                    return
                }
                self.littleDarniPageTakesKeyboardNobodyHas(id, in: host, ask: ask, attempts: attempts - 1)
            }
            if let arrival = self.littleDarniLinkArrivals[id] {
                if arrival.refused { return }
                let now = KeyRepeatGate.clock()
                // The person is typing: the keyboard stays with nobody, as it did before.
                if KeyRepeatGate.shared.keyWentDown(since: arrival.at) {
                    self.littleDarniLinkArrivals[id]?.refused = true
                    return
                }
                if KeyRepeatGate.anyKeyHeld() {
                    self.littleDarniLinkArrivals[id]?.quietFrom = now
                    return again()
                }
                if now - arrival.quietFrom < Self.littleDarniLinkQuiet { return again() }
            }
            // The window's own engine, never one made for the asking.
            if let engine = self.engineHost.existingLittleArcEngine(id, profileID: record.profileID) {
                // Its dialog took the keyboard from the page so that Return and Esc reach its buttons.
                if engine.pagePrompts.permissionCovered { return }
                if (engine as? PageFocusing)?.focusPage() == true {
                    self.littleDarniLinkArrivals[id] = nil
                    return
                }
            }
            again()
        }
    }

    /// A card of Darni's left a Little Darni window ("Open N more links?", answered or
    /// withdrawn): its page takes a keyboard nobody has. In a window a link opened, the wait
    /// for quiet input starts again from here, once for each question: the Return that
    /// answered may be one of a sentence the person is typing for another app.
    func littleDarniQuestionLeft(_ id: LittleArcWindow.ID) {
        if let arrival = littleDarniLinkArrivals[id], arrival.questionUp, !arrival.refused {
            littleDarniLinkArrivals[id] = LittleDarniLinkArrival(at: KeyRepeatGate.clock())
        }
        littleDarniPageTakesKeyboardNobodyHas(id)
    }

    /// The person made a Little Darni window theirs: it left the front (so its next time as
    /// the key window is the person's doing). Its page no longer waits.
    func littleDarniLinkWaitIsOver(_ id: LittleArcWindow.ID) {
        littleDarniLinkArrivals[id] = nil
    }

    /// A mouse button went down in `window` (the shell's monitor): a click in a Little Darni
    /// window is the person's, and what it makes the key window takes the keyboard at once.
    func littleDarniLinkWaitEndsForClick(in window: NSWindow?) {
        guard let window, !littleDarniLinkArrivals.isEmpty else { return }
        for id in Array(littleDarniLinkArrivals.keys) where windowPresenter?.window(forLittleArc: id) === window {
            littleDarniLinkArrivals[id] = nil
        }
    }

    /// Return in a private window's address field (its sidebar's, or a popup's header).
    /// The address loads, and the page has the keyboard after, as after Return in the
    /// command bar of a browser window (`restorePageFocus`). Before, the field let go and
    /// the keyboard was the bare window's (QA, 2026-12-03). An address that cannot be
    /// read keeps the keyboard in the field, under its error.
    func submitPrivateAddress(in window: PrivateWindowModel) {
        window.submitAddress(schemes: engineHost.navigationSchemes,
                             provider: commandBarServices.searchProvider(for: settingsProfileID(for: window.parentProfileID)))
        guard window.addressError == nil else { return }
        // The field lets go now, in AppKit and in its view's own focus. From its own Return
        // that does not last: AppKit selects the field's text again once this action returns,
        // and its editor is first responder again in the same turn. The page is asked from
        // the turn after.
        if let host = window.hostWindow, host.firstResponder is NSText {
            window.addressBlurRequest += 1
            host.makeFirstResponder(nil)
        }
        pageKeepsKeyboardAfterSubmit(in: window)
    }

    /// How long the page's claim on the keyboard stands after Return while the address is
    /// still loading: this many looks, `pageKeyboardInterval` apart (10 s). A load that is
    /// over ends it after `pageKeyboardAttempts`, as any other ask.
    static let submittedPageKeyboardAttempts = 200
    /// The looks that are the Return's own aftermath (0.15 s): AppKit has selected the field's
    /// text again in the Return's turn, and SwiftUI writes a field's focus some milliseconds
    /// late. In these the address field holds the keyboard by nobody's doing.
    static let submittedFieldLooks = 4

    /// After Return in a private window's address field the page has the keyboard, and
    /// keeps it while the address loads.
    ///
    /// One ask was not enough (the self-test of RC 2024 and of RC 2299: after Return in a new
    /// private window the keyboard was with the window itself, then with the field's editor;
    /// `docs/releases/next/private-return-focus.md`, `PrivateReturnFocusTests`). On Return a
    /// text field sends its action and then selects its text again, so its editor is first
    /// responder again in the same turn, after `submitPrivateAddress` took the keyboard out
    /// of it. `shownPageTakesKeyboardNobodyHas`, asked a turn later, found somebody with the
    /// keyboard and stopped for good. What came after was the order of two more turns:
    /// SwiftUI let the field go a few milliseconds late and the window itself kept the
    /// keyboard, or (Return before the field's own request as its sidebar appears) nothing
    /// let it go and its editor kept it. Only a Return in the turn right after that request
    /// gave the page the keyboard.
    ///
    /// A load can also take the keyboard from the page it was given to: when it commits, the
    /// engine hides the old page's view, AppKit gives the keyboard of a hidden view to the
    /// next key view (the address field, or nothing), and the engine gives it to the new
    /// view only if it saw the old one focused in a key window.
    ///
    /// So the page's claim stands for as long as an ask lasts, and past that while the
    /// address loads. While it stands the page is given the keyboard:
    /// - whenever nobody has it;
    /// - from this window's address field, in the two cases in which the field has it by
    ///   nobody's doing: in the Return's own aftermath (`submittedFieldLooks`), and when the
    ///   page view that had the keyboard has been hidden or taken out of the window.
    ///
    /// The claim ends for good, with the keyboard left where it is, the moment the person
    /// presses a key or a mouse button anywhere in the app (`SubmittedPageKeyboard`, which
    /// watches every one of them from Return on), and on ⌘L or ⌘T, another tab, a closed
    /// window. A field the person put the keyboard in by any other way (VoiceOver) keeps it:
    /// the page's view is still there. Whoever else has the keyboard keeps it, as in
    /// `shownPageTakesKeyboardNobodyHas`.
    func pageKeepsKeyboardAfterSubmit(in window: PrivateWindowModel) {
        guard let host = window.hostWindow else { return }
        let sidebar = window.sidebarID
        let ask = (pageKeyboardAsks[sidebar] ?? 0) + 1
        pageKeyboardAsks[sidebar] = ask
        // One claim a window: a second Return starts its own.
        submittedPageKeyboards[window.id]?.end()
        let claim = SubmittedPageKeyboard(ask: ask, focusRequest: window.addressFocusRequest)
        submittedPageKeyboards[window.id] = claim
        claim.watch()
        pageKeepsKeyboard(claim, in: window.id, host: host, looked: 0)
    }

    private func pageKeepsKeyboard(_ claim: SubmittedPageKeyboard, in windowID: UUID, host: NSWindow, looked: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (looked == 0 ? 0 : Self.pageKeyboardInterval)) { [weak self, weak host] in
            guard let self else { return claim.end() }
            guard let host, let window = self.privateWindows[windowID],
                  self.submittedPageKeyboardLooks(claim, in: window, host: host, looked: looked) else {
                return self.endSubmittedPageKeyboard(claim, in: windowID)
            }
            self.pageKeepsKeyboard(claim, in: windowID, host: host, looked: looked + 1)
        }
    }

    /// One look of a claim: the page is given the keyboard where it may be. False when the
    /// claim is over.
    private func submittedPageKeyboardLooks(_ claim: SubmittedPageKeyboard, in window: PrivateWindowModel, host: NSWindow, looked: Int) -> Bool {
        // A later change in the same window asks for itself.
        guard claim.ask == pageKeyboardAsks[window.sidebarID], !isCommandBarPresented, !sidebarFieldKeepsFocus else { return false }
        if DarniQuestions.shared.keepKeyboard(in: host) { return false }
        // What the person did since Return stands, wherever it left the keyboard.
        guard !claim.personActed, window.addressFocusRequest == claim.focusRequest else { return false }
        let engine = window.selectedTab.engine
        if Self.addressFieldHasKeyboard(in: host) {
            // By nobody's doing only in the Return's aftermath, and when the page's view went.
            guard looked < Self.submittedFieldLooks || claim.pageViewIsGone(from: host) else { return false }
            // Its dialog took the keyboard from the page so that Return and Esc reach its buttons.
            if engine.pagePrompts.permissionCovered { return false }
            window.keyboardReturnsToPage += 1
            window.addressBlurRequest += 1
            host.makeFirstResponder(nil)
            _ = (engine as? PageFocusing)?.focusPage()
        } else if Self.keyboardIsNobodys(in: host) {
            if engine.pagePrompts.permissionCovered { return false }
            _ = (engine as? PageFocusing)?.focusPage()
        } else if !ShortcutRouter.isWebContent(host.firstResponder) {
            return false
        }
        if let view = host.firstResponder as? NSView, ShortcutRouter.isWebContent(view) { claim.sees(pageView: view) }
        let next = looked + 1
        return next < Self.pageKeyboardAttempts || (engine.isLoading && next < Self.submittedPageKeyboardAttempts)
    }

    /// A claim is over: it watches nothing more, and its window has none.
    func endSubmittedPageKeyboard(_ claim: SubmittedPageKeyboard, in windowID: UUID) {
        claim.end()
        if submittedPageKeyboards[windowID] === claim { submittedPageKeyboards[windowID] = nil }
    }

    /// A private window's address field is being edited in `host`: its field editor is first responder.
    static func addressFieldHasKeyboard(in host: NSWindow) -> Bool {
        guard let editor = host.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSTextField else { return false }
        let placeholder = field.placeholderString ?? field.placeholderAttributedString?.string
        return placeholder == AddressFieldCopy.privateSidebarPlaceholder || placeholder == AddressFieldCopy.privateWindowPlaceholder
    }

    /// A Peek is open over the browser window `sidebar` names; never over a private window.
    private func peekCovers(_ sidebar: SidebarWindowID?) -> Bool {
        guard peekSession != nil else { return false }
        if let sidebar, privateWindows.values.contains(where: { $0.sidebarID == sidebar }) { return false }
        return showsPeek(in: sidebar)
    }

    /// The window a sidebar is in: a private window's own, a browser window's, and for the
    /// one window that has no id the key window. A closed browser window's sidebar has no
    /// window (nil), never the key one: what asks about a closed window gets nothing back.
    /// So this is not `openBrowserWindow(_:)`, which has no key-window fallback at all.
    func hostWindow(ofSidebar sidebar: SidebarWindowID?) -> NSWindow? {
        if let sidebar {
            if let window = privateWindows.values.first(where: { $0.sidebarID == sidebar }) { return window.hostWindow }
            if let ref = browserWindowRefs.first(where: { $0.id == sidebar }) { return ref.window }
        }
        return keyWindowProvider()
    }

    /// The engine of the page a sidebar's window shows; nil until it was loaded, and for an easel.
    private func shownEngine(inSidebar sidebar: SidebarWindowID?) -> (any WebEngine)? {
        if let sidebar, let window = privateWindows.values.first(where: { $0.sidebarID == sidebar }) {
            return window.selectedTab.engine
        }
        return focusedEngine(in: sidebar)
    }

    /// The frame on screen of the tile or row drawn for `id` in `window`'s sidebar, for a
    /// stop that is no row of the list's table. Read from the view when asked, so it is
    /// where the tile is now. Nil when none is drawn.
    func sidebarRowScreenFrame(_ id: UUID, in window: SidebarWindowID?) -> NSRect? {
        guard let view = sidebarRowAnchors[SidebarRowAnchorKey(window: window, id: id)]?.value, let host = view.window,
              !view.isHiddenOrHasHiddenAncestor else { return nil }
        let frame = host.convertToScreen(view.convert(view.bounds, to: nil))
        return frame.isEmpty ? nil : frame
    }

    /// The keyboard's stops in a browser window's sidebar that shows `rows`: the
    /// favourites of the window's profile as their grid lays them out, then the rows.
    func sidebarKeyboardStops(rows: [SidebarListRow], in window: SidebarWindowID?) -> SidebarKeyboardStops {
        let favorites = store.favorites(in: space(in: window).profileID).map(\.id)
        let grid = FavoritesGridLayout(itemCount: favorites.count,
                                       availableWidth: Double(sidebarListWidth(in: window) - 2 * SidebarMetrics.rowInset))
        return SidebarKeyboardStops(favorites: favorites, favoriteColumns: grid.columns, rows: rows.compactMap { row in
            guard case .item(let item, _) = row else { return nil }
            let expanded: Bool? = switch item.node.kind {
            case .folder: store.isFolderExpanded(item.id)
            case .tabGroup: store.isTabGroupExpanded(item.id)
            default: nil
            }
            return SidebarKeyboardStops.Row(id: item.id, depth: item.depth, isExpanded: expanded)
        })
    }

    /// Return on a row: what a click on it does. A tab, a split or an easel shows; a
    /// folder or a tab group opens or closes.
    func openSidebarRow(_ id: UUID, reduceMotion: Bool = false) {
        switch store.entry(withID: id) {
        case .tab: selectTab(id)
        case .split: selectSplit(id)
        case .easel: selectEasel(id)
        case .folder:
            setSidebarRowExpanded(id, !store.isFolderExpanded(id), reduceMotion: reduceMotion)
        case .tabGroup:
            setSidebarRowExpanded(id, !store.isTabGroupExpanded(id), reduceMotion: reduceMotion)
        case nil:
            // A favourite is a tab of its profile, in no space's outline.
            if store.tab(withID: id) != nil { selectTab(id) }
        }
    }

    /// → and ←: a folder or a tab group open or closed, at the disclosure's pace.
    /// Nothing for a row that is already so, or that does not open.
    func setSidebarRowExpanded(_ id: UUID, _ expanded: Bool, reduceMotion: Bool = false) {
        switch store.entry(withID: id) {
        case .folder:
            guard store.isFolderExpanded(id) != expanded else { return }
            SidebarListController.toggleDisclosure(isExpanded: !expanded, reduceMotion: reduceMotion) {
                store.toggleFolderExpanded(id)
            }
        case .tabGroup:
            guard store.isTabGroupExpanded(id) != expanded else { return }
            SidebarListController.toggleDisclosure(isExpanded: !expanded, reduceMotion: reduceMotion) {
                toggleTabGroupExpanded(id)
            }
        default:
            break
        }
    }

    /// What VoiceOver says for the row the keyboard is on.
    func sidebarRowAccessibilityLabel(_ id: UUID) -> String? {
        switch store.entry(withID: id) {
        case .tab(let tab): tab.displayTitle
        case .folder(let folder): folder.title
        case .tabGroup(let reference):
            "Tab group \(reference.group.displayName), \(TabGroup.countText(reference.group.tabs.count))"
        case .easel(let ref): easelTitle(for: ref)
        case .split(let split): "Split View: " + split.tabs.map(\.displayTitle).joined(separator: ", ")
        case nil: store.tab(withID: id)?.displayTitle
        }
    }

    /// "expanded" or "collapsed" for a folder or a tab group, as their rows say it.
    func sidebarRowAccessibilityValue(_ id: UUID) -> String? {
        switch store.entry(withID: id) {
        case .folder: store.isFolderExpanded(id) ? "expanded" : "collapsed"
        case .tabGroup: store.isTabGroupExpanded(id) ? "expanded" : "collapsed"
        default: nil
        }
    }

    /// View › Reveal Current Tab (Arc's `focusSidebar`): the keyboard on the row of the
    /// tab the key window shows, in a browser window or a private one. A hidden sidebar
    /// is shown first; its list takes the keyboard once it is there.
    func revealCurrentTabInSidebar() {
        let host = keyWindowProvider()
        let sidebar: SidebarWindowID?
        let row: UUID
        if let window = keyPrivateWindow {
            guard window.hasSidebar else { return }
            sidebar = window.sidebarID
            row = window.selectedTabID
        } else {
            sidebar = store.keyWindowID
            guard let selected = selectedItemID(in: sidebar) else { return }
            row = selected
        }
        if !isSidebarVisible(in: sidebar) { toggleSidebar() }
        holdKeyboardWhenListed(onSidebarRow: row, in: host, attempts: 10)
    }

    private func holdKeyboardWhenListed(onSidebarRow id: UUID, in window: NSWindow?, attempts: Int) {
        if holdKeyboard(onSidebarRow: id, in: window) || attempts <= 1 { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.holdKeyboardWhenListed(onSidebarRow: id, in: window, attempts: attempts - 1)
        }
    }

    /// Esc on a private window's row: the keyboard back in that window's page.
    func restorePageFocus(inPrivateWindow window: PrivateWindowModel) {
        DispatchQueue.main.async {
            _ = (window.selectedTab.engine as? PageFocusing)?.focusPage()
        }
    }
}
