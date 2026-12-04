import AppKit
import SidebarModel

/// The open editor of a tab group (its name and colour) and where it opens from.
struct TabGroupEditorRequest: Equatable {
    /// What the popover points at: the group's row in a space, or the
    /// group's own id for its row in the command bar.
    let anchorID: UUID
    let groupID: TabGroup.ID
}

/// A sidebar list's answer when asked to hold the keyboard on a row.
enum SidebarRowKeyboard: Equatable {
    /// The row is this list's, and the list's window now has the keyboard on it.
    case held
    case notMyRow
    /// The list is no longer on screen.
    case gone
}

/// What "Delete tab group?" is asked about: Delete Group…, or a close or a
/// move that takes the group's last tabs.
struct TabGroupDeletionQuestion: Equatable {
    var group: TabGroup
    /// The spaces that show the group now.
    var spaceCount: Int
    var reason: TabGroupDeleteConfirmation.Reason = .deleteGroup

    var title: String { TabGroupDeleteConfirmation.title(for: reason) }

    func message(syncOn: Bool) -> String {
        TabGroupDeleteConfirmation.message(for: reason, groupName: group.name, tabCount: group.tabs.count, spaceCount: spaceCount, syncOn: syncOn)
    }
}

/// What the person answered to "Delete tab group?".
struct TabGroupDeletionAnswer: Equatable {
    var delete: Bool
    var dontAskAgain = false
}

/// "Delete tab group?" while it waits for its answer: the question, and what the answer runs.
struct PendingTabGroupDeletion {
    let question: TabGroupDeletionQuestion
    let answer: (TabGroupDeletionAnswer) -> Void
}

/// Tab groups in the shell (Chrome's, docs/briefs/2026-11-17-chrome-features.md).
/// The store holds each group once (`SidebarStore+TabGroups`); a space shows
/// it through a row, so a tab of a group is one tab with one engine, whichever
/// spaces show it. Settings › General › Tab groups (`tabGroupsEnabled`, off
/// by default) decides only what the menus and the command bar offer: groups
/// made while it was on stay in the sidebar and keep working.
extension BrowserViewModel {

    // MARK: - Creating

    /// New Tab Group (the "+ New Tab" row's and the blank sidebar's menu) and
    /// Add Tab to New Group: a group in `spaceID` holding `tabIDs`, with its
    /// editor open so it can be named at once, as Chrome's is.
    /// A tab that was another group's last one asks first; nil is returned
    /// while that question is open, and after Cancel.
    @discardableResult
    func newTabGroup(in spaceID: Space.ID? = nil, containing tabIDs: [Tab.ID] = []) -> TabGroupReference? {
        guard tabGroupsEnabled else { return nil }
        var made: TabGroupReference?
        takingFromTabGroups(tabIDs) { [self] in made = makeTabGroup(in: spaceID, containing: tabIDs) }
        return made
    }

