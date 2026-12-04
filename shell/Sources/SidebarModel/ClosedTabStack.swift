import Foundation

/// Where a closed tab sat, so ⇧⌘T can put it back among the same neighbours.
public enum ClosedTabPlacement: Equatable, Codable {
    case favorite(profileID: Profile.ID, index: Int)
    case section(ItemContainerKind.SpaceSection, index: Int)
    case folder(UUID, index: Int)
    /// A pane of a split; `index` is the split's place in its section, or in
    /// the folder holding it (`ClosedTabRecord.splitFolderID`).
    case splitPane(splitID: SplitViewItem.ID, paneIndex: Int, section: ItemContainerKind.SpaceSection, index: Int)
}

/// Snapshot of a tab at close time, used to reopen it later.
public struct ClosedTabRecord: Equatable, Codable {
    public var tab: Tab
    public var spaceID: Space.ID
    /// Nil in records saved before placements were kept (top of Today / end of Pinned).
    public var placement: ClosedTabPlacement?
    /// Set when a whole split was closed; reopening brings back every pane.
    public var split: SplitViewItem?
    /// Shared by the tabs one command closed together (a multi-row
    /// selection's ⌘W): ⇧⌘T reopens them together. Optional, so records
    /// saved before it decode, and older builds ignore it.
    public var batchID: UUID?
    /// The tab group the tab was in, and its place among the group's tabs.
    /// Optional, as `batchID` is: older builds reopen it by `placement`.
    public var tabGroupID: TabGroup.ID?
    public var tabGroupIndex: Int?
    /// For a closed pane (`placement` `.splitPane`): the folder its split sat
    /// in, nil at a section's top level. With the split gone the pane reopens
    /// in that folder. Optional, as `batchID` is: older builds reopen it in
    /// the section.
    public var splitFolderID: UUID?

    public init(
        tab: Tab, spaceID: Space.ID, placement: ClosedTabPlacement? = nil, split: SplitViewItem? = nil, batchID: UUID? = nil,
        tabGroupID: TabGroup.ID? = nil, tabGroupIndex: Int? = nil, splitFolderID: UUID? = nil
    ) {
        self.tab = tab
        self.spaceID = spaceID
        self.placement = placement
        self.split = split
        self.batchID = batchID
        self.tabGroupID = tabGroupID
        self.tabGroupIndex = tabGroupIndex
        self.splitFolderID = splitFolderID
    }
}

/// Per-profile stack of recently closed tabs (newest at end).
public struct ClosedTabStack: Equatable, Codable {
    public static let capacity = 25

    public var records: [ClosedTabRecord]

    public init(records: [ClosedTabRecord] = []) {
        self.records = records
    }

    public mutating func push(_ record: ClosedTabRecord) {
        records.append(record)
        if records.count > Self.capacity {
            records.removeFirst(records.count - Self.capacity)
        }
    }

    public mutating func popMostRecent() -> ClosedTabRecord? {
        guard !records.isEmpty else { return nil }
        return records.removeLast()
    }

    public var canReopen: Bool { !records.isEmpty }
}

// MARK: - Clearing browsing data

extension ClosedTabRecord {
    /// The profile whose storage the closed tab's page used: a favourite's
    /// strip owner, else its space's profile (`profileOfSpace`). Nil when the
    /// space is gone: nothing then says whose it was.
    public func storageProfileID(profileOfSpace: (Space.ID) -> Profile.ID?) -> Profile.ID? {
        if case .favorite(let owner, _) = placement { return owner }
        return profileOfSpace(spaceID)
    }
}

extension ClosedTabStack {
    /// Clearing browsing data: forgets the closed tabs of `profileID`'s
    /// storage, or every closed tab when `profileID` is nil. A closed tab whose
    /// profile can't be told goes too: leaving a cleared address behind is
    /// the wrong direction. Returns how many were forgotten.
    @discardableResult
    public mutating func forgetForClear(ofProfile profileID: Profile.ID?, profileOfSpace: (Space.ID) -> Profile.ID?) -> Int {
        let before = records.count
        if let profileID {
            records.removeAll { record in
                guard let owner = record.storageProfileID(profileOfSpace: profileOfSpace) else { return true }
                return owner == profileID
            }
        } else {
            records.removeAll()
        }
        return before - records.count
    }
}
