import Foundation

/// Where a drag of several sidebar rows can go (owner, 2026-12-02: Finder's
/// drag of a selection). A drop takes every dragged row its place can hold,
/// in sidebar order, and leaves the others where they were; a place that
/// can hold none of them refuses the drop. This is Finder's own answer: a
/// destination counts the items it can take (`numberOfValidItemsForDrop`)
/// and moves those. The placement rules are `moveItem`'s (`canPlace`).
extension SidebarStore {

    /// The dragged rows `parent` can take, in order: the topmost ones (a
    /// selected folder carries its selected contents) that `canPlace` allows.
    public func entriesThatCanGo(_ ids: [UUID], into parent: ItemParent) -> [UUID] {
        topmostEntries(ids).filter { id in
            guard let entry = entry(withID: id) else { return false }
            return canPlace(entry, in: parent)
        }
    }

    /// A drop of `ids` before or after `targetID`: true when at least one of
    /// them can land beside it. Refused over a row inside one of them (a
    /// dragged folder's own contents), and beside a row that is the only
    /// one dragged (it would not move).
    public func canDropEntries(_ ids: [UUID], beside targetID: UUID) -> Bool {
        let entries = topmostEntries(ids)
        guard let parent = parent(of: targetID), !isInside(targetID, anyOf: Set(entries)) else { return false }
        return entriesThatCanGo(entries.filter { $0 != targetID }, into: parent).isEmpty == false
    }

    /// A drop of `ids` on a folder's row: true when at least one of them can
    /// go in (tabs, splits, easels and other folders, not a tab group's row)
    /// and is not there already.
    public func canDropEntries(_ ids: [UUID], intoFolder folderID: UUID) -> Bool {
        guard folder(withID: folderID) != nil, !topmostEntries(ids).contains(folderID) else { return false }
        return entriesThatCanGo(ids, into: .folder(folderID)).contains { parent(of: $0) != .folder(folderID) }
    }

    /// A drag of one row over a folder's row: whether the folder takes it
    /// (`canPlace`: any row but a tab group's, the folder itself, or a folder
    /// it is inside).
    public func canMove(_ id: UUID, intoFolder folderID: UUID) -> Bool {
        entry(withID: id).map { canPlace($0, in: .folder(folderID)) } ?? false
    }

    /// A drop of `ids` on a tab group's row: true when one of them is a tab
    /// or a split that can join it.
    public func canDropEntries(_ ids: [UUID], intoTabGroup groupID: TabGroup.ID) -> Bool {
        topmostEntries(ids).contains { canMove($0, intoTabGroup: groupID) }
    }

    /// The dragged rows a favorites strip takes: plain tabs only.
    public func entriesThatCanGo(_ ids: [UUID], toFavoritesOf profileID: Profile.ID) -> [UUID] {
        entriesThatCanGo(ids, into: .favorites(profileID))
    }

    // MARK: - Stacking several rows (drop on a row's middle)

    /// Whether several dragged rows stack with `targetID` on a drop on its
    /// middle, as one dragged tab does (`canCombineIntoSplit`). All or none:
    /// every row must be a plain tab, and the split they make or join keeps
    /// to four panes. Otherwise the middle of the row is a place beside it.
    public func canStackEntries(_ ids: [UUID], onto targetID: UUID) -> Bool {
        guard ids.count > 1, !ids.contains(targetID), plainTabIDs(ids).count == ids.count else { return false }
        if split(withID: targetID) != nil { return canAdd(ids, toSplit: targetID) }
        // A row of a section or of a folder (a pane has no row of its own).
        guard tab(withID: targetID) != nil, parent(of: targetID) != nil else { return false }
        return canSplit(selection: [targetID] + ids)
    }

    /// Stacks the rows with `targetID`: a tab makes a split with them, in
    /// place, panes in order after it; a split takes them as its last panes.
    /// Returns the split, nil when refused (nothing changed).
    @discardableResult
    public func stackEntries(_ ids: [UUID], onto targetID: UUID) -> SplitViewItem.ID? {
        guard canStackEntries(ids, onto: targetID) else { return nil }
        if split(withID: targetID) != nil {
            return addTabs(ids, toSplit: targetID) ? targetID : nil
        }
        return split(selection: [targetID] + ids)?.id
    }
}
