import Foundation

/// Where a new tab's row goes (`NewTabPosition`, Settings › General › New tabs open). The
/// placement is the store's, so the Mac's sidebar and the iPhone's list can share it.
extension SidebarStore {

    /// A place among a container's rows as they are shown: the new row is row `index` there.
    struct NewTabSlot: Equatable {
        let parent: ItemParent
        let index: Int
    }

    /// A new tab of `spaceID` (the active space when nil), placed where `newTabPosition` says.
    /// Not selected. It is always an unpinned tab: a Today tab or a tab group's.
    ///
    /// `opener` is the tab the new one is placed by, for "below" and "above the current tab": the
    /// tab whose page opened it. Without one, or when it is not in `spaceID`, it is the tab that
    /// space shows.
    ///
    /// - `top` is `addTab(kind: .today, …)`, unchanged: the first row of Today.
    /// - `bottom`: after the last row of Today.
    /// - `belowCurrent`, `aboveCurrent`: next to the current tab's row, when that row is in
    ///   Today. A pane of a split counts as its split's row. When the current tab is in a tab
    ///   group of Today, the new tab joins the group only with `joinsGroup`, and never an
    ///   extension's own group, a group of another profile than the space's, or a group that
    ///   is closed in the space. Otherwise it goes next to the group's row.
    ///
    ///   It goes to the top of Today, as at the default, when the current tab is in the Pinned
    ///   section (a pinned tab, a tab in a folder, a tab of a pinned tab group, a split there),
    ///   and when there is no current tab with a row in the space (nothing, an easel or a
    ///   Favorite on show).
    ///
    /// A new tab never becomes pinned by itself (the orchestrator's ruling, 2026-12-13): the
    /// Pinned section is the person's own list. Its tabs sync, are not auto-archived, and ⌘W
    /// only unloads them, so a tab a page opens must never land there.
    ///
    /// `joinsGroup` is true only for a new tab that is the person's own, with an address they
    /// typed or picked in Darni (⌘T and "+ New Tab", the New Tab command, Darni's own Open in
    /// New Tab). It is false, the default, for every tab made for a page or a program: a link,
    /// a tab a page or an extension has the engine open, a link from another app. A group's
    /// tabs are shared across spaces and their addresses sync, and an extension must ask before
    /// it changes a group (tab/122), so no address a page or an extension chose becomes a
    /// member of the person's group because of this setting (security NTP-01, 2026-12-13).
    @discardableResult
    public func addNewTab(title: String, url: URL, in spaceID: Space.ID? = nil, tabID: Tab.ID = UUID(),
                          opener: Tab.ID? = nil, joinsGroup: Bool = false) -> Tab {
        let spaceID = spaceID ?? activeSpaceID
        guard let slot = newTabSlot(newTabPosition, opener: opener, in: spaceID, joinsGroup: joinsGroup),
              let tab = insertNewTab(id: tabID, title: title, url: url, at: slot) else {
            return addTab(kind: .today, title: title, url: url, in: spaceID, tabID: tabID)
        }
        return tab
    }

    /// The slot `position` gives a new tab of `spaceID`; nil for the top of Today. A slot is
    /// in Today or in a tab group whose row is in Today, never in the Pinned section.
    func newTabSlot(_ position: NewTabPosition, opener: Tab.ID?, in spaceID: Space.ID, joinsGroup: Bool = false) -> NewTabSlot? {
        switch position {
        case .top:
            return nil
        case .bottom:
            return NewTabSlot(parent: .section(spaceID: spaceID, section: .unpinned),
                              index: sectionEntries(for: .unpinned, spaceID: spaceID).count)
        case .belowCurrent, .aboveCurrent:
            guard let anchor = newTabAnchor(opener: opener, in: spaceID, joinsGroup: joinsGroup),
                  let index = entries(in: anchor.parent).firstIndex(where: { $0.id == anchor.row }) else { return nil }
            return NewTabSlot(parent: anchor.parent, index: position == .belowCurrent ? index + 1 : index)
        }
    }

    /// The row a new tab of `spaceID` goes next to, and the container it is in: Today, or a
    /// tab group of Today. The opener decides when it is a tab of the space, also when its
    /// answer is "the top of Today" (it is pinned): the tab on show is asked only without one.
    private func newTabAnchor(opener: Tab.ID?, in spaceID: Space.ID, joinsGroup: Bool) -> (row: UUID, parent: ItemParent)? {
        if let opener, isRow(opener, ofSpace: spaceID) { return newTabAnchor(by: opener, in: spaceID, joinsGroup: joinsGroup) }
        return selectedTab(inSpace: spaceID).flatMap { newTabAnchor(by: $0.id, in: spaceID, joinsGroup: joinsGroup) }
    }

    /// Whether `tabID` is a tab with a row among `spaceID`'s sections (not a Favorite, not a
    /// tab of another space, not a tab of a group this space does not show).
    private func isRow(_ tabID: Tab.ID, ofSpace spaceID: Space.ID) -> Bool {
        guard lookupIndex()[tabID] != nil else { return false }
        switch parent(of: paneSplitID(of: tabID) ?? tabID) {
        case .section(let space, _): return space == spaceID
        case .folder(let folderID): return spaceContaining(entryID: folderID) == spaceID
        case .tabGroup(let groupID): return tabGroupReference(ofGroup: groupID, in: spaceID) != nil
        case .favorites, nil: return false
        }
    }

