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
    /// Not selected.
    ///
    /// `opener` is the tab the new one is placed by, for "below" and "above the current tab": the
    /// tab whose page opened it. Without one, or when it is not in `spaceID`, it is the tab that
    /// space shows.
    ///
    /// - `top` is `addTab(kind: .today, …)`, unchanged: the first row of Today.
    /// - `bottom`: after the last row of Today.
    /// - `belowCurrent`, `aboveCurrent`: next to the current tab's row, in the container that
    ///   row is in, so the new tab is of that container's kind. In the Pinned section or a
    ///   folder it is a pinned tab. In a tab group it joins the group. A pane of a split counts
    ///   as its split's row. A new tab never joins an extension's own group, a group of another
    ///   profile than the space's, or a group that is closed in the space: it then goes next
    ///   to the group's row. With no current tab, or one that has no row in the space (a
    ///   Favorite, an easel on show), it goes to the top of Today.
    ///
    /// A pinned tab made with no page yet (the blank page) keeps the first address it takes as
    /// its pinned address (`updateTab`), not the blank page.
    @discardableResult
    public func addNewTab(title: String, url: URL, in spaceID: Space.ID? = nil, tabID: Tab.ID = UUID(),
                          opener: Tab.ID? = nil) -> Tab {
        let spaceID = spaceID ?? activeSpaceID
        guard let slot = newTabSlot(newTabPosition, opener: opener, in: spaceID),
              let tab = insertNewTab(id: tabID, title: title, url: url, at: slot) else {
            return addTab(kind: .today, title: title, url: url, in: spaceID, tabID: tabID)
        }
        return tab
    }

    /// The slot `position` gives a new tab of `spaceID`; nil for the top of Today.
    func newTabSlot(_ position: NewTabPosition, opener: Tab.ID?, in spaceID: Space.ID) -> NewTabSlot? {
        switch position {
        case .top:
            return nil
        case .bottom:
            return NewTabSlot(parent: .section(spaceID: spaceID, section: .unpinned),
                              index: sectionEntries(for: .unpinned, spaceID: spaceID).count)
        case .belowCurrent, .aboveCurrent:
            guard let anchor = newTabAnchor(opener: opener, in: spaceID),
                  let index = entries(in: anchor.parent).firstIndex(where: { $0.id == anchor.row }) else { return nil }
            return NewTabSlot(parent: anchor.parent, index: position == .belowCurrent ? index + 1 : index)
        }
    }

    /// The row a new tab of `spaceID` goes next to, and the container it is in.
    private func newTabAnchor(opener: Tab.ID?, in spaceID: Space.ID) -> (row: UUID, parent: ItemParent)? {
        opener.flatMap { newTabAnchor(by: $0, in: spaceID) }
            ?? selectedTab(inSpace: spaceID).flatMap { newTabAnchor(by: $0.id, in: spaceID) }
    }

    private func newTabAnchor(by tabID: Tab.ID, in spaceID: Space.ID) -> (row: UUID, parent: ItemParent)? {
        guard lookupIndex()[tabID] != nil else { return nil }
        // A split is one row: the new tab goes next to it, never into it.
        var row = paneSplitID(of: tabID) ?? tabID
        guard var parent = parent(of: row) else { return nil }
        if case .tabGroup(let groupID) = parent {
            // Only where this space shows the group.
            guard let reference = tabGroupReference(ofGroup: groupID, in: spaceID) else { return nil }
            if !newTabJoins(groupID, shownBy: reference, in: spaceID) {
                row = reference.id
                guard let section = self.parent(of: row) else { return nil }
                parent = section
            }
        }
        switch parent {
        case .favorites:
            return nil
        case .section(let space, _):
            return space == spaceID ? (row, parent) : nil
        case .folder(let folderID):
            return spaceContaining(entryID: folderID) == spaceID ? (row, parent) : nil
        case .tabGroup:
            return (row, parent)
        }
    }

    /// Whether a new tab of `spaceID` may be made a member of the group its current tab is in.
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
        if case .favorites = slot.parent { return nil }
        let rank = rankMakingRoom(at: slot.index, in: slot.parent)
        switch slot.parent {
        case .favorites:
            return nil
        case .section(let spaceID, let section):
            let tab = Tab(id: id, kind: section == .pinned ? .pinned : .today, title: title, url: url, sortRank: rank, lastActiveAt: now())
            var entries = sectionEntries(for: section, spaceID: spaceID)
            entries.insert(.tab(tab), at: max(0, min(slot.index, entries.count)))
            setSectionEntries(entries, for: section, spaceID: spaceID)
            awaitFirstAddress(of: tab)
            notifyMutation(.insertItem(id: tab.id, spaceID: spaceID, container: section == .pinned ? .pinned : .unpinned, sortRank: rank))
            return tab
        case .folder(let folderID):
            let tab = Tab(id: id, kind: .pinned, title: title, url: url, sortRank: rank, lastActiveAt: now())
            insertIntoFolder(.tab(tab), folderID: folderID)
            awaitFirstAddress(of: tab)
            notifyMutation(.placeItemInFolder(id: tab.id, folderID: folderID, sortRank: rank))
            return tab
        case .tabGroup(let groupID):
            let tab = Tab(id: id, kind: .today, title: title, url: url, sortRank: rank, lastActiveAt: now())
            insertIntoTabGroup(tab, groupID: groupID)
            notifyMutation(.upsertItem(id: groupID))
            return tab
        }
    }

    private func awaitFirstAddress(of tab: Tab) {
        if tab.kind == .pinned, BlankTab.isBlank(tab.url) { pinnedTabsAwaitingAddress.insert(tab.id) }
    }

    /// A rank for a new row that is row `index` of `parent`'s rows as they are shown.
    ///
    /// When the two rows it goes between leave no room (they share a rank, or the first row's
    /// rank has nothing before it: a list sync wrote, or one from a build up to 1807), the
    /// list's rows first get ranks that say the order shown (`LexoRank.repaired`, as when the
    /// sidebar loads), and each row that changed is journalled as a move to where it already
    /// is. Without that the new row would take the rank after its upper neighbour's and land
    /// below every row that shares it.
    func rankMakingRoom(at index: Int, in parent: ItemParent) -> String {
        var siblings = entries(in: parent)
        let index = max(0, min(index, siblings.count))
        func bounds() -> (before: String?, after: String?) {
            (index > 0 ? rank(of: siblings[index - 1]) : nil, index < siblings.count ? rank(of: siblings[index]) : nil)
        }
        if let rank = LexoRank.strictlyBetween(bounds().before, bounds().after) { return rank }

        let ranks = siblings.map(rank(of:))
        let list: SidebarRankLog.List?
        // Pinned and its folders are the lists sync writes: their rows take the ranks sync
        // uploads for a tie (an easel is not one of its rows).
        let rows = siblings
        let syncedRows: (Int) -> Bool = { index in if case .easel = rows[index] { return false } else { return true } }
        switch parent {
        case .section(_, .unpinned): list = .today
        case .section(_, .pinned): list = .pinned
        case .folder: list = .folder
        case .tabGroup, .favorites: list = nil
        }
        let repaired = LexoRank.repaired(ranks, syncedRows: list == .pinned || list == .folder ? syncedRows : nil, list: list)
        var moved: [(id: UUID, rank: String)] = []
        for (row, rank) in repaired.enumerated() where rank != ranks[row] {
            let id = siblings[row].id
            updateEntryRank(id, in: &siblings, newRank: rank)
            moved.append((id, rank))
        }
        guard !moved.isEmpty else { return LexoRank.between(bounds().before, bounds().after) }
        setEntries(siblings, in: parent)
        for row in moved {
            switch parent {
            case .section(let spaceID, let section):
                mutationJournal.record(.moveItem(id: row.id, spaceID: spaceID, container: section == .pinned ? .pinned : .unpinned, sortRank: row.rank))
            case .folder(let folderID):
                mutationJournal.record(.placeItemInFolder(id: row.id, folderID: folderID, sortRank: row.rank))
            case .tabGroup, .favorites:
                // A tab group's rows are written with the group, which the insert journals.
                break
            }
        }
        // A group ranks its members itself as it is written: read what it kept.
        siblings = entries(in: parent)
        return LexoRank.between(bounds().before, bounds().after)
    }
}
