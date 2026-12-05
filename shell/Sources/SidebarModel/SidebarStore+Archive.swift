import Foundation

/// Archive store and Today-tab auto-archive (SIDEBAR-SPEC §2.9, §4.1 Clean
/// Tabs; DATA-SCHEMA §3). Records are local; they are not journaled for sync.
extension SidebarStore {

    /// A container follows its parent's setting. A profile with no choice uses the
    /// store's `defaultAutoArchiveThreshold`.
    public func autoArchiveThreshold(for profileID: Profile.ID? = nil) -> AutoArchiveThreshold {
        autoArchiveThresholdByProfile[owningProfileID(of: profileID ?? activeProfileID)] ?? defaultAutoArchiveThreshold
    }

    public func setAutoArchiveThreshold(_ threshold: AutoArchiveThreshold, for profileID: Profile.ID? = nil) {
        let id = owningProfileID(of: profileID ?? activeProfileID)
        guard profiles.contains(where: { $0.id == id }), autoArchiveThreshold(for: id) != threshold else { return }
        autoArchiveThresholdByProfile[id] = threshold
        notifyMutation()
    }

    /// Archive Tab: removes a pinned or Today tab (folders included) and keeps
    /// it in the archive. Favorites and split panes are not archived. A tab
    /// group's tab is archived only by hand (it then leaves the group in
    /// every space), never by the auto-archive.
    @discardableResult
    public func archiveTab(_ id: Tab.ID, reason: TabArchiveReason = .manual) -> ArchivedTabRecord? {
        guard case .tab(let tab) = entry(withID: id), let spaceID = spaceContaining(tabID: id) else { return nil }
        var groupID: TabGroup.ID?
        switch locate(id) {
        case .pinned, .today: break
        case .tabGroup(_, let group) where reason == .manual: groupID = group
        default: return nil
        }
        let priorIndex = displayEntries().firstIndex(where: { $0.id == id })
        removeFromContainer(id)
        appendArchiveRecord(tab, spaceID: spaceID, reason: reason)
        reconcileSelectionAfterRemoval(removedID: id, priorIndex: priorIndex)
        notifyMutation(groupID.map { .upsertItem(id: $0) } ?? .deleteItem(id: id))
        // Blank tabs leave the sidebar without an archive entry.
        return archivedTabs.last(where: { $0.id == id })
            ?? ArchivedTabRecord(tab: tab, spaceID: spaceID, archivedAt: now(), reason: reason)
    }

    /// Archives Today tabs (not splits or easels) not selected within their
    /// profile's threshold; with "Never", none of that profile's. The selected
    /// tab is never archived, nor a `spared` one (playing media or a call:
    /// archiving would stop it), nor one kept by hand ("Keep from
    /// Auto-Archive"), nor one in an archived space, which waits as it was,
    /// nor a tab group's tab, in either section: it would vanish from every
    /// space that shows the group. Returns the ids.
    @discardableResult
    public func autoArchiveIdleTodayTabs(sparing spared: Set<Tab.ID> = []) -> [Tab.ID] {
        let reference = now()
        let selected = selectedTabID
        var archived: [Tab.ID] = []
        for space in visibleSpaces {
            guard let interval = autoArchiveThreshold(for: space.profileID).interval else { continue }
            for entry in content(for: space.id).todayLeaves {
                guard case .tab(let tab) = entry, tab.id != selected, !spared.contains(tab.id),
                      !tab.isKeptFromAutoArchive else { continue }
                let lastActive = tab.lastActiveAt ?? reference
                guard reference.timeIntervalSince(lastActive) >= interval else { continue }
                if archiveTab(tab.id, reason: .auto) != nil {
                    archived.append(tab.id)
                }
            }
        }
        return archived
    }

    // MARK: Keep from Auto-Archive

    /// A plain Today tab: the only kind the clock archives, so the only kind
    /// the per-tab option is offered for (not a split's pane, not a tab
    /// group's tab, not a pinned tab or a favorite).
    public func canKeepFromAutoArchive(_ id: Tab.ID) -> Bool {
        if case .today = locate(id) { return true }
        return false
    }

    /// Shown on the row: marked, and where the mark has an effect.
    public func isKeptFromAutoArchive(_ id: Tab.ID) -> Bool {
        tab(withID: id)?.isKeptFromAutoArchive == true && canKeepFromAutoArchive(id)
    }

