import Foundation
import SidebarModel

/// What an extension's tab requests may do to the window (`ExtensionFocusGate`,
/// `ExtensionBlankTabs`, `ExtensionTabRate`). The Chromium host answers the
/// engine; the decisions and the sidebar changes are made here, where the
/// model's tests reach them.
extension BrowserViewModel {
    /// What became of an extension's wish to have a tab in front.
    enum ExtensionTabShowing: Equatable {
        /// The tab is selected in the space on screen.
        case onScreen
        /// The space on screen stayed; the tab is now the selected tab of its own space.
        case inItsSpace(ExtensionFocusGate.Refusal)
        /// The tab cannot be its space's selection (`SidebarStore.selectTabInItsSpace`).
        case unavailable
    }

    /// A key or a mouse button went down in one of Darni's windows.
    func noteUserInput(at now: Date = Date()) {
        extensionFocusGate.noteUserInput(at: now)
        // Kept, not spent: other apps' commands wait for 2 s without input (`ScriptFocusRule`).
        lastPersonInput = now
        lastPersonAct = now
        // The user is at Darni: the next window opened behind while they are away bounces the Dock icon again.
        extensionWindowAttentionRequested = false
    }

    /// Whether a program may bring the space `target` on screen now.
    func programMayShow(space target: Space.ID, source: ExtensionFocusGate.Source, at now: Date = Date()) -> ExtensionFocusGate.Verdict {
        guard let profile = store.space(withID: target)?.profileID else { return .stay(.otherProfile) }
        return programMayFocus(target, profile: profile, from: store.activeSpaceID, source: source, at: now)
    }

    /// Whether a program may bring a Little Arc window in front of the window
    /// that is key now. `newWindow`: the program has just made it (`windows.create`).
    func programMayShow(littleArc record: LittleArcWindow, source: ExtensionFocusGate.Source, newWindow: Bool = false,
                        at now: Date = Date()) -> ExtensionFocusGate.Verdict {
        programMayFocus(record.id, profile: record.profileID, from: keyLittleArcID ?? store.activeSpaceID, source: source,
                        newWindow: newWindow, at: now)
    }

    /// `target` and `shown` are what extensions see as windows: a space, or a
    /// Little Arc window. The loop breaker's trip is logged once, and said
    /// once in a toast.
    private func programMayFocus(_ target: UUID, profile: Profile.ID, from shown: UUID, source: ExtensionFocusGate.Source,
                                 newWindow: Bool = false, at now: Date) -> ExtensionFocusGate.Verdict {
        guard target != shown else { return .follow }
        let sameProfile = store.owningProfileID(of: profile) == store.activeOwningProfileID
        let trips = extensionFocusGate.trips
        let verdict = extensionFocusGate.decide(from: shown, to: target, source: source, sameProfile: sameProfile,
                                                newWindow: newWindow, at: now)
        if extensionFocusGate.trips != trips {
            // Ids only: standard error belongs to whoever started the process.
            let what = newWindow ? "brought new windows forward or switched between the same spaces" : "switched between the same spaces"
            let line = "loop breaker: programs \(what) more than \(ExtensionFocusGate.loopReturns) times in "
                + "\(Int(ExtensionFocusGate.loopWindow)) s (last: \(shown.uuidString.prefix(8)) -> \(target.uuidString.prefix(8))); "
                + "no extension or page moves the window for \(Int(ExtensionFocusGate.loopPause)) s"
            extensionFocusLog.append(line)
            StandardError.write("[ReArc] \(line)\n")
            showToast(newWindow ? "Stopped extensions bringing windows to the front" : "Stopped pages and extensions switching spaces",
                      systemImage: "hand.raised")
        }
        return verdict
    }

    // MARK: Windows an extension makes

    /// Where `windows.create` by `extensionID` opens a tab instead of a Little
    /// Darni window (`ExtensionTabPlacement.resolve`'s `windowTabSpace`): the
    /// space on screen, when the extension's Open New Windows as Tabs is on and
    /// a browser window has the keyboard (`extensionWindowFocus == .space`). Nil
    /// while a Little Darni or a private window has it, including a private
    /// window's own extension popup (`keyPrivateWindowID`): neither is a space,
    /// and a private window's pages are not the profile's to add to.
    func extensionWindowTabSpace(for extensionID: String) -> Space.ID? {
        guard extensions.windowsAsTabs.isOn(extensionID), extensionWindowFocus == .space else { return nil }
        return store.activeSpaceID
    }

