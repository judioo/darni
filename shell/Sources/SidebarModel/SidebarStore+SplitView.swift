import Foundation

extension SidebarStore {

    @discardableResult
    public func createSplit(
        tabIDs: [Tab.ID],
        orientation: SplitLayoutOrientation,
        in spaceID: Space.ID? = nil
    ) -> SplitViewItem? {
        guard (2 ... 4).contains(tabIDs.count) else { return nil }
        guard Set(tabIDs).count == tabIDs.count else { return nil }
        let sid = spaceID ?? activeSpaceID
        // The tabs are rows of one container: a section's top level, one folder
        // or one tab group (owner, 2026-12-03). The split is made there and stays there.
        var container: ItemParent?
        var tabs: [Tab] = []
        var placements: [Tab.ID: TabPlacement] = [:]
        var places: [Int] = []

        for tabID in tabIDs {
            guard let location = locate(tabID),
                  tabLocationSpace(location) == sid,
                  splitContaining(tabID: tabID) == nil else { return nil }
            switch location {
            case .pinned, .today, .tabGroup:
                // A tab group's tabs make a split inside their group.
                break
            case .favorite, .splitPane:
                return nil
            }
            guard let holder = parent(of: tabID), container == nil || container == holder else { return nil }
            container = holder
            let siblings = entries(in: holder)
            guard let index = siblings.firstIndex(where: { $0.id == tabID }), case .tab(let tab) = siblings[index] else { return nil }
            // Where a pane goes back to is kept for a section's rows. In a folder the panes
            // come apart where the split is (`unsplitInFolder`), so no place is kept.
            if case .section = holder { placements[tabID] = placement(for: location, index: index) }
            places.append(index)
            tabs.append(tab)
        }
        guard let container, tabs.count == tabIDs.count else { return nil }

        var siblings = entries(in: container)
        // The split takes the place of its first tab (the tab it is made on), and that tab's
        // rank with it. With no rank of its own it sorted as the middle rank ("U"), wherever
        // that fell among the rows: at the tab's place only when the tab had that rank.
        let rank = tabs[0].sortRank
        let first = places[0] - places.dropFirst().filter { $0 < places[0] }.count
        siblings.removeAll { tabIDs.contains($0.id) }

        let split = SplitViewItem(
            orientation: orientation,
            tabs: tabs,
            memberPlacements: placements,
            sortRank: rank
        )
        siblings.insert(.split(split), at: min(first, siblings.count))
        setEntries(siblings, in: container)
        if case .tabGroup = container { openTabGroupRow(holding: split.id, in: sid) }
        selectedItemID = split.id
        notifyGroupOrPlain(container)
        // In a group the stored split is the normalized one.
        return self.split(withID: split.id) ?? split
    }

    @discardableResult
    public func addTabToSplit(splitID: SplitViewItem.ID, tabID: Tab.ID) -> Bool {
        guard var split = split(withID: splitID), split.tabs.count < 4 else { return false }
        // The tab is a row beside the split: in its section, or in the folder holding it.
        guard let location = locateSplit(splitID),
              let parent = parent(of: splitID),
              let tabLocation = locate(tabID),
              tabLocationSpace(tabLocation) == location.spaceID,
              splitContaining(tabID: tabID) == nil,
              let index = entries(in: parent).firstIndex(where: { $0.id == tabID }),
              case .tab(let tab) = entries(in: parent)[index]
        else { return false }

        if !comesApartInPlace(parent) { split.memberPlacements[tabID] = placement(for: tabLocation, index: index) }
        var siblings = entries(in: parent)
        siblings.remove(at: index)
        setEntries(siblings, in: parent)
        // The new pane takes an equal share and the others keep their
        // proportions; with no factor of its own it would get none at all.
        let share = 1 / Double(split.tabs.count + 1)
        var factors = SplitViewItem.normalizedFactors(split.widthFactors, tabIDs: split.tabs.map(\.id))
            .mapValues { $0 * (1 - share) }
        factors[tab.id] = share
        split.tabs.append(tab)
        split.widthFactors = factors
        replaceSplit(split)
        notifyGroupOrPlain(parent)
        return true
    }

