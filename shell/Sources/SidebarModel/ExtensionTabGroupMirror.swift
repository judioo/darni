import Foundation

/// tab/116 (engine ABI 1.81 `extension_tab_groups_host`; security PRE-extension-tab-groups.md):
/// an extension's tab group shown as a Darni tab group, and the person's edits told back.
///
/// - An extension's group becomes a Darni group in the space that holds its first tab, marked with
///   the extension's ID (`TabGroup.extensionOwnerID`): local only, held back from sync until the
///   person shares or pins it (the handover).
/// - Its title is cleaned (`ExtensionTabGroupText.title`), its colour is one of Chromium's nine
///   mapped by index (anything else grey). Once the person renames the group, the extension's later
///   titles are not shown (its call still succeeds in the engine).
/// - Created, updated, a tab joining and a tab leaving count against a budget per extension (30 in
///   10 s, one toast per burst), checked before the sidebar changes; past it the event is dropped.
///   A group's end is never dropped: it gives the rows back.
/// - Every string from the engine is untrusted: the title is cleaned and capped before it is
///   shown, and an event whose extension ID is not one is dropped.
/// - Only the person's own drag or menu choice (`SidebarStore.personsGroupEdit`) moves a tab into
///   or out of an extension's group for the engine.
/// - Nothing an extension does selects a tab, switches space or brings a window forward. Closing
///   is not applied while the group holds the tab or split that any window shows, the key window
///   or one behind it (`setCollapsed`), so an extension cannot blank the person's page.
/// - A split stays together (owner, 2026-12-03). An extension can't group one pane of a split, or
///   a pinned tab: the engine refuses the call at the API when it has `extension_tab_group_ask`
///   (tab/122), and this mirror refuses to show the join in any case (the second line, for an
///   engine without it). It can't make a split. On an engine without the hook its `tabs.ungroup`
///   of one pane ends the split: the named pane leaves, the others stay in the group as plain
///   tabs, and a page stays on screen.
/// - A tab the shell does not list in a space (a Little Darni window, a private window's tab) is
///   not mapped: its group is shown nowhere in the sidebar.
/// - The person's edits (rename, colour, open or closed, a tab in or out, ungroup or delete, the
///   handover) go back as commands. Engine events applied here send nothing back (no echo).
public final class ExtensionTabGroupMirror {
    public struct Event: Equatable, Sendable {
        public enum Kind: UInt32, Sendable { case created = 0, updated, removed, tabJoined, tabLeft }
        public var kind: Kind
        public var group: Int32
        /// The shell's tab for kinds 3 and 4; nil when the engine's tab is none of the sidebar's.
        public var tab: Tab.ID?
        public var title: String
        public var color: UInt32
        public var collapsed: Bool
        public var extensionID: String

        public init(kind: Kind, group: Int32, tab: Tab.ID? = nil, title: String = "", color: UInt32 = 0,
                    collapsed: Bool = false, extensionID: String) {
            self.kind = kind
            self.group = group
            self.tab = tab
            self.title = title
            self.color = color
            self.collapsed = collapsed
            self.extensionID = extensionID
        }
    }

    public enum Command: Equatable, Sendable {
        /// title nil: unchanged; color -1, collapsed -1: unchanged.
        case setProperties(group: Int32, title: String?, color: Int32, collapsed: Int32)
        /// A tab into a group, or out of its group (-1).
        case setTab(Tab.ID, group: Int32)
        /// The group ends for its extension (handover, ungroup, delete).
        case remove(group: Int32)
    }

    private struct Shown: Equatable {
        var name: String
        var color: TabGroupColor
        var expanded: Bool
        var tabs: Set<Tab.ID>
    }

    private let store: SidebarStore
    private let send: (Command) -> Void
    /// Once per burst past the budget, with the extension's ID.
    private let toast: (String) -> Void
    private let now: () -> Date
    /// A join the engine made and this mirror did not show: the engine now says the tab is in
    /// the group and the sidebar does not (an engine without the ask, or the person pinned or
    /// split the tab between the engine's question and its event). Once per tab, for the log.
    /// The shell never moves the tab for the engine to put that right (security, tab/122 ruling 4).
    public var onJoinNotShown: ((Tab.ID, ExtensionTabGroupAnswer) -> Void)?
    private var notShown: Set<Tab.ID> = []
    private var rate = ExtensionEventRate()
    /// Engine group -> Darni group, and what the person last saw of it.
    private var mapped: [Int32: TabGroup.ID] = [:]
    private var shown: [Int32: Shown] = [:]
    /// Created in the engine, waiting for its first tab the sidebar lists.
    private var pending: [Int32: Event] = [:]
    private var personNamed: Set<Int32> = []
    private var applying = false

    public init(store: SidebarStore, send: @escaping (Command) -> Void, toast: @escaping (String) -> Void,
                now: @escaping () -> Date = Date.init) {
        self.store = store
        self.send = send
        self.toast = toast
        self.now = now
        store.onExtensionGroupsMayHaveChanged = { [weak self] in self?.storeChanged() }
        // The handover clears the mark after its own mutation is told: caught here.
        store.onExtensionGroupHandedOver = { [weak self] groupID, _ in self?.handedOver(groupID) }
    }

