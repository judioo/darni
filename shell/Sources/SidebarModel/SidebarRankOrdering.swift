import Foundation

public enum RankedSortable {
    public static func sortRank<T>(_ item: T) -> String where T: SidebarRanked {
        item.sortRank.isEmpty ? LexoRank.initial : item.sortRank
    }

    public static func sortedEntries(_ entries: [SidebarEntry]) -> [SidebarEntry] {
        ordered(entries, by: rank(of:))
    }

    public static func sortedTabs(_ tabs: [Tab]) -> [Tab] {
        ordered(tabs, by: sortRank)
    }

    public static func sortedSpaces(_ spaces: [Space]) -> [Space] {
        ordered(spaces, by: sortRank)
    }

    /// Rank order. Rows with one rank keep the order they are in, which is
    /// the order they were saved or synced in, so a tie shows the same way
    /// after every launch (`sorted` keeps that order too, but does not
    /// promise to). The store leaves no ties behind when it loads
    /// (`SidebarStore.repairRanks`).
    static func ordered<T>(_ items: [T], by rank: (T) -> String) -> [T] {
        let ranks = items.map(rank)
        if zip(ranks, ranks.dropFirst()).allSatisfy({ $0 <= $1 }) { return items }
        return items.indices
            .sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }
            .map { items[$0] }
    }

    private static func rank(of entry: SidebarEntry) -> String {
        switch entry {
        case .tab(let tab): return sortRank(tab)
        case .split(let split): return sortRank(split)
        case .easel(let ref): return sortRank(ref)
        case .folder(let folder): return sortRank(folder)
        case .tabGroup(let reference): return sortRank(reference)
        }
    }
}

public protocol SidebarRanked {
    var sortRank: String { get set }
}

extension Tab: SidebarRanked {}
extension Space: SidebarRanked {}
extension SplitViewItem: SidebarRanked {}
extension SidebarEaselRef: SidebarRanked {}
extension SidebarFolder: SidebarRanked {}

extension SidebarStore {
    func assignRanks(to entries: [SidebarEntry]) -> [SidebarEntry] {
        var sorted = RankedSortable.sortedEntries(entries).map { entry -> SidebarEntry in
            guard case .folder(var folder) = entry else { return entry }
            folder.children = assignRanks(to: folder.children)
            return .folder(folder)
        }
        let needs = sorted.contains { rank(of: $0).isEmpty }
        guard needs else { return sorted }
        let ranks = LexoRank.initialSequence(count: sorted.count)
        for index in sorted.indices {
            switch sorted[index] {
            case .tab(var tab):
                if tab.sortRank.isEmpty { tab.sortRank = ranks[index] }
                sorted[index] = .tab(tab)
            case .split(var split):
                if split.sortRank.isEmpty { split.sortRank = ranks[index] }
                sorted[index] = .split(split)
            case .easel(var ref):
                if ref.sortRank.isEmpty { ref.sortRank = ranks[index] }
                sorted[index] = .easel(ref)
            case .folder(var folder):
                if folder.sortRank.isEmpty { folder.sortRank = ranks[index] }
                sorted[index] = .folder(folder)
            case .tabGroup(var reference):
                if reference.sortRank.isEmpty { reference.sortRank = ranks[index] }
                sorted[index] = .tabGroup(reference)
            }
        }
        return sorted
    }

    /// Makes the order a list is shown in the order of its ranks, at every
    /// level, when it loads (`LexoRank.repaired`): rows that share a rank, or
    /// hold one with no room before it, get ranks of their own and stay where
    /// they are shown. `synced`: a list sync writes (Pinned and its folders,
    /// not Today), whose ties it has already uploaded re-ranked.
    /// `list`: the section, for the line an even re-rank writes; a folder's
    /// rows are a `folder` list. `gap`: see `LexoRank.repaired`.
    func repairRanks(of entries: [SidebarEntry], synced: Bool, list: SidebarRankLog.List, gap: LexoRank.Gap? = nil) -> [SidebarEntry] {
        var sorted = RankedSortable.sortedEntries(entries)
        let ranks = sorted.map(rank(of:))
        let repaired = LexoRank.repaired(ranks, syncedRows: synced ? { index in
            if case .easel = sorted[index] { return false } else { return true }
        } : nil, list: list, gap: gap)
        for index in sorted.indices {
            if repaired[index] != ranks[index] {
                let id = sorted[index].id
                updateEntryRank(id, in: &sorted, newRank: repaired[index])
            }
            if case .folder(var folder) = sorted[index] {
                folder.children = repairRanks(of: folder.children, synced: synced, list: .folder, gap: gap)
                sorted[index] = .folder(folder)
            }
        }
        return sorted
    }

    func rank(of entry: SidebarEntry) -> String {
        switch entry {
        case .tab(let tab): return tab.sortRank
        case .split(let split): return split.sortRank
        case .easel(let ref): return ref.sortRank
        case .folder(let folder): return folder.sortRank
        case .tabGroup(let reference): return reference.sortRank
        }
    }

    func updateEntryRank(_ id: UUID, in entries: inout [SidebarEntry], newRank: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        switch entries[index] {
        case .tab(var tab):
            tab.sortRank = newRank
            entries[index] = .tab(tab)
        case .split(var split):
            split.sortRank = newRank
            entries[index] = .split(split)
        case .easel(var ref):
            ref.sortRank = newRank
            entries[index] = .easel(ref)
        case .folder(var folder):
            folder.sortRank = newRank
            entries[index] = .folder(folder)
        case .tabGroup(var reference):
            reference.sortRank = newRank
            entries[index] = .tabGroup(reference)
        }
    }

    func computeMoveRank(in entries: [SidebarEntry], movingID: UUID, toIndex: Int) -> String {
        var without = entries.filter { $0.id != movingID }
        let clamped = max(0, min(toIndex, without.count))
        let beforeRank = clamped > 0 ? rank(of: without[clamped - 1]) : nil
        let afterRank = clamped < without.count ? rank(of: without[clamped]) : nil
        if beforeRank == nil { return LexoRank.before(afterRank) }
        if afterRank == nil { return LexoRank.after(beforeRank) }
        if beforeRank! >= afterRank! {
            return LexoRank.after(beforeRank)
        }
        return LexoRank.between(beforeRank, afterRank)
    }

    func itemContainer(for location: TabLocation) -> SidebarItemContainer? {
        switch location {
        case .favorite: return .favorite
        case .pinned: return .pinned
        case .today: return .unpinned
        case .splitPane, .tabGroup: return nil
        }
    }

    func spaceID(for location: TabLocation) -> Space.ID? {
        switch location {
        case .favorite: return nil
        case .pinned(let id), .today(let id): return id
        case .splitPane(let spaceID, _): return spaceID
        case .tabGroup(let spaceID, _): return spaceID
        }
    }
}