    /// Puts a tab the shell just opened for `request` in `space` into the
    /// extension window it belongs to (`ExtensionSpaceWindows`): a new one for
    /// `windows.create`; the one `window` names (`tabs.create({windowId})`);
    /// or, for the current window (`windowId` 0), the one holding the tab on
    /// screen in `space`, as Chrome adds to the focused window. Otherwise it
    /// is a tab of the space's own window.
    func fileExtensionTab(_ tab: Tab.ID, for request: ExtensionTabRequest, in space: Space.ID, window: UUID?) {
        if request.kind == .createWindow {
            extensionSpaceWindows.open(tab: tab, in: space)
        } else if let window, let named = extensionSpaceWindows.window(withID: window), named.space == space {
            extensionSpaceWindows.add(tab: tab, to: named.id)
        } else if request.windowID == 0, space == store.activeSpaceID, extensionWindowFocus == .space,
                  let shown = store.selectedTab(inSpace: space)?.id, shown != tab,
                  let current = extensionSpaceWindows.window(containing: shown), current.space == space {
            extensionSpaceWindows.add(tab: tab, to: current.id)
        }
    }

    /// A tab an extension's `windows.create` just made in the space on screen
    /// (Open New Windows as Tabs, security merge review of dbdb0c55..f430d496): it
    /// is selected only when the person's own key or click started it, as the
    /// Little Darni window it replaces would have come forward (FX-02,
    /// `ExtensionFocusGate.mayTakeSelection`). Otherwise it stays unselected: the
    /// person's tab stays on screen, and the new tab is still the active tab of
    /// the extension's own window (`ExtensionSpaceWindows`), as the engine needs.
    @discardableResult
    func extensionWindowTabShown(_ id: Tab.ID, at now: Date = Date()) -> ExtensionTabShowing {
        guard store.tab(withID: id) != nil else { return .unavailable }
        guard store.spaceContaining(tabID: id) == store.activeSpaceID, extensionFocusGate.mayTakeSelection(at: now) else {
            return .inItsSpace(.noUserInput)
        }
        asProgram { selectTab(id) }
        return .onScreen
    }

    /// Forgets the tabs that left the space of the extension window they were in.
    func pruneExtensionSpaceWindows() {
        guard !extensionSpaceWindows.windows.isEmpty else { return }
        var windows = extensionSpaceWindows
        windows.prune { store.spaceContaining(tabID: $0) }
        if windows != extensionSpaceWindows { extensionSpaceWindows = windows }
    }

    /// Shows the Little Darni window an extension made with `windows.create`
    /// (security RC-2026.1122.1231 FX-02). It is asked for like any other move
    /// of the window: it comes to the front and takes the keyboard only when
    /// the extension belongs to the profile on screen and the user's own key
    /// or click started it, and the loop breaker counts it. Otherwise it opens
    /// behind the window in front, and a notice with a Show button says so in
    /// every browser window until the user answers it
    /// (`noteExtensionWindowBehind`): the extension's sign-in or permission
    /// question would be lost without one. When the loop breaker has just
    /// tripped its toast says why, and the notice still counts the window.
    ///
    /// The engine asks for every such window as an active one and does not
    /// pass on `focused: false`, so a window that asked to stay behind comes
    /// forward too when the user started it.
    @discardableResult
    func presentExtensionLittleArc(_ record: LittleArcWindow, by extensionID: String, at now: Date = Date()) -> ExtensionFocusGate.Verdict {
        let verdict = programMayShow(littleArc: record, source: .extensionRequest, newWindow: true, at: now)
        requestLittleArcWindow(record.id, inFront: verdict == .follow)
        if verdict != .follow { noteExtensionWindowBehind(record.id, by: extensionID) }
        return verdict
    }

    /// The extension's name as a toast says it: one line, clipped, since the
    /// extension chose it. "An extension" when no tab has shown its action yet.
    func extensionToastName(_ extensionID: String) -> String {
        let name = (extensions.name(of: extensionID) ?? "")
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        guard !name.isEmpty else { return "An extension" }
        return name.count > 32 ? name.prefix(31) + "…" : name
    }