    @discardableResult
    public func removeTabFromSplit(splitID: SplitViewItem.ID, tabID: Tab.ID) -> Bool {
        guard var split = split(withID: splitID),
              split.tabs.contains(where: { $0.id == tabID }),
              let location = locateSplit(splitID), let parent = parent(of: splitID) else { return false }

        if split.tabs.count <= 2 {
            return unsplit(splitID)
        }

        guard let tabIndex = split.tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        var tab = split.tabs.remove(at: tabIndex)
        split.widthFactors.removeValue(forKey: tabID)
        let placement = split.memberPlacements.removeValue(forKey: tabID)
        if split.focusTabID == tabID {
            split.focusTabID = split.tabs[min(tabIndex, split.tabs.count - 1)].id
        }
        split.widthFactors = SplitViewItem.normalizedFactors(split.widthFactors, tabIDs: split.tabs.map(\.id))
        replaceSplit(split)
        if comesApartInPlace(parent) {
            // In a folder or a tab group the pane lands just below its split (and stays in the
            // group): the place it was split from is a section's.
            var siblings = entries(in: parent)
            let index = (siblings.firstIndex(where: { $0.id == splitID }) ?? siblings.count - 1) + 1
            tab.sortRank = rankInside(siblings, at: index)
            siblings.insert(.tab(tab), at: index)
            setEntries(siblings, in: parent)
        } else {
            restoreTabToSection(tab, placement: placement, spaceID: location.spaceID, section: location.section)
        }
        notifyGroupOrPlain(parent)
        return true
    }

    public func setSplitFocus(splitID: SplitViewItem.ID, tabID: Tab.ID) {
        guard var split = split(withID: splitID),
              split.tabs.contains(where: { $0.id == tabID }) else { return }
        split.focusTabID = tabID
        replaceSplit(split)
        if selectedItemID == splitID {
            setUnread(false, for: tabID)
        }
        notifyMutation()
    }

    public func resizeSplitPanes(splitID: SplitViewItem.ID, widthFactors: [Tab.ID: Double]) {
        guard var split = split(withID: splitID) else { return }
        split.widthFactors = SplitViewItem.normalizedFactors(widthFactors, tabIDs: split.tabs.map(\.id))
        replaceSplit(split)
        notifyGroupOrPlain(parent(of: splitID))
    }

    public func changeSplitOrientation(splitID: SplitViewItem.ID, orientation: SplitLayoutOrientation) {
        guard var split = split(withID: splitID) else { return }
        split.orientation = orientation
        replaceSplit(split)
        notifyGroupOrPlain(parent(of: splitID))
    }

    @discardableResult
    public func unsplit(_ splitID: SplitViewItem.ID) -> Bool {
        guard let split = split(withID: splitID),
              let location = locateSplit(splitID), let parent = parent(of: splitID) else { return false }
        if comesApartInPlace(parent) { return unsplitInFolder(split, parent: parent) }
        var entries = sectionEntries(for: location.section, spaceID: location.spaceID)
        guard let splitIndex = entries.firstIndex(where: { $0.id == splitID }) else { return false }
        entries.remove(at: splitIndex)

        let sortedTabs = split.tabs.sorted { lhs, rhs in
            let li = split.memberPlacements[lhs.id].map { index(for: $0) } ?? splitIndex
            let ri = split.memberPlacements[rhs.id].map { index(for: $0) } ?? splitIndex
            return li < ri
        }
        for (offset, tab) in sortedTabs.enumerated() {
            let target = split.memberPlacements[tab.id].map { index(for: $0) } ?? (splitIndex + offset)
            entries.insert(.tab(tab), at: min(target, entries.count))
        }
        setSectionEntries(entries, for: location.section, spaceID: location.spaceID)
        if selectedItemID == splitID {
            selectedItemID = sortedTabs.first?.id
        }
        notifyMutation()
        return true
    }