    /// What "Keep from Auto-Archive" does for these rows, nil when none is a
    /// plain Today tab. It keeps the ones not kept yet; when every one is
    /// kept already it is "Allow Auto-Archive" for them all.
    public func autoArchiveKeepChoice(for ids: [UUID]) -> AutoArchiveKeepChoice? {
        let tabs = ids.filter(canKeepFromAutoArchive)
        guard !tabs.isEmpty else { return nil }
        let open = tabs.filter { tab(withID: $0)?.isKeptFromAutoArchive != true }
        return open.isEmpty ? AutoArchiveKeepChoice(tabIDs: tabs, keeps: false) : AutoArchiveKeepChoice(tabIDs: open, keeps: true)
    }

    /// Marks plain Today tabs kept, or not; other rows are left alone. A tab
    /// let go again is under its profile's rule from the next check, with the
    /// idle time it has (as when "Never" is changed to a time). Returns the
    /// tabs changed.
    @discardableResult
    public func setKeptFromAutoArchive(_ kept: Bool, for ids: [Tab.ID]) -> [Tab.ID] {
        let changed = ids.filter { id in
            guard canKeepFromAutoArchive(id), tab(withID: id)?.isKeptFromAutoArchive != kept else { return false }
            return updateTabInStore(id) { $0.isKeptFromAutoArchive = kept }
        }
        // This Mac's state, like the archive: saved, not journaled for sync.
        if !changed.isEmpty { notifyMutation() }
        return changed
    }

    /// The choice for `ids`, applied. Returns it, nil when there was none.
    @discardableResult
    public func toggleKeptFromAutoArchive(for ids: [UUID]) -> AutoArchiveKeepChoice? {
        guard let choice = autoArchiveKeepChoice(for: ids) else { return nil }
        setKeptFromAutoArchive(choice.keeps, for: choice.tabIDs)
        return choice
    }

    /// Restores an archived tab to the top of Today in its original space
    /// (or the active space if that is gone or archived) and selects it.
    /// A tab that was kept from Auto-Archive comes back without the mark,
    /// unless this is an undo (`keepingAutoArchiveMark`: Undo Clear).
    @discardableResult
    public func restoreArchivedTab(_ id: Tab.ID, keepingAutoArchiveMark: Bool = false) -> Tab? {
        guard let index = archivedTabs.firstIndex(where: { $0.id == id }) else { return nil }
        let record = archivedTabs.remove(at: index)
        let spaceID = record.spaceID.flatMap { listedSpace(withID: $0)?.id } ?? activeSpaceID
        var tab = record.tab
        tab.setKind(.today)
        tab.lastActiveAt = now()
        // Back by hand: the clock applies again until the person says otherwise.
        if !keepingAutoArchiveMark { tab.isKeptFromAutoArchive = false }
        if self.tab(withID: tab.id) != nil {
            // Already back in the sidebar (reopened): keep one copy.
            focusTab(tab.id)
            return self.tab(withID: tab.id)
        }
        var today = sectionEntries(for: .unpinned, spaceID: spaceID)
        tab.sortRank = rankForNewItem(in: today, atIndex: 0)
        today.insert(.tab(tab), at: 0)
        setSectionEntries(today, for: .unpinned, spaceID: spaceID)
        notifyMutation(.insertItem(id: tab.id, spaceID: spaceID, container: .unpinned, sortRank: tab.sortRank))
        if activeSpaceID != spaceID { selectSpace(spaceID) }
        selectTab(tab.id)
        return self.tab(withID: tab.id)
    }

    public func removeArchivedTab(_ id: Tab.ID) {
        guard archivedTabs.contains(where: { $0.id == id }) else { return }
        archivedTabs.removeAll { $0.id == id }
        notifyMutation()
    }

    /// Clearing browsing data with "Also clear the Archive": forgets the
    /// archived tabs whose profile (that of the space they were archived
    /// from; nil when it is gone) `shouldForget` names. Saved with the
    /// sidebar; the Archive doesn't sync. Returns how many.
    @discardableResult
    public func forgetArchivedTabs(where shouldForget: (Profile.ID?) -> Bool) -> Int {
        let forgotten = archivedTabs.forgetForClear(where: shouldForget) { space(withID: $0)?.profileID }
        if forgotten > 0 { notifyMutation() }
        return forgotten
    }

    /// Clear Archive.
    public func clearArchive() {
        guard !archivedTabs.isEmpty else { return }
        archivedTabs.removeAll()
        notifyMutation()
    }
}