    /// An extension made `id` its window's active tab: `tabs.update({active:
    /// true})`, `windows.update({focused: true})` on the tab's window, or a
    /// new tab that asked to be active (`newlyOpened`). In the space on screen
    /// the tab is selected, as before. In another space it is brought forward
    /// only when the user started it; otherwise it becomes that space's
    /// selected tab and the window stays where it is.
    @discardableResult
    func extensionActivatedTab(_ id: Tab.ID, newlyOpened: Bool = false, at now: Date = Date()) -> ExtensionTabShowing {
        guard store.tab(withID: id) != nil else { return .unavailable }
        let target = store.spaceContaining(tabID: id)
        // A favorite is in no space: it is on screen in every space of its profile.
        let onScreen = target.map { $0 == store.activeSpaceID } ?? (store.favoriteOwner(of: id) == store.activeProfileID)
        if !onScreen {
            guard let target else { return .unavailable }
            if case .stay(let refusal) = programMayShow(space: target, source: .extensionRequest, at: now) {
                return store.selectTabInItsSpace(id) ? .inItsSpace(refusal) : .unavailable
            }
        }
        asProgram {
            if newlyOpened {
                if let target, target != store.activeSpaceID { store.selectSpace(target) }
                selectTab(id)
            } else {
                revealTab(id)
            }
        }
        return .onScreen
    }

    /// A tab the engine made for a page (popup, target=_blank) that takes
    /// focus: selected in its space, which comes on screen unless the loop
    /// breaker is holding the window still.
    func selectPageOpenedTab(_ id: Tab.ID, in space: Space.ID?, at now: Date = Date()) {
        if let space, space != store.activeSpaceID {
            if case .stay = programMayShow(space: space, source: .pageOpenedTab, at: now) {
                store.selectTabInItsSpace(id)
                return
            }
            store.selectSpace(space)
        }
        // The page's own doing (a popup, target=_blank): the tab it takes the screen from keeps its video in its strip.
        asProgram { selectTab(id) }
    }

    // MARK: Blank tabs

    private func isUnusedBlankTab(_ id: Tab.ID) -> Bool {
        store.tab(withID: id)?.url.absoluteString == "about:blank"
    }

    /// Why the shell will not open the tab an extension asked for in `space`,
    /// or nil when it will: an extension that asked for more than
    /// `ExtensionTabRate.limit` tabs and windows in `ExtensionTabRate.window`
    /// seconds gets no more for now, and one that already holds
    /// `ExtensionBlankTabs.limit` blank tabs it never used gets no more blank
    /// ones. Asked once for each request: asking counts it.
    func extensionTabRefusal(for request: ExtensionTabRequest, in space: Space.ID, at now: Date = Date()) -> String? {
        guard let profile = store.space(withID: space)?.profileID else { return nil }
        if let refusal = extensionRateRefusal(for: request, profile: profile, at: now) { return refusal }
        guard request.isForBlankTab, !request.extensionID.isEmpty else { return nil }
        let unused = extensionBlankTabs.unused(for: request.extensionID, in: profile, stillBlank: isUnusedBlankTab)
        guard unused >= ExtensionBlankTabs.limit else { return nil }
        return "extension \(request.extensionID) already has \(unused) blank tabs it has not used"
    }

    /// The same for a window (`windows.create`, a Little Darni window of
    /// `profile`): it counts towards the same cap as the extension's tabs.
    func extensionWindowRefusal(for request: ExtensionTabRequest, profile: Profile.ID, at now: Date = Date()) -> String? {
        extensionRateRefusal(for: request, profile: profile, at: now)
    }

    // MARK: The rate cap

    /// Counts the request (security RC-2026.1122.1231 FX-01). Over the cap it
    /// is declined; the first of a burst is logged once and said once in a
    /// toast that names the extension. A request without an extension's id
    /// shares one count in its profile.
    private func extensionRateRefusal(for request: ExtensionTabRequest, profile: Profile.ID, at now: Date) -> String? {
        guard case .decline(let firstOfBurst) = extensionTabRate.ask(by: request.extensionID, in: profile, at: now) else { return nil }
        let reason = "extension \(request.extensionID) asked for more than \(ExtensionTabRate.limit) tabs or windows in "
            + "\(Int(ExtensionTabRate.window)) s"
        if firstOfBurst {
            // Ids only: standard error belongs to whoever started the process.
            let line = "tab rate cap: \(reason) (profile \(profile.uuidString.prefix(8))); its requests fail until it slows down"
            extensionTabRateLog.append(line)
            StandardError.write("[ReArc] \(line)\n")
            showToast("\(extensionToastName(request.extensionID)) tried to open many tabs; Darni stopped it", systemImage: "hand.raised")
        }
        return reason
    }

    /// The tab the shell opened for `request`.
    func noteExtensionOpenedTab(_ id: Tab.ID, for request: ExtensionTabRequest, in space: Space.ID) {
        guard request.isForBlankTab, !request.extensionID.isEmpty, let profile = store.space(withID: space)?.profileID else { return }
        extensionBlankTabs.opened(id, by: request.extensionID, in: profile)
    }
}
