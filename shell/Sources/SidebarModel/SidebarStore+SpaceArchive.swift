import Foundation

public enum SpaceArchiveError: Error, Equatable {
    case spaceNotFound
    case alreadyArchived
    case notArchived
    /// Delete's rule: the last listed space stays.
    case lastSpace
}

/// Archive Space (docs/FEATURE-SPECS/ARCHIVE-SPACE.md), a ReArc addition: the
/// space leaves every list of spaces and waits, exactly as it was, in its
/// profile's Archived Spaces (Settings › Profiles) until Restore or Delete.
/// Only `archivedAt` changes. Pinned and Today tabs, folders, theme, icon,
/// boosts, profile and position (`sortRank`) all stay. The shell releases
/// the space's engines (`reconcileEngineOwnership` keeps listed spaces' only).
/// A container's space takes its container out of sight with it
/// (`listedContainers(of:)`); the container and its sign-ins stay.
extension SidebarStore {

    /// Why `archiveSpace(_:)` would refuse, or nil when it can run.
    public func archiveBlocker(forSpace id: Space.ID) -> SpaceArchiveError? {
        guard let space = space(withID: id) else { return .spaceNotFound }
        guard !space.isArchived else { return .alreadyArchived }
        guard visibleSpaces.count > 1 else { return .lastSpace }
        return nil
    }

    /// Takes the space out of every list. The active space hands over to a
    /// neighbour, as Delete does; its selection is remembered for Restore.
    @discardableResult
    public func archiveSpace(_ id: Space.ID) -> SpaceArchiveError? {
        if let blocker = archiveBlocker(forSpace: id) { return blocker }
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return .spaceNotFound }
        let owner = owningProfileID(of: spaces[index].profileID)
        if activeSpaceID == id, let selected = selectedItemID {
            selectionBySpace[id] = selected
        }
        spaces[index].archivedAt = now()
        if activeSpaceID == id { leaveSpace(ownedBy: owner) }
        for (profile, remembered) in lastActiveSpaceByProfile where remembered == id {
            lastActiveSpaceByProfile[profile] = spaces(listedIn: profile).first?.id
        }
        for (window, focused) in focusedSpaceByWindow where focused == id {
            focusedSpaceByWindow[window] = activeSpaceID
        }
        notifyMutation(.upsertSpace(id: id))
        return nil
    }

    /// Puts an archived space back where it was in its profile's order (at
    /// the end when that slot is gone), exactly as it was. The caller
    /// switches to it.
    @discardableResult
    public func restoreArchivedSpace(_ id: Space.ID) -> SpaceArchiveError? {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return .spaceNotFound }
        guard spaces[index].isArchived else { return .notArchived }
        spaces[index].archivedAt = nil
        let rank = spaces[index].sortRank
        if rank.isEmpty || spaces.contains(where: { $0.id != id && $0.sortRank == rank }) {
            spaces[index].sortRank = rankForNewSpace()
            mutationJournal.record(.moveSpace(id: id, sortRank: spaces[index].sortRank))
        }
        notifyMutation(.upsertSpace(id: id))
        return nil
    }

    /// A profile's archived spaces, its containers' included, most recently archived first.
    public func archivedSpaces(in profileID: Profile.ID) -> [Space] {
        spaces.filter { $0.isArchived && owningProfileID(of: $0.profileID) == profileID }
            .sorted { ($0.archivedAt ?? .distantPast, $0.id.uuidString) > ($1.archivedAt ?? .distantPast, $1.id.uuidString) }
    }

    /// The listed space an entry (tab, folder or split) sits in: nil for a
    /// favorite, an unknown id or an entry of an archived space (AB-02).
    func listedSpaceID(holding id: UUID) -> Space.ID? {
        switch indexed(id)?.place {
        case .tree(let spaceID, _, _), .splitPane(let spaceID, _, _):
            return listedSpace(withID: spaceID)?.id
        case .groupTab(let groupID), .groupSplit(let groupID), .groupPane(let groupID, _):
            // A tab group's tab, split or pane: a listed space that shows the group.
            return shownPlace(ofTabGroup: groupID).flatMap { listedSpace(withID: $0.spaceID)?.id }
        case .favorite, nil:
            return nil
        }
    }
}