    /// The Darni group shown for an engine group (tests and the self-test).
    public func darniGroup(for group: Int32) -> TabGroup.ID? { mapped[group] }

    public func handle(_ event: Event) {
        // Untrusted: an ID that is not an extension's (32 letters a to p) is dropped.
        guard ExtensionTabGroupText.isExtensionID(event.extensionID) else { return }
        switch event.kind {
        case .created, .updated, .tabJoined, .tabLeft:
            let admitted = rate.admit(event.extensionID, at: now())
            if admitted.firstRefusal { toast(event.extensionID) }
            guard admitted.allowed else { return }
            switch event.kind {
            case .created: pending[event.group] = event
            case .updated: apply { self.update(event) }
            case .tabJoined: apply { self.join(event) }
            default: apply { self.leave(event) }
            }
        case .removed:
            apply { self.remove(event.group) }
        }
    }

    // MARK: - Engine events

    private func apply(_ body: () -> Void) {
        applying = true
        body()
        applying = false
        refreshShown()
    }

    /// A tab an extension may put in its group here: a Today tab of a space, or one of its own
    /// groups. Never a pinned tab, nor one of the person's own groups (those are never the
    /// extension's to take), nor one pane of a split (security E-1: the pane stays in its split,
    /// and the extension takes no tab it did not name).
    private func takeable(_ tabID: Tab.ID) -> Bool {
        // The same answer the engine is given (tab/122), so the two lines cannot differ.
        guard store.extensionTabGroupAnswer(forTab: tabID, action: .join) == .allow else { return false }
        if let holder = store.tabGroupID(holding: tabID) {
            return store.tabGroup(withID: holder)?.extensionOwnerID != nil
        }
        guard store.spaceContaining(tabID: tabID) != nil, let tab = store.tab(withID: tabID) else { return false }
        return tab.kind == .today
    }

    private func join(_ event: Event) {
        guard let tabID = event.tab else { return }
        guard takeable(tabID) else {
            let answer = store.extensionTabGroupAnswer(forTab: tabID, action: .join)
            if answer != .allow, notShown.insert(tabID).inserted { onJoinNotShown?(tabID, answer) }
            return
        }
        if let groupID = mapped[event.group], let group = store.tabGroup(withID: groupID) {
            guard store.tabGroupID(holding: tabID) != groupID, group.extensionOwnerID != nil else { return }
            // The other way to hide a page: its tab joins a group that is closed. `moveItem`
            // opens the group for the key window's selected tab; a window behind that shows the
            // tab gets the same (`setCollapsed`'s rule: the windows share one store).
            let shownIn = Set(store.shownInWindows.filter { $0.itemID == tabID }.map(\.spaceID))
            guard store.moveItem(tabID, to: .tabGroup(groupID), index: group.members.count) else { return }
            for place in store.tabGroupPlaces(of: groupID) where shownIn.contains(place.spaceID) {
                store.setTabGroupExpanded(place.referenceID, true)
            }
            return
        }
        guard let created = pending.removeValue(forKey: event.group) else { return }
        let space = store.spaceContaining(tabID: tabID)
        let selected = store.selectedItemID
        guard let reference = store.createTabGroup(name: ExtensionTabGroupText.title(created.title),
                                                   color: ExtensionTabGroupText.color(chromiumIndex: created.color),
                                                   in: space, containing: [tabID], extensionOwnerID: created.extensionID) else { return }
        mapped[event.group] = reference.groupID
        if created.collapsed { setCollapsed(event.group, true) }
        // No focus: the extension never changes the person's selection.
        if store.selectedItemID != selected, let selected { store.selectedItemID = selected }
    }

    private func leave(_ event: Event) {
        guard let tabID = event.tab, let groupID = mapped[event.group], store.tabGroupID(holding: tabID) == groupID else { return }
        if let splitID = store.paneSplitID(of: tabID), let split = store.split(withID: splitID) {
            // One pane of a split the person made in this group (security E-3; only an engine
            // without the ask sends this, the others refuse the ungroup at the API). A split
            // cannot be half in a group: it ends, the named pane leaves, the others stay as
            // plain tabs of the group. A split on screen leaves a page on screen: a pane that is
            // still a row, the focused one first. Never blank, never another space.
            let wasSelected = store.selectedItemID == splitID
            let remembered = store.selectionBySpace.filter { $0.value == splitID }.map(\.key)
            guard store.unsplit(splitID) else { return }
            _ = store.removeTabFromGroup(tabID)
            let next = split.focusTabID != tabID ? split.focusTabID : split.tabs.first(where: { $0.id != tabID })?.id
            if wasSelected, let next { store.selectedItemID = next }
            for space in remembered { store.selectionBySpace[space] = next }
            return
        }
        _ = store.removeTabFromGroup(tabID)
    }