    /// A split in a folder or a tab group comes apart where it sits: its
    /// panes take its place there, in pane order (in a group they stay the
    /// group's tabs). The places they were split from (`memberPlacements`)
    /// are a section's.
    private func unsplitInFolder(_ split: SplitViewItem, parent: ItemParent) -> Bool {
        var siblings = entries(in: parent)
        guard let splitIndex = siblings.firstIndex(where: { $0.id == split.id }) else { return false }
        siblings.remove(at: splitIndex)
        for (offset, pane) in split.tabs.enumerated() {
            var tab = pane
            // The first pane keeps the split's own rank; the others follow it, before the next row.
            tab.sortRank = offset == 0 && !split.sortRank.isEmpty ? split.sortRank : rankInside(siblings, at: splitIndex + offset)
            siblings.insert(.tab(tab), at: splitIndex + offset)
        }
        setEntries(siblings, in: parent)
        if selectedItemID == split.id {
            selectedItemID = split.tabs.first?.id
        }
        notifyGroupOrPlain(parent)
        return true
    }

    /// A rank for a new row at `index` of `siblings`, strictly between its
    /// neighbours' when they leave room. `LexoRank.between` gives the left
    /// rank again when that one is the longer ("TU" before "U"), so rows put
    /// in one after another would share a rank; `SyncRanks.between` does not.
    private func rankInside(_ siblings: [SidebarEntry], at index: Int) -> String {
        if index > 0, index < siblings.count,
           let between = SyncRanks.between(rank(of: siblings[index - 1]), rank(of: siblings[index])) {
            return between
        }
        return rankForNewItem(in: siblings, atIndex: index)
    }

    // MARK: - Private split helpers

    private func tabLocationSpace(_ location: TabLocation) -> Space.ID? {
        switch location {
        case .pinned(let id), .today(let id), .tabGroup(let id, _): return id
        default: return nil
        }
    }

    private func placement(for location: TabLocation, index: Int) -> TabPlacement {
        switch location {
        case .favorite: return .favorite(index: index)
        case .pinned(let spaceID): return .pinned(spaceID: spaceID, index: index)
        case .today(let spaceID): return .today(spaceID: spaceID, index: index)
        case .splitPane: return .today(spaceID: activeSpaceID, index: index)
        case .tabGroup(let spaceID, _): return .today(spaceID: spaceID, index: index)
        }
    }

    private func restoreTabToSection(
        _ tab: Tab,
        placement: TabPlacement?,
        spaceID: Space.ID,
        section: ItemContainerKind.SpaceSection
    ) {
        var entries = sectionEntries(for: section, spaceID: spaceID)
        let target = placement.map { index(for: $0) } ?? entries.count
        entries.insert(.tab(tab), at: min(target, entries.count))
        setSectionEntries(entries, for: section, spaceID: spaceID)
    }
}

extension SidebarStore {
    /// Split with a chosen tab (Arc "Split with…"): `tabID` joins `anchorID`.
    /// It joins the anchor's split when there is room (up to 4 panes), else a
    /// new two-pane split takes the anchor's place: in its section or, when
    /// the anchor is in a folder or a tab group, there. A tab from anywhere else in
    /// the space moves next to the anchor first (into the anchor's group, when
    /// it is in one: the tab joins the group as a pane). Favorites, tabs of
    /// other spaces and, for a group, tabs of another profile are refused
    /// (`isSplitCandidate`).
    @discardableResult
    public func splitTab(_ tabID: Tab.ID, with anchorID: Tab.ID, orientation: SplitLayoutOrientation = .horizontal) -> SplitViewItem? {
        guard isSplitCandidate(tabID, joining: anchorID),
              let anchorSpace = spaceContaining(tabID: anchorID) else { return nil }
        if let existing = splitContaining(tabID: anchorID)?.split {
            guard existing.tabs.count < 4, locateSplit(existing.id) != nil else { return nil }
            // Beside the split first: in its section, or in the folder holding it.
            if parent(of: tabID) != parent(of: existing.id) {
                guard moveItem(tabID, relativeTo: existing.id, after: true) else { return nil }
            }
            guard addTabToSplit(splitID: existing.id, tabID: tabID) else { return nil }
            selectSplit(existing.id, focusTabID: tabID)
            return split(withID: existing.id)
        }
        // A row of a section or of a folder; the split is made where the anchor is.
        guard parent(of: anchorID) != nil else { return nil }
        if parent(of: tabID) != parent(of: anchorID) {
            guard moveItem(tabID, relativeTo: anchorID, after: true) else { return nil }
        }
        return createSplit(tabIDs: [anchorID, tabID], orientation: orientation, in: anchorSpace)
    }
}