    private func makeTabGroup(in spaceID: Space.ID?, containing tabIDs: [Tab.ID]) -> TabGroupReference? {
        guard let reference = store.createTabGroup(in: spaceID, containing: tabIDs) else { return nil }
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        editTabGroup(reference.groupID, from: reference.id)
        // The page takes the keyboard back as the menu closes, and that
        // dismisses the editor's popover at once (seen on screen 2026-11-17).
        // Ask once more when focus has settled, if no editor is open by then.
        // That cannot tell a popover focus dismissed from one the person
        // closed in that time: either way the editor comes back, once.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tabGroupEditorSettleDelay) { [weak self] in
            guard let self, self.tabGroupEditor == nil,
                  self.store.tabGroup(withID: reference.groupID) != nil else { return }
            self.editTabGroup(reference.groupID, from: reference.id)
        }
        return reference
    }

    /// How long after a group is made its editor is asked for again
    /// (`newTabGroup`): past the menu's closing and the page's taking focus.
    static let tabGroupEditorSettleDelay: TimeInterval = 0.35

    /// Add Tab to Group ▸, Add Split to Group ▸, Move to Group ▸ and a drop on a group's row:
    /// the tab, or the split whole, joins the end of the group, in every
    /// space that shows it. False when it did not join, or has not yet: a
    /// tab that was another group's last one asks first.
    @discardableResult
    func addTab(_ tabID: UUID, toGroup groupID: TabGroup.ID) -> Bool {
        var joined = false
        takingFromTabGroups([tabID], to: .tabGroup(groupID)) { [self] in
            guard let group = store.tabGroup(withID: groupID),
                  store.moveItem(tabID, to: .tabGroup(groupID), index: group.members.count) else { return }
            joined = true
            revealTabGroup(groupID)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
            // The tab left the sidebar on screen: say where it went.
            if store.tabGroupReference(ofGroup: groupID) == nil {
                showToast("Added to “\(group.displayName)”", systemImage: "square.stack.3d.up.fill")
            }
        }
        return joined
    }

    /// A dragged selection dropped on a group's row: taken row by row. Each
    /// tab and each split that can go joins, in order; a row the group cannot
    /// take (a folder, a split of another profile) stays where it was.
    func addTabs(_ ids: [UUID], toGroup groupID: TabGroup.ID) {
        let tabs = store.entriesThatCanGo(ids, into: .tabGroup(groupID))
        guard !tabs.isEmpty else { return }
        takingFromTabGroups(tabs, to: .tabGroup(groupID)) { [self] in
            store.clearMultiSelection(in: store.keyWindowID)
            for id in tabs {
                let count = store.tabGroup(withID: groupID)?.members.count ?? 0
                store.moveItem(id, to: .tabGroup(groupID), index: count)
            }
            revealTabGroup(groupID)
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    /// Opens the group's row in the active space, so a tab that just joined shows.
    private func revealTabGroup(_ groupID: TabGroup.ID) {
        guard let row = store.tabGroupReference(ofGroup: groupID) else { return }
        setTabGroupExpanded(row.id, true)
    }

    /// Remove from Group: the tab, or the split whole, becomes a row of its own below the group's.
    func removeTabFromGroup(_ tabID: UUID, in window: SidebarWindowID? = nil) {
        let spaceID = space(in: window).id
        takingFromTabGroups([tabID]) { [self] in
            guard store.removeTabFromGroup(tabID, in: spaceID) else { return }
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    /// New Tab in Group: ⌘T's bar; the tab it opens joins the group.
    func newTab(inGroup groupID: TabGroup.ID) {
        guard store.tabGroup(withID: groupID) != nil else { return }
        newTab()
        commandBarNewTabGroupID = groupID
    }

    /// The command bar's new tab, when it was asked for by New Tab in Group.
    func joinCommandBarTabGroup(_ tabID: Tab.ID) {
        guard let groupID = commandBarNewTabGroupID, let group = store.tabGroup(withID: groupID) else { return }
        commandBarNewTabGroupID = nil
        guard store.personsGroupEdit({ store.moveItem(tabID, to: .tabGroup(groupID), index: group.members.count) }) else { return }
        revealTabGroup(groupID)
    }

    // MARK: - Open and closed

    /// A click on a group's row, and Collapse or Expand Group. Closed, the
    /// group shows none of its tabs: one that was selected in the row's
    /// space is deselected and the windows on that space show the blank
    /// page (the owner's choice, 2026-11-17; Chrome moves to the nearest tab
    /// outside the group instead). The tab keeps its page.
    func setTabGroupExpanded(_ referenceID: UUID, _ expanded: Bool) {
        store.setTabGroupExpanded(referenceID, expanded)
        if !expanded { loadSelectedIfNeeded() }
    }

    func toggleTabGroupExpanded(_ referenceID: UUID) {
        setTabGroupExpanded(referenceID, !store.isTabGroupExpanded(referenceID))
    }

    // MARK: - Showing

    /// The command bar's Tab Groups: what an empty ⌘T bar lists.
    var commandBarTabGroups: [TabGroupCommandBarRow] {
        guard commandBarCreatesNewTab, commandBarSiteSearch == nil, commandBarURLIntent == nil else { return [] }
        return TabGroupCommandBarRow.rows(in: store, query: commandBarText, enabled: tabGroupsEnabled)
    }

    /// The room the ⌘T bar keeps under it for Tab Groups, so a short window
    /// still holds the whole card. It does not follow the typing: the bar
    /// stays where it opened.
    var commandBarTabGroupsRoom: CGFloat {
        guard tabGroupsEnabled, commandBarCreatesNewTab else { return 0 }
        let rows = TabGroupCommandBarRow.rows(in: store, query: "", enabled: true)
        return CommandBarTabGroupsMetrics.height(CommandBarTabGroupsMetrics.layout(rows: rows, barWidth: commandBarWidth))
    }

    /// The chips of the groups the bar lists now, as they wrap across it.
    var commandBarTabGroupLayout: TabGroupChipLayout {
        CommandBarTabGroupsMetrics.layout(rows: commandBarTabGroups, barWidth: commandBarWidth)
    }

    /// A click on a group in the command bar: the active space shows it, at the top of Today.
    func addTabGroupToActiveSpace(_ groupID: TabGroup.ID) {
        guard case .success(let row) = store.addTabGroup(groupID) else { return }
        dismissCommandBar()
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
        sidebarRowReveal = SidebarReveal(id: row.id, serial: (sidebarRowReveal?.serial ?? 0) + 1)
    }

    /// Remove from This Space: the space's row goes. The group and its tabs
    /// stay for the other spaces and for the command bar; pages no space
    /// shows any more are closed.
    func removeTabGroupFromSpace(_ referenceID: UUID) {
        let tabs = store.tabGroupReference(withID: referenceID)?.group.tabs.map(\.id) ?? []
        guard store.removeTabGroupReference(referenceID) else { return }
        if tabGroupEditor?.anchorID == referenceID { tabGroupEditor = nil }
        releaseEngines(ofTabsNoLongerShown: tabs)
        loadSelectedIfNeeded()
    }

    private func releaseEngines(ofTabsNoLongerShown tabs: [Tab.ID]) {
        for id in tabs where store.tab(withID: id) == nil { releaseEngine(for: id) }
        reconcileEngineOwnership()
    }

    // MARK: - Editing

    /// Opens the editor (name field and colour dots) from `anchorID`'s row.
    func editTabGroup(_ groupID: TabGroup.ID, from anchorID: UUID) {
        guard store.tabGroup(withID: groupID) != nil else { return }
        tabGroupEditor = TabGroupEditorRequest(anchorID: anchorID, groupID: groupID)
    }

    /// Return in the editor's name field: the edit ends (the name is saved as it is typed).
    /// When the editor opened from a group's row in the sidebar, the keyboard stays on that
    /// row, as after a rename in Arc. Until 1741 it went to the page: the editor is a popover,
    /// and when it closed its window's first responder was still the page, so what was typed
    /// next went into the page.
    func endTabGroupEditingByReturn(anchorID: UUID, fromSidebarRow: Bool) {
        guard tabGroupEditor?.anchorID == anchorID else { return }
        tabGroupEditor = nil
        if fromSidebarRow { holdKeyboard(onSidebarRow: anchorID) }
    }

    /// The keyboard on a sidebar row: the list that shows the row takes it from the page.
    /// False when no list on screen has the row. `window` asks only the list in that window
    /// (the one a rename was typed in): two windows can show the same space.
    @discardableResult
    func holdKeyboard(onSidebarRow id: UUID, in window: NSWindow? = nil) -> Bool {
        var held = false
        sidebarRowKeyboardHolders = sidebarRowKeyboardHolders.filter { holder in
            guard !held else { return true }
            switch holder(id, window) {
            case .held: held = true
            case .notMyRow: break
            case .gone: return false
            }
            return true
        }
        return held
    }

    // MARK: - Ungroup and delete

    /// Ungroup: the tabs become plain tabs where the group's row is in the
    /// active space (at the top of its Today when it does not show the
    /// group), and the group is gone from every space.
    func ungroupTabGroup(_ groupID: TabGroup.ID) {
        if store.tabGroupReference(ofGroup: groupID) == nil {
            // From the command bar: the tabs land in the space on screen.
            guard case .success = store.addTabGroup(groupID) else { return }
        }
        guard store.ungroupTabGroup(groupID, in: store.activeSpaceID) != nil else { return }
        if tabGroupEditor?.groupID == groupID { tabGroupEditor = nil }
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
    }

    /// Delete Group: asks first (Chrome's "Delete tab group?") unless
    /// "Don't ask again" was ticked, then closes the group's tabs everywhere.
    func requestTabGroupDeletion(_ groupID: TabGroup.ID) {
        guard let group = store.tabGroup(withID: groupID) else { return }
        askTabGroupDeletion(of: group, reason: .deleteGroup) { [weak self] delete in
            if delete { self?.deleteTabGroup(groupID) }
        }
    }

    /// The one question, for Delete Group and for a group's last tab: `then`
    /// gets true when the group may go. "Don't ask again" is remembered for
    /// both, and once it is ticked nothing is asked.
    ///
    /// It is a Darni prompt over the key window (`TabGroupDeletionPrompt`),
    /// not the system's alert (owner: everything looks Darni). Nothing waits
    /// inside this call: the answer comes later, through
    /// `answerPendingTabGroupDeletion`, and `then` runs then. The alert was
    /// modal, and one run from a drop never came up at all: a group's only
    /// member dragged out moved nowhere and asked nothing (seen on screen,
    /// 2026-12-04). One question at a time: a new one takes the place of one
    /// not yet answered, and that one counts as cancelled.
    private func askTabGroupDeletion(of group: TabGroup, reason: TabGroupDeleteConfirmation.Reason, then: @escaping (Bool) -> Void) {
        guard asksBeforeDeletingTabGroup else { return then(true) }
        let question = TabGroupDeletionQuestion(group: group, spaceCount: store.spaces(showingTabGroup: group.id).count, reason: reason)
        let settle: (TabGroupDeletionAnswer) -> Void = { [weak self] answer in
            if answer.delete, answer.dontAskAgain { self?.asksBeforeDeletingTabGroup = false }
            then(answer.delete)
        }
        if let answerTabGroupDeletion { return settle(answerTabGroupDeletion(question)) }
        answerPendingTabGroupDeletion(delete: false)
        pendingTabGroupDeletion = PendingTabGroupDeletion(question: question, answer: settle)
    }

    /// The question to show: the one that waits, while its group is still
    /// there. A group that went meanwhile (an extension ended it, another Mac
    /// deleted it) takes its question down with it.
    var shownTabGroupDeletionQuestion: TabGroupDeletionQuestion? {
        guard let question = pendingTabGroupDeletion?.question, store.tabGroup(withID: question.group.id) != nil else { return nil }
        return question
    }

    /// Cancel or Delete Group on the question that is up. What it was asked
    /// for runs now, or never.
    func answerPendingTabGroupDeletion(delete: Bool, dontAskAgain: Bool = false) {
        guard let pending = pendingTabGroupDeletion else { return }
        pendingTabGroupDeletion = nil
        pending.answer(TabGroupDeletionAnswer(delete: delete, dontAskAgain: delete && dontAskAgain))
    }

    // MARK: - The last tab

    /// Before an action that takes `ids` out of their tab groups: a close or
    /// an archive (`closing`), or a move out (Remove from Group, a drag, a
    /// pin, another group, another space; `destination` is where they go).
    /// When that would leave a group without a tab the person is asked
    /// first, as in Chrome: "Close tab and delete group?", or "Remove tab and
    /// delete group?" for a move. Cancel: `run` is not called, so the tab and
    /// the group are untouched. Delete Group, or "Don't ask again" ticked
    /// earlier: `run` gets the groups to delete once the tabs have gone
    /// (`deleteTabGroupsLeftEmpty`). An action that empties no group runs at once.
    ///
    /// Several groups are asked about one after the other. Returns whether
    /// `run` was called before this returned: false while a question is up
    /// (`run` follows its answer), and after Cancel.
    @discardableResult
    func confirmEmptyingTabGroups(
        byTaking ids: [UUID],
        to destination: SidebarStore.ItemParent? = nil,
        closing: Bool,
        then run: @escaping (_ emptied: [TabGroup.ID]) -> Void
    ) -> Bool {
        let groups = store.tabGroupsEmptied(byTaking: ids, to: destination)
        guard !groups.isEmpty, asksBeforeDeletingTabGroup else {
            run(groups.map(\.id))
            return true
        }
        var ran = false
        func ask(_ rest: ArraySlice<TabGroup>) {
            guard let next = rest.first else {
                ran = true
                return run(groups.map(\.id))
            }
            // As the group is now: an earlier answer may have changed nothing, but time has passed.
            guard let group = store.tabGroup(withID: next.id) else { return ask(rest.dropFirst()) }
            // Tabs, not rows: a split is its panes ("Close tabs and delete group?").
            let count = store.tabCount(of: ids, inTabGroup: group.id)
            askTabGroupDeletion(of: group, reason: closing ? .closingLastTabs(count) : .removingLastTabs(count)) { delete in
                if delete { ask(rest.dropFirst()) }
            }
        }
        ask(groups[...])
        return ran
    }

    /// Runs `action`, which takes `ids` out of their tab groups, once
    /// `confirmEmptyingTabGroups` allows it, then deletes the groups it left empty.
    @discardableResult
    func takingFromTabGroups(
        _ ids: [UUID],
        to destination: SidebarStore.ItemParent? = nil,
        closing: Bool = false,
        _ action: @escaping () -> Void
    ) -> Bool {
        confirmEmptyingTabGroups(byTaking: ids, to: destination, closing: closing) { [weak self] emptied in
            // The person's own drag or menu choice (tab/116: only these reach an extension's group).
            if let store = self?.store { store.personsGroupEdit { action() } } else { action() }
            self?.deleteTabGroupsLeftEmpty(emptied)
        }
    }

    /// After the action: each group the person agreed to delete goes, from
    /// every space, if it now has no tab. One that still has a tab (the page
    /// said Stay, the move was refused) is left as it is.
    func deleteTabGroupsLeftEmpty(_ ids: [TabGroup.ID]) {
        for id in ids where store.tabGroup(withID: id)?.tabs.isEmpty == true { deleteTabGroup(id) }
    }

    func deleteTabGroup(_ groupID: TabGroup.ID) {
        guard store.tabGroup(withID: groupID) != nil else { return }
        if tabGroupEditor?.groupID == groupID { tabGroupEditor = nil }
        let closed = store.deleteTabGroup(groupID)
        closed.forEach(releaseEngine(for:))
        reconcileEngineOwnership()
        loadSelectedIfNeeded()
    }
}