    private func update(_ event: Event) {
        if var created = pending[event.group] {
            // Not shown yet: the first tab will show the latest state.
            created.title = event.title
            created.color = event.color
            created.collapsed = event.collapsed
            pending[event.group] = created
            return
        }
        guard let groupID = mapped[event.group], store.tabGroup(withID: groupID)?.extensionOwnerID != nil else { return }
        if !personNamed.contains(event.group) {
            store.renameTabGroup(groupID, to: ExtensionTabGroupText.title(event.title))
        }
        store.setTabGroupColor(ExtensionTabGroupText.color(chromiumIndex: event.color), for: groupID)
        setCollapsed(event.group, event.collapsed)
    }

    /// An extension's collapse and the windows (security E-2). The windows share one store, and
    /// the key window's selection is only one of the pages on screen, so the question is asked
    /// of every window (`shownInWindows`): while any of them shows a row of the group, the
    /// collapse is not applied. A window behind does what the key window always did: the group
    /// stays open, in every space that shows it, and each window keeps its page. Nothing is
    /// told back, so the engine holds the group closed and a later collapse, once no window
    /// shows a row of it, goes through.
    /// - A row is a tab or a split: a selected split's id is the split's, not a tab's.
    /// - Closing it in the other windows' spaces only was not chosen: the group has one open or
    ///   closed state for its extension, and the key window's rule was the whole group's already.
    /// - A space that no window shows holds nothing open. If it remembers a row of the group,
    ///   it shows nothing when it comes back, as when the person closes the group from elsewhere.
    private func setCollapsed(_ group: Int32, _ collapsed: Bool) {
        guard let groupID = mapped[group], let model = store.tabGroup(withID: groupID) else { return }
        if collapsed {
            let rows = Set(model.members.map(\.id)).union(model.tabs.map(\.id))
            guard !store.shownInWindows.contains(where: { $0.itemID.map(rows.contains) ?? false }) else { return }
        }
        for place in store.tabGroupPlaces(of: groupID) {
            store.setTabGroupExpanded(place.referenceID, !collapsed)
        }
    }

    private func remove(_ group: Int32) {
        pending[group] = nil
        personNamed.remove(group)
        guard let groupID = mapped.removeValue(forKey: group) else { return }
        shown[group] = nil
        // (`ungroupTabGroup` leaves a split whole, as a split row at the group's place.)
        // Handed over already: the person's group stays as it is.
        guard let model = store.tabGroup(withID: groupID), model.extensionOwnerID != nil else { return }
        // The extension ended its group: its tabs stay, as plain tabs, with no "delete group?".
        if model.tabs.isEmpty {
            store.deleteTabGroup(groupID)
        } else {
            store.ungroupTabGroup(groupID)
        }
    }

    // MARK: - The person's edits

    private func handedOver(_ groupID: TabGroup.ID) {
        guard let group = mapped.first(where: { $0.value == groupID })?.key else { return }
        mapped[group] = nil
        shown[group] = nil
        personNamed.remove(group)
        send(.remove(group: group))
    }

    private func storeChanged() {
        guard !applying else { return }
        for (group, groupID) in mapped {
            let before = shown[group]
            guard let model = store.tabGroup(withID: groupID), model.extensionOwnerID != nil else {
                // Deleted, ungrouped or handed over: the extension can no longer address it.
                mapped[group] = nil
                shown[group] = nil
                personNamed.remove(group)
                send(.remove(group: group))
                continue
            }
            let now = snapshot(model)
            guard let before, before != now else { shown[group] = now; continue }
            if before.name != now.name {
                personNamed.insert(group)
                send(.setProperties(group: group, title: now.name, color: -1, collapsed: -1))
            }
            if before.color != now.color {
                send(.setProperties(group: group, title: nil, color: Int32(ExtensionTabGroupText.chromiumIndex(now.color)), collapsed: -1))
            }
            if before.expanded != now.expanded {
                send(.setProperties(group: group, title: nil, color: -1, collapsed: now.expanded ? 0 : 1))
            }
            // Only the person's own drag or menu choice moves a tab in or out for the engine;
            // anything else is shown here and not told (security MERGE-tab-116-engine.md).
            if store.isPersonsGroupEdit {
                for tab in before.tabs.subtracting(now.tabs) where store.spaceContaining(tabID: tab) != nil {
                    send(.setTab(tab, group: -1))
                }
                for tab in now.tabs.subtracting(before.tabs) {
                    send(.setTab(tab, group: group))
                }
            }
            shown[group] = now
        }
    }

    private func refreshShown() {
        for (group, groupID) in mapped {
            if let model = store.tabGroup(withID: groupID) { shown[group] = snapshot(model) }
        }
    }

    private func snapshot(_ group: TabGroup) -> Shown {
        let expanded = store.tabGroupPlaces(of: group.id).contains { store.isTabGroupExpanded($0.referenceID) }
        return Shown(name: group.name, color: group.color, expanded: expanded, tabs: Set(group.tabs.map(\.id)))
    }
}