    private func newTabAnchor(by tabID: Tab.ID, in spaceID: Space.ID, joinsGroup: Bool) -> (row: UUID, parent: ItemParent)? {
        guard lookupIndex()[tabID] != nil else { return nil }
        // A split is one row: the new tab goes next to it, never into it.
        let row = paneSplitID(of: tabID) ?? tabID
        let today = ItemParent.section(spaceID: spaceID, section: .unpinned)
        switch parent(of: row) {
        case .section(let space, .unpinned):
            return space == spaceID ? (row, today) : nil
        case .tabGroup(let groupID):
            // Only where this space shows the group, and only a group whose row is in Today:
            // a pinned group is in the Pinned section, which no new tab joins by itself.
            guard let reference = tabGroupReference(ofGroup: groupID, in: spaceID), parent(of: reference.id) == today else { return nil }
            // A member only when the tab is the person's own; a page's or a program's goes next to the group's row.
            let joins = joinsGroup && newTabJoins(groupID, shownBy: reference, in: spaceID)
            return joins ? (row, .tabGroup(groupID)) : (reference.id, today)
        case .section(_, .pinned), .folder, .favorites, nil:
            // Pinned, a folder (folders are in the Pinned section), a Favorite: the top of Today.
            return nil
        }
    }

    /// Whether a new tab of the person's own, in `spaceID`, may be made a member of the group
    /// its current tab is in.
    ///
    /// Not an extension's own group: a tab that joins one is the extension's to move and close,
    /// which only the person's own drag or menu choice gives it (`personsGroupEdit`, security
    /// MERGE-tab-116-engine.md). Not a group of another profile: the space's tab would be a tab of
    /// the group's profile (`canPlace` refuses that move too). Not a group closed in this space:
    /// the new tab would have no row on screen.
    private func newTabJoins(_ groupID: TabGroup.ID, shownBy reference: TabGroupReference, in spaceID: Space.ID) -> Bool {
        guard let group = tabGroup(withID: groupID), group.extensionOwnerID == nil else { return false }
        return group.profileID == space(withID: spaceID)?.profileID && isTabGroupExpanded(reference.id)
    }

    private func insertNewTab(id: Tab.ID, title: String, url: URL, at slot: NewTabSlot) -> Tab? {
        switch slot.parent {
        case .section(let spaceID, .unpinned):
            let rank = rankMakingRoom(at: slot.index, in: slot.parent)
            let tab = Tab(id: id, kind: .today, title: title, url: url, sortRank: rank, lastActiveAt: now())
            var entries = sectionEntries(for: .unpinned, spaceID: spaceID)
            entries.insert(.tab(tab), at: max(0, min(slot.index, entries.count)))
            setSectionEntries(entries, for: .unpinned, spaceID: spaceID)
            notifyMutation(.insertItem(id: tab.id, spaceID: spaceID, container: .unpinned, sortRank: rank))
            return tab
        case .tabGroup(let groupID):
            let rank = rankMakingRoom(at: slot.index, in: slot.parent)
            let tab = Tab(id: id, kind: .today, title: title, url: url, sortRank: rank, lastActiveAt: now())
            insertIntoTabGroup(tab, groupID: groupID)
            notifyMutation(.upsertItem(id: groupID))
            return tab
        case .section(_, .pinned), .folder, .favorites:
            // No slot is made there (`newTabSlot`): were one asked for, the caller's top of Today.
            return nil
        }
    }

    /// A rank for a new row that is row `index` of Today's rows, or of a tab group's, as they
    /// are shown.
    ///
    /// When the two rows it goes between leave no room (they share a rank, or the first row's
    /// rank has nothing before it: a list from a build up to 1807), the list's rows first get
    /// ranks that say the order shown (`LexoRank.repaired`, as when the sidebar loads), and in
    /// Today each row that changed is journalled as a move to where it already is. Without
    /// that the new row would take the rank after its upper neighbour's and land below every
    /// row that shares it. A slot with room re-ranks nothing.
    func rankMakingRoom(at index: Int, in parent: ItemParent) -> String {
        var siblings = entries(in: parent)
        let index = max(0, min(index, siblings.count))
        func bounds() -> (before: String?, after: String?) {
            (index > 0 ? rank(of: siblings[index - 1]) : nil, index < siblings.count ? rank(of: siblings[index]) : nil)
        }
        if let rank = LexoRank.strictlyBetween(bounds().before, bounds().after) { return rank }

        let ranks = siblings.map(rank(of:))
        // Today is not a list sync writes, and a group's rows are written with the group.
        let section: Space.ID?
        if case .section(let spaceID, .unpinned) = parent { section = spaceID } else { section = nil }
        let repaired = LexoRank.repaired(ranks, list: section == nil ? nil : .today)
        var moved: [(id: UUID, rank: String)] = []
        for (row, rank) in repaired.enumerated() where rank != ranks[row] {
            let id = siblings[row].id
            updateEntryRank(id, in: &siblings, newRank: rank)
            moved.append((id, rank))
        }
        guard !moved.isEmpty else { return LexoRank.between(bounds().before, bounds().after) }
        setEntries(siblings, in: parent)
        if let section {
            for row in moved {
                mutationJournal.record(.moveItem(id: row.id, spaceID: section, container: .unpinned, sortRank: row.rank))
            }
        }
        // A group ranks its members itself as it is written (the insert journals the group): read what it kept.
        siblings = entries(in: parent)
        return LexoRank.between(bounds().before, bounds().after)
    }
}
