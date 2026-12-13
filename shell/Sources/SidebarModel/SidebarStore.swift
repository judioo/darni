import Foundation
import Observation

/// The sidebar's single source of truth. Pure Swift, no UI-framework imports,
/// so the whole model is unit-testable and could later be shared with an
/// engine layer or sync layer.
@Observable
public final class SidebarStore {

    /// The per-space tab sections. Entries may be plain tabs, split items,
    /// easels, or folders; folders live in `pinned` and nest.
    public struct SpaceContent: Equatable, Codable {
        public var pinned: [SidebarEntry]
        public var today: [SidebarEntry]

        public init(pinned: [SidebarEntry] = [], today: [SidebarEntry] = []) {
            self.pinned = pinned
            self.today = today
        }

        /// Non-folder pinned entries in display order (folder contents included).
        public var pinnedLeaves: [SidebarEntry] { SidebarTree.leaves(pinned) }
        public var todayLeaves: [SidebarEntry] { SidebarTree.leaves(today) }
        public var allLeaves: [SidebarEntry] { pinnedLeaves + todayLeaves }

        enum CodingKeys: String, CodingKey {
            case pinned, today
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let entries = try? c.decode([SidebarEntry].self, forKey: .pinned) {
                pinned = entries
                today = try c.decode([SidebarEntry].self, forKey: .today)
            } else {
                let legacyPinned = try c.decode([Tab].self, forKey: .pinned)
                let legacyToday = try c.decode([Tab].self, forKey: .today)
                pinned = legacyPinned.map { .tab($0) }
                today = legacyToday.map { .tab($0) }
            }
        }
    }

    enum TabLocation: Equatable {
        case favorite
        /// In the space's pinned section, at top level or inside a folder.
        case pinned(Space.ID)
        case today(Space.ID)
        case splitPane(spaceID: Space.ID, splitID: SplitViewItem.ID)
        /// A tab group's tab. `spaceID` is the space it is shown in for now:
        /// the active one when it shows the group (`shownPlace(ofTabGroup:)`).
        case tabGroup(spaceID: Space.ID, groupID: TabGroup.ID)
    }

    /// Where `moveItem` places an entry.
    public enum ItemDestination: Equatable, Hashable {
        /// A profile's favorites strip; nil means the active profile.
        case favorites(Profile.ID?)
        case section(spaceID: Space.ID, section: ItemContainerKind.SpaceSection)
        case folder(UUID)
        /// Among a tab group's members (tabs, and splits whole).
        case tabGroup(TabGroup.ID)
    }

    /// The container directly holding an entry.
    public enum ItemParent: Equatable, Hashable {
        case favorites(Profile.ID)
        case section(spaceID: Space.ID, section: ItemContainerKind.SpaceSection)
        case folder(UUID)
        case tabGroup(TabGroup.ID)
    }

    public internal(set) var profiles: [Profile]
    public private(set) var activeProfileID: Profile.ID
    public internal(set) var lastActiveSpaceByProfile: [Profile.ID: Space.ID]
    public internal(set) var spaces: [Space] {
        didSet { spacesDidChange(from: oldValue) }
    }
    public private(set) var activeSpaceID: Space.ID {
        didSet {
            followActiveSpaceInKeyWindow()
            refreshSelectionObservers()
        }
    }
    /// Favorites strip per profile (Arc `topAppsContainerIDs` keyed by profile).
    /// Observed per profile and per tab through `observation`, not as a whole.
    @ObservationIgnored public private(set) var favoritesByProfile: [Profile.ID: [Tab]] {
        didSet { favoritesDidChange(from: oldValue) }
    }
    public private(set) var topAppsContainerIDByProfile: [Profile.ID: UUID]
    /// Observed per space and per entry through `observation`, not as a whole.
    @ObservationIgnored public private(set) var contentBySpace: [Space.ID: SpaceContent] {
        didSet { contentDidChange(from: oldValue) }
    }
    /// Every tab group, one record each (`SidebarStore+TabGroups`). The
    /// `.tabGroup` rows in `contentBySpace` mirror these; write a group
    /// through `writeTabGroup`, never here or in a row.
    @ObservationIgnored public internal(set) var tabGroupsByID: [TabGroup.ID: TabGroup] = [:] {
        didSet { if tabGroupsByID != oldValue { observation.invalidate(.tabGroups) } }
    }
    public internal(set) var selectedItemID: UUID? {
        didSet {
            guard selectedItemID != oldValue else { return }
            takeFromOtherWindows(selectedItemID)
            refreshSelectionObservers()
            onSelectionChange?(oldValue, selectedItemID)
        }
    }
    /// Each change of `selectedItemID` (diagnostics: the shell traces who moved it).
    @ObservationIgnored public var onSelectionChange: ((UUID?, UUID?) -> Void)?
    /// tab/116: an extension's group was handed over to the person (shared or pinned); the shell
    /// removes it from the engine so its creator can no longer address it. (group, extension ID)
    @ObservationIgnored public var onExtensionGroupHandedOver: ((TabGroup.ID, String) -> Void)?
    /// tab/116: after every mutation (ExtensionTabGroupMirror compares the extensions' groups with
    /// what it last saw, so the person's edits go back to the engine).
    @ObservationIgnored public var onExtensionGroupsMayHaveChanged: (() -> Void)?
    /// tab/116: true inside `personsGroupEdit`, the person's own drag or menu choice. Only then
    /// does a tab moving into or out of an extension's group go back to the engine
    /// (ReArcTabSetGroup gives the group's creator control of the tab; security
    /// MERGE-tab-116-engine.md).
    @ObservationIgnored public private(set) var isPersonsGroupEdit = false
    public func personsGroupEdit<T>(_ body: () throws -> T) rethrows -> T {
        let was = isPersonsGroupEdit
        isPersonsGroupEdit = true
        defer { isPersonsGroupEdit = was }
        return try body()
    }
    public private(set) var closedTabStack = ClosedTabStack()
    public internal(set) var commandBarUsageBumps: [String: Int] = [:]
    public internal(set) var littleArcWindows: [LittleArcWindow] = []
    public internal(set) var archivedLittleArcWindows: [ArchivedLittleArcWindow] = []
    public private(set) var boostLibrariesByProfileID: [Profile.ID: ProfileBoostLibrary] = [:]
    public internal(set) var easelRefsByID: [UUID: SidebarEaselRef] = [:]
    public internal(set) var capturesByID: [UUID: CaptureRecord] = [:]
    /// Expanded folders. Arc keeps this per window (`StorableWindows.expandedItems`);
    /// ReArc windows share one sidebar, so it is per store.
    public internal(set) var expandedFolderIDs: Set<UUID> = []
    /// Closed and auto-archived tabs, newest last (Arc archive store).
    public internal(set) var archivedTabs: [ArchivedTabRecord] = []
    public internal(set) var autoArchiveThresholdByProfile: [Profile.ID: AutoArchiveThreshold] = [:]
    /// What a profile with no choice in `autoArchiveThresholdByProfile` archives after: the
    /// Mac's 12 hours unless the app sets its own (the iPhone sets 1 day). Not persisted,
    /// not in the snapshot and not in any sync record: each device reads its own default,
    /// and only a person's choice is ever saved.
    public var defaultAutoArchiveThreshold: AutoArchiveThreshold = .default
    /// Where `addNewTab` puts a new tab's row (Settings › General › New tabs open). The app
    /// sets it from its own defaults: not persisted here, not in the snapshot, not synced.
    @ObservationIgnored public var newTabPosition: NewTabPosition = .top
    /// Pinned tabs `addNewTab` made with no page yet: the first address one takes is the one it
    /// keeps as a pinned tab (`updateTab`), not the blank page it was made with. In memory only.
    @ObservationIgnored var pinnedTabsAwaitingAddress: Set<Tab.ID> = []
    /// Ad and tracker blocking per profile; a profile without an entry is Off
    /// (`SidebarStore+ContentBlocking.swift`).
    public internal(set) var contentBlockingByProfile: [Profile.ID: ContentBlockingSettings] = [:]
    /// Whether this install was new or existing when blocking arrived, and its one-time offer.
    public internal(set) var contentBlockingRollout = ContentBlockingRollout()
    /// Each browser window's focused space (Arc `focusedSpaceID` per window).
    /// The key window's entry always equals `activeSpaceID`; not persisted.
    public internal(set) var focusedSpaceByWindow: [SidebarWindowID: Space.ID] = [:]
    /// The window whose space and selection `activeSpaceID` / `selectedItemID` are.
    public internal(set) var keyWindowID: SidebarWindowID?
    /// What each other window shows, and on which space; the key window's is
    /// `selectedItemID` (SidebarStore+Windows). Not persisted.
    public internal(set) var selectionByWindow: [SidebarWindowID: WindowSelection] = [:]
    /// Windows that have closed (`unregisterWindow`). A closed window's view
    /// lives a moment longer than its window: it shows nothing, never the key
    /// window's tab (SidebarStore+Windows). Not persisted.
    public internal(set) var closedWindows: Set<SidebarWindowID> = []
    public var autoPiPPolicy = AutoPiPPolicyState()
    /// Clock for last-active stamps and archive times (tests inject a fixed date).
    @ObservationIgnored public var now: () -> Date = { Date() }
    /// Whether a tab has a page open. Two rules ask, through `hasOpenPage`.
    /// When the selected item closes, only an open pin or favorite can take
    /// the selection: Arc goes to the empty state rather than load a saved pin
    /// (ARC-RECORDING-2026-11-06). When a space comes back on screen, only an
    /// open row can, a Today tab included (`restoredSelection`).
    /// The shell answers from its engines; on its own the model counts all.
    @ObservationIgnored public var isTabOpen: (Tab.ID) -> Bool = { _ in true }
    var selectionBySpace: [Space.ID: UUID] {
        didSet { refreshSelectionObservers() }
    }
    /// Spaces left with nothing selected (a closed pin's blank page): coming
    /// back shows them blank again, as Arc does, not a remembered or first tab.
    @ObservationIgnored var spacesLeftBlank: Set<Space.ID> = []
    /// Each window's ⇧/⌘-click selection (`SidebarMultiSelection`); not persisted.
    /// Set while one command closes several tabs (`closingAsOneBatch`).
    @ObservationIgnored var closedTabBatchID: UUID?
    @ObservationIgnored var multiSelectionByWindow: [SidebarWindowID?: SidebarMultiSelection] = [:]
    /// Fine-grained observation of the tree (`SidebarObservationKey`).
    @ObservationIgnored let observation = ObservationCells<SidebarObservationKey>()
    /// Sorted content, the id index and the other derived lookups.
    @ObservationIgnored let lookup = SidebarLookupCache()

    var onDidMutate: (() -> Void)?
    public private(set) var mutationJournal: SidebarMutationJournal

    /// `defaultProfileID` names the first profile; a new one unless the caller
    /// must meet the same profile again (the engine's storage is found by it).
    public init(spaces: [Space]? = nil, topAppsContainerID: UUID = UUID(), defaultProfileID: Profile.ID = UUID(),
                mutationJournal: SidebarMutationJournal? = nil) {
        self.mutationJournal = mutationJournal ?? SidebarMutationJournal()
        let defaultProfile = Profile.personalDefault(id: defaultProfileID)
        self.profiles = [defaultProfile]
        self.activeProfileID = defaultProfile.id
        self.lastActiveSpaceByProfile = [:]
        let initial: [Space]
        if let spaces, !spaces.isEmpty {
            initial = spaces.map { space in
                var copy = space
                copy.profileID = defaultProfile.id
                return copy
            }
        } else {
            initial = [Space(name: "Personal", profileID: defaultProfile.id)]
        }
        self.spaces = initial
        self.activeSpaceID = initial[0].id
        self.favoritesByProfile = [defaultProfile.id: []]
        self.topAppsContainerIDByProfile = [defaultProfile.id: topAppsContainerID]
        self.contentBySpace = [:]
        self.selectedItemID = nil
        self.selectionBySpace = [:]
        self.lastActiveSpaceByProfile = [defaultProfile.id: initial[0].id]
        self.boostLibrariesByProfileID = [defaultProfile.id: BoostLibraryOps.empty(for: defaultProfile.id)]
    }

    // MARK: - Profiles

    public var activeProfile: Profile {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles[0]
    }

    public func profile(withID id: Profile.ID) -> Profile? {
        profiles.first(where: { $0.id == id })
    }

    /// The profile's listed spaces, archived ones left out (`archivedSpaces(in:)`).
    public func spaces(in profileID: Profile.ID) -> [Space] {
        RankedSortable.sortedSpaces(spaces.filter { $0.profileID == profileID && !$0.isArchived })
    }

    /// The active profile's spaces as the strip lists them, its containers' included.
    public var spacesInActiveProfile: [Space] {
        spaces(listedIn: activeProfileID)
    }

    @discardableResult
    public func addProfile(
        name: String,
        avatar: ProfileAvatarDescriptor = .personalDefault(),
        themeColor: SpaceTheme = .default,
        createInitialSpace: Bool = true
    ) -> Profile {
        let profile = Profile(name: name, avatar: avatar, themeColor: themeColor)
        profiles.append(profile)
        boostLibrariesByProfileID[profile.id] = BoostLibraryOps.empty(for: profile.id)
        // A profile made once blocking has arrived starts with it on: it has no pages that could break.
        if contentBlockingRollout.isDecided { contentBlockingByProfile[profile.id] = .newProfile }
        favoritesByProfile[profile.id] = []
        topAppsContainerIDByProfile[profile.id] = UUID()
        guard createInitialSpace else {
            notifyMutation()
            return profile
        }
        let space = Space(name: "Space 1", theme: themeColor, profileID: profile.id, sortRank: rankForNewSpace())
        spaces.append(space)
        contentBySpace[space.id] = SpaceContent()
        lastActiveSpaceByProfile[profile.id] = space.id
        notifyMutation(.insertSpace(id: space.id, sortRank: space.sortRank))
        return profile
    }

    @discardableResult
    public func setProfileAvatar(_ avatar: ProfileAvatarDescriptor, for id: Profile.ID) -> ProfileMutationError? {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return .profileNotFound }
        guard profiles[index].avatar != avatar else { return nil }
        profiles[index].avatar = avatar
        notifyMutation()
        return nil
    }

    @discardableResult
    public func updateProfile(_ id: Profile.ID, from draft: ProfileDraft) -> ProfileMutationError? {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return .profileNotFound }
        guard draft.canSave else { return .duplicateName }
        profiles[index].name = draft.trimmedName
        profiles[index].avatar = draft.avatar
        profiles[index].themeColor = draft.themeColor
        notifyMutation()
        return nil
    }

    public func renameProfile(_ id: Profile.ID, to name: String) -> ProfileMutationError? {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            return .profileNotFound
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .duplicateName }
        profiles[index].name = trimmed
        notifyMutation()
        return nil
    }

    /// Deletes a profile. Without `deletingSpaces` it must own no spaces; with
    /// it, the profile's spaces (and their tabs) go too (Arc DeleteProfileDialog).
    /// Its containers go with it, spaces and all (`profilesDeleted(with:)`).
    @discardableResult
    public func deleteProfile(_ id: Profile.ID, deletingSpaces: Bool = false) -> ProfileMutationError? {
        guard profiles.contains(where: { $0.id == id }) else { return .profileNotFound }
        let doomed = profilesDeleted(with: id)
        guard profiles.count > doomed.count else { return .cannotDeleteLastProfile }
        let owned = spaces.filter { doomed.contains($0.profileID) }
        if !owned.isEmpty, !deletingSpaces { return .profileOwnsSpaces(count: owned.count) }
        for space in owned {
            spaces.removeAll { $0.id == space.id }
            dropSpaceState(space.id)
            mutationJournal.record(.deleteSpace(id: space.id))
        }
        for id in doomed {
            profiles.removeAll { $0.id == id }
            // Its Little ReArc windows, archived ones included, go with it (S-07).
            littleArcWindows.removeAll { $0.profileID == id }
            archivedLittleArcWindows.removeAll { $0.window.profileID == id }
            lastActiveSpaceByProfile[id] = nil
            favoritesByProfile[id] = nil
            topAppsContainerIDByProfile[id] = nil
            autoArchiveThresholdByProfile[id] = nil
            contentBlockingByProfile[id] = nil
            // Its tab groups' pages were in its storage.
            for group in tabGroupsByID.values where group.profileID == id {
                tabGroupsByID[group.id] = nil
                mutationJournal.record(.deleteItem(id: group.id))
            }
        }
        // Archived spaces of other profiles stay archived; one listed space is needed.
        if visibleSpaces.isEmpty {
            let fallback = Space(name: "Personal", profileID: profiles[0].id,
                                 sortRank: spaces.isEmpty ? LexoRank.initial : rankForNewSpace())
            spaces.append(fallback)
            contentBySpace[fallback.id] = SpaceContent()
        }
        if doomed.contains(activeProfileID) || !spaces.contains(where: { $0.id == activeSpaceID }) {
            activeProfileID = visibleSpaces.contains(where: { $0.profileID == profiles[0].id })
                ? profiles[0].id
                : visibleSpaces[0].profileID
            activeSpaceID = spaces(in: activeProfileID).first?.id ?? visibleSpaces[0].id
            activateProfileSpaceMemory(for: activeProfileID)
            lastActiveSpaceByProfile[activeOwningProfileID] = activeSpaceID
            selectedItemID = restoredSelection(for: activeSpaceID)
        }
        notifyMutation()
        return nil
    }

    /// The profiles `deleteProfile(id)` removes: `id` and its containers.
    public func profilesDeleted(with id: Profile.ID) -> [Profile.ID] {
        [id] + containers(of: id).map(\.id)
    }

    public func moveProfile(from source: Int, to destination: Int) {
        guard profiles.indices.contains(source),
              destination >= 0, destination <= profiles.count,
              source != destination else { return }
        let profile = profiles.remove(at: source)
        let insertIndex = destination > source ? destination - 1 : destination
        profiles.insert(profile, at: min(max(insertIndex, 0), profiles.count))
        notifyMutation()
    }

    /// Selects a profile at its last active space, which may be one of its
    /// containers'. Selecting a container selects its space.
    public func selectProfile(_ id: Profile.ID) {
        guard id != activeProfileID, profiles.contains(where: { $0.id == id }) else { return }
        if isContainer(id) {
            if let space = spaces(in: id).first { selectSpace(space.id) }
            return
        }
        if spaces.contains(where: { $0.id == activeSpaceID }) {
            lastActiveSpaceByProfile[activeOwningProfileID] = activeSpaceID
        }
        activeProfileID = id
        // A profile may be empty after its last space chose another container.
        // Selecting it creates a landing space without repurposing another profile's space.
        if spaces(listedIn: id).isEmpty {
            _ = addSpace(name: "Space 1", profileID: id)
        }
        activateProfileSpaceMemory(for: id)
        notifyMutation()
    }

    private func activateProfileSpaceMemory(for profileID: Profile.ID) {
        let owner = owningProfileID(of: profileID)
        let candidates = spaces(listedIn: owner)
        guard !candidates.isEmpty else { return }
        let target: Space.ID
        if let remembered = lastActiveSpaceByProfile[owner],
           candidates.contains(where: { $0.id == remembered }) {
            target = remembered
        } else {
            target = candidates[0].id
        }
        selectSpaceWithinProfile(target)
    }

    /// The active profile follows the space: a container's space makes its container active.
    private func selectSpaceWithinProfile(_ id: Space.ID) {
        guard let target = space(withID: id),
              owningProfileID(of: target.profileID) == activeOwningProfileID else { return }
        activeProfileID = target.profileID
        guard id != activeSpaceID else { return }
        rememberSelectionOnLeaving()
        activeSpaceID = id
        lastActiveSpaceByProfile[activeOwningProfileID] = id
        selectedItemID = restoredSelection(for: id)
    }

    // MARK: - Favorites

    public var favorites: [Tab] { favorites(in: activeProfileID) }

    public var topAppsContainerID: UUID { topAppsContainerID(for: activeProfileID) }

    public func favorites(in profileID: Profile.ID) -> [Tab] {
        observation.access(.favorites(profileID))
        return sortedFavorites(in: profileID)
    }

    public func topAppsContainerID(for profileID: Profile.ID) -> UUID {
        topAppsContainerIDByProfile[profileID] ?? profileID
    }

    /// The profile whose favorites strip holds `tabID`.
    public func favoriteOwner(of tabID: Tab.ID) -> Profile.ID? {
        if case .favorite(let owner) = indexed(tabID)?.place { return owner }
        return nil
    }

    /// The profile a tab's page keeps its data in: the owner of the favorites
    /// strip it sits in, else the profile of its space, else the active profile.
    /// The Mac's engines, Boosts and the iOS app's website data stores all ask this.
    public func profileID(ofTab tabID: Tab.ID) -> Profile.ID {
        if let owner = favoriteOwner(of: tabID) { return owner }
        // A group's tab, a pane of its split included, is in the group's profile, whichever
        // space shows the group, and when none does.
        if let groupID = lookupIndex()[tabID]?.place.tabGroupID, let group = tabGroupsByID[groupID] { return group.profileID }
        if let spaceID = spaceContaining(tabID: tabID), let space = space(withID: spaceID) { return space.profileID }
        // A group no space shows is in no space's rows, and keeps its tabs and its profile.
        if let group = tabGroupsByID.values.first(where: { group in group.tabs.contains { $0.id == tabID } }) { return group.profileID }
        return activeProfileID
    }

    // MARK: - Spaces

    public var activeSpace: Space {
        spaces.first(where: { $0.id == activeSpaceID }) ?? visibleSpaces.first ?? spaces[0]
    }

    /// Any space, archived ones included.
    public func space(withID id: Space.ID) -> Space? {
        spaces.first(where: { $0.id == id })
    }

    /// Every space but archived ones, in storage order.
    public var visibleSpaces: [Space] {
        spaces.filter { !$0.isArchived }
    }

    /// The space when it can be shown: it exists and is not archived.
    public func listedSpace(withID id: Space.ID) -> Space? {
        space(withID: id).flatMap { $0.isArchived ? nil : $0 }
    }

    @discardableResult
    public func addSpace(
        name: String,
        theme: SpaceTheme = .default,
        iconName: String = "circle.fill",
        profileID: Profile.ID? = nil,
        id: UUID? = nil
    ) -> Space {
        var owner = profileID.flatMap { profile(withID: $0)?.id } ?? activeProfileID
        // A container has exactly one space: another one goes to its parent's session.
        if isContainer(owner), !spaces(in: owner).isEmpty { owner = owningProfileID(of: owner) }
        let space = Space(
            id: id.flatMap { id in spaces.contains { $0.id == id } ? nil : id } ?? UUID(),
            name: name,
            theme: theme,
            iconName: iconName,
            profileID: owner,
            sortRank: rankForNewSpace()
        )
        spaces.append(space)
        notifyMutation(.insertSpace(id: space.id, sortRank: space.sortRank))
        return space
    }

    /// Deletes a space and its tabs; the last listed space cannot be deleted.
    /// An archived space can always be deleted (Settings › Profiles).
    @discardableResult
    public func removeSpace(_ id: Space.ID) -> Bool {
        guard let target = space(withID: id), target.isArchived || visibleSpaces.count > 1 else { return false }
        let wasActive = activeSpaceID == id
        spaces.removeAll { $0.id == id }
        dropSpaceState(id)
        if wasActive { leaveSpace(ownedBy: owningProfileID(of: target.profileID)) }
        notifyMutation(.deleteSpace(id: id))
        return true
    }

    /// The active space left the lists (deleted or archived): stay in the same
    /// profile when it still has a space, else go to the first listed one.
    func leaveSpace(ownedBy owner: Profile.ID) {
        guard let next = spaces(listedIn: owner).first ?? visibleSpaces.first else { return }
        activeSpaceID = next.id
        activeProfileID = next.profileID
        lastActiveSpaceByProfile[activeOwningProfileID] = activeSpaceID
        selectedItemID = restoredSelection(for: activeSpaceID)
    }

    private func dropSpaceState(_ id: Space.ID) {
        if let content = contentBySpace[id] {
            for folder in SidebarTree.folders(content.pinned) { expandedFolderIDs.remove(folder.id) }
            // The space's rows for tab groups go; the groups stay (the command bar lists them).
            for reference in SidebarTree.tabGroups(content.pinned + content.today) { expandedFolderIDs.remove(reference.id) }
        }
        contentBySpace[id] = nil
        selectionBySpace[id] = nil
        lastActiveSpaceByProfile = lastActiveSpaceByProfile.filter { $0.value != id }
    }

    @discardableResult
    public func renameSpace(_ id: Space.ID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = spaces.firstIndex(where: { $0.id == id }) else { return false }
        guard spaces[index].name != trimmed else { return true }
        spaces[index].name = trimmed
        notifyMutation(.upsertSpace(id: id))
        return true
    }

    public func setSpaceTheme(_ id: Space.ID, theme: SpaceTheme) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), spaces[index].theme != theme else { return }
        spaces[index].theme = theme
        notifyMutation(.upsertSpace(id: id))
    }

    /// An SF Symbol name or a short text glyph (emoji). It replaces a picture.
    public func setSpaceIcon(_ id: Space.ID, iconName: String) {
        let trimmed = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        let glyph = Space.isSymbolName(trimmed) ? trimmed : String(trimmed.prefix(2))
        guard spaces[index].iconName != glyph || spaces[index].iconPicture != nil else { return }
        spaces[index].iconName = glyph
        spaces[index].iconPicture = nil
        notifyMutation(.upsertSpace(id: id))
    }

    /// A picture as the space's icon (`SpaceIconImage`), or nil to show its glyph again.
    /// Only a picture `SpaceIconImage.image(from:)` can draw is kept (security SI-03).
    public func setSpacePicture(_ id: Space.ID, picture: Data?) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), spaces[index].iconPicture != picture else { return }
        if let picture, SpaceIconImage.drawable(picture) == nil { return }
        spaces[index].iconPicture = picture
        notifyMutation(.upsertSpace(id: id))
    }

    public func selectSpace(_ id: Space.ID) {
        guard id != activeSpaceID, listedSpace(withID: id) != nil else { return }
        rememberSelectionOnLeaving()
        if let profileID = space(withID: id)?.profileID, profileID != activeProfileID {
            activeProfileID = profileID
        }
        activeSpaceID = id
        if let profileID = space(withID: id)?.profileID {
            lastActiveSpaceByProfile[owningProfileID(of: profileID)] = id
        }
        selectedItemID = restoredSelection(for: id)
        notifyMutation(.focusSpace(spaceID: id))
    }

    /// Ctrl+1…9: the Nth space (0-based) of the active profile.
    @discardableResult
    public func selectSpace(atIndex index: Int) -> Bool {
        let profileSpaces = spacesInActiveProfile
        guard profileSpaces.indices.contains(index) else { return false }
        selectSpace(profileSpaces[index].id)
        return true
    }

    public func cycleSpace(forward: Bool = true) {
        let profileSpaces = spacesInActiveProfile
        guard profileSpaces.count > 1,
              let index = profileSpaces.firstIndex(where: { $0.id == activeSpaceID }) else { return }
        let count = profileSpaces.count
        let next = forward ? (index + 1) % count : (index - 1 + count) % count
        selectSpace(profileSpaces[next].id)
    }

    /// Moves `spaces[index]` to another profile (SidebarStore+SpaceProfile).
    /// The old profile's space memory must not point at a space it lost, and
    /// the space on screen stays on screen: the active profile follows it.
    /// Memory is per owning profile, so a move into or out of one of the
    /// profile's own containers keeps it.
    func reassignSpaceProfile(at index: Int, to profileID: Profile.ID, sortRank: String) {
        let id = spaces[index].id
        let source = owningProfileID(of: spaces[index].profileID)
        let storage = spaces[index].profileID
        spaces[index].profileID = profileID
        spaces[index].sortRank = sortRank
        if storage != profileID { tabGroupsFollowSpace(id, to: profileID) }
        let destination = owningProfileID(of: profileID)
        if source != destination, lastActiveSpaceByProfile[source] == id {
            lastActiveSpaceByProfile[source] = spaces(listedIn: source).first?.id
        }
        if activeSpaceID == id {
            activeProfileID = profileID
            lastActiveSpaceByProfile[destination] = id
        }
    }

    /// The space's boost switch (Arc's per-space boost policy). Callers reinstall open tabs' boosts.
    public func setSpaceBoostsEnabled(_ enabled: Bool, for spaceID: Space.ID) {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }), spaces[index].boostsEnabled != enabled else { return }
        spaces[index].boostsEnabled = enabled
        notifyMutation(.upsertSpace(id: spaceID))
    }

    public func setUnpinnedShared(_ shared: Bool, for spaceID: Space.ID) {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        spaces[index].unpinnedShared = shared
        notifyMutation()
    }

    // MARK: - Lookup

    public func content(for spaceID: Space.ID) -> SpaceContent {
        observation.access(.spaceContent(spaceID))
        return sortedContent(for: spaceID)
    }

    /// The rows of a space's sections in display order, without their values.
    /// A reader is notified when rows are added, removed, moved or nested
    /// differently, not when a row's tab changes (read that by id).
    public func outline(for spaceID: Space.ID) -> SidebarSpaceOutline {
        observation.access(.spaceOutline(spaceID))
        if let cached = lookup.outlines[spaceID] { return cached }
        let outline = SidebarSpaceOutline(sortedContent(for: spaceID))
        lookup.outlines[spaceID] = outline
        return outline
    }

    /// Selectable sidebar rows in display order: the space's profile
    /// favorites, then pinned (folder contents inline), then today. Splits
    /// count as one row; folders themselves are not rows here.
    public func displayEntries(in spaceID: Space.ID? = nil) -> [SidebarEntry] {
        displayRows(in: spaceID ?? activeSpaceID).entries
    }

    /// `displayEntries(in:)` and its ids, cached until the tree changes.
    func displayRows(in id: Space.ID) -> (entries: [SidebarEntry], ids: Set<UUID>) {
        let profileID = space(withID: id)?.profileID ?? activeProfileID
        observation.access(.spaceContent(id))
        observation.access(.favorites(profileID))
        if let cached = lookup.display[id] { return cached }
        let content = sortedContent(for: id)
        let entries = sortedFavorites(in: profileID).map { SidebarEntry.tab($0) } + content.pinnedLeaves + content.todayLeaves
        let rows = (entries, Set(entries.map(\.id)))
        lookup.display[id] = rows
        return rows
    }

    public func displayTabs(in spaceID: Space.ID? = nil) -> [Tab] {
        displayEntries(in: spaceID).flatMap { entry -> [Tab] in
            switch entry {
            case .tab(let tab): return [tab]
            case .split(let split): return split.tabs
            case .easel, .folder, .tabGroup: return []
            }
        }
    }

    public var selectedTab: Tab? {
        guard let selectedItemID else { return nil }
        if easelRef(withSidebarID: selectedItemID) != nil { return nil }
        if let split = split(withID: selectedItemID) {
            return tab(withID: split.focusTabID)
        }
        return tab(withID: selectedItemID)
    }

    public var selectedTabID: Tab.ID? { selectedTab?.id }

    /// A split: a row of a section or a folder, or a member of a tab group.
    public func split(withID id: UUID) -> SplitViewItem? {
        guard let item = indexed(id), case .split(let split) = item.entry else { return nil }
        switch item.place {
        case .tree, .groupSplit: return split
        case .favorite, .splitPane, .groupTab, .groupPane: return nil
        }
    }

    public func tab(withID id: Tab.ID) -> Tab? {
        guard case .tab(let tab) = indexed(id)?.entry else { return nil }
        return tab
    }

    public func kind(of id: Tab.ID) -> Tab.Kind? {
        switch locate(id) {
        case .favorite: return .favorite
        case .pinned: return .pinned
        case .today, .tabGroup: return .today
        case .splitPane: return nil
        case nil: return nil
        }
    }

    /// The entry with `id` anywhere in a space tree or favorites strip.
    public func entry(withID id: UUID) -> SidebarEntry? {
        guard let item = indexed(id) else { return nil }
        switch item.place {
        case .favorite, .tree:
            // A folder's value includes its children, which change without its own cell;
            // so does a tab group's row.
            if item.entry.isFolder || item.entry.isTabGroup, case .tree(let spaceID, _, _) = item.place {
                observation.access(.spaceContent(spaceID))
            }
            return item.entry
        case .groupTab, .groupSplit:
            return item.entry
        case .splitPane, .groupPane:
            return nil
        }
    }

    /// The container directly holding `id` (folder, section, favorites strip or tab group).
    public func parent(of id: UUID) -> ItemParent? {
        switch indexed(id)?.place {
        case .favorite(let owner): return .favorites(owner)
        case .tree(let spaceID, let section, let folderID):
            return folderID.map { .folder($0) } ?? .section(spaceID: spaceID, section: section)
        case .groupTab(let groupID), .groupSplit(let groupID): return .tabGroup(groupID)
        case .splitPane, .groupPane, nil: return nil
        }
    }

    /// Sorted children of a container.
    public func entries(in parent: ItemParent) -> [SidebarEntry] {
        switch parent {
        case .favorites(let profileID):
            return favorites(in: profileID).map { .tab($0) }
        case .section(let spaceID, let section):
            return sectionEntries(for: section, spaceID: spaceID)
        case .folder(let folderID):
            return folder(withID: folderID)?.children ?? []
        case .tabGroup(let groupID):
            return (tabGroup(withID: groupID)?.members ?? []).map(\.entry)
        }
    }

    // MARK: - Tab mutation

    /// `tabID` is the new tab's identity: a page that already has a shell
    /// identity (a Peek expanded into a tab) keeps it.
    @discardableResult
    public func addTab(
        kind: Tab.Kind,
        title: String,
        url: URL,
        in spaceID: Space.ID? = nil,
        tabID: Tab.ID = UUID()
    ) -> Tab {
        switch kind {
        case .favorite:
            let profileID = spaceID.flatMap { space(withID: $0)?.profileID } ?? activeProfileID
            var tab = Tab(id: tabID, kind: kind, title: title, url: url, lastActiveAt: now())
            let existing = favorites(in: profileID)
            tab.sortRank = rankForNewFavorite(at: existing.count, profileID: profileID)
            favoritesByProfile[profileID, default: []].append(tab)
            notifyMutation(.insertItem(
                id: tab.id,
                spaceID: nil,
                container: .favorite,
                sortRank: tab.sortRank
            ))
            return tab
        case .pinned:
            let id = spaceID ?? activeSpaceID
            var content = contentBySpace[id] ?? SpaceContent()
            let rank = rankBelowAll(content.pinned)
            let tab = Tab(id: tabID, kind: kind, title: title, url: url, sortRank: rank, lastActiveAt: now())
            content.pinned.append(.tab(tab))
            contentBySpace[id] = content
            notifyMutation(.insertItem(id: tab.id, spaceID: id, container: .pinned, sortRank: rank))
            return tab
        case .today:
            let id = spaceID ?? activeSpaceID
            var content = contentBySpace[id] ?? SpaceContent()
            let rank = rankAboveAll(content.today)
            let tab = Tab(id: tabID, kind: kind, title: title, url: url, sortRank: rank, lastActiveAt: now())
            content.today.insert(.tab(tab), at: 0)
            contentBySpace[id] = content
            notifyMutation(.insertItem(id: tab.id, spaceID: id, container: .unpinned, sortRank: rank))
            return tab
        }
    }

    /// A Today tab below the space's others, where tabs nobody opened by
    /// hand collect (an import's extensions' welcome pages); not selected.
    @discardableResult
    public func appendTodayTab(title: String, url: URL, in spaceID: Space.ID? = nil) -> Tab {
        let id = spaceID ?? activeSpaceID
        var content = contentBySpace[id] ?? SpaceContent()
        let rank = rankBelowAll(content.today)
        let tab = Tab(kind: .today, title: title, url: url, sortRank: rank, lastActiveAt: now())
        content.today.append(.tab(tab))
        contentBySpace[id] = content
        notifyMutation(.insertItem(id: tab.id, spaceID: id, container: .unpinned, sortRank: rank))
        return tab
    }

    /// Removes a tab and records it for ⇧⌘T. Pinned and Today tabs also go to
    /// the archive (Arc keywords for Archive Tab include "Close"); a favorite
    /// is deleted (`unloadFavorite` is the Cmd+W path for favorites).
    public func closeTab(_ id: Tab.ID) {
        recordClosedTabIfNeeded(tabID: id)
        if let splitLocation = splitContaining(tabID: id) {
            let split = splitLocation.split
            if split.tabs.count == 2, let parent = parent(of: split.id) {
                var remaining = split.tabs.first(where: { $0.id != id })!
                var entries = entries(in: parent)
                let splitIndex = entries.firstIndex(where: { $0.id == split.id })
                entries.removeAll { $0.id == split.id }
                if comesApartInPlace(parent) {
                    // In a folder or a tab group the pane left takes the split's own place: the
                    // place it was split from (`memberPlacements`) is a section's.
                    remaining.sortRank = split.sortRank
                    entries.insert(.tab(remaining), at: splitIndex ?? entries.count)
                } else {
                    let target = split.memberPlacements[remaining.id].map { index(for: $0) } ?? entries.count
                    entries.insert(.tab(remaining), at: min(target, entries.count))
                }
                setEntries(entries, in: parent)
                if selectedItemID == id || selectedItemID == split.id {
                    selectedItemID = remaining.id
                }
                notifyGroupOrPlain(parent)
                return
            }
            if split.tabs.count <= 2 {
                closeSplit(split.id)
            } else {
                var remaining = split
                let removedIndex = remaining.tabs.firstIndex(where: { $0.id == id })!
                remaining.tabs.remove(at: removedIndex)
                remaining.widthFactors.removeValue(forKey: id)
                remaining.memberPlacements.removeValue(forKey: id)
                if remaining.focusTabID == id {
                    remaining.focusTabID = remaining.tabs[min(removedIndex, remaining.tabs.count - 1)].id
                }
                remaining.widthFactors = SplitViewItem.normalizedFactors(remaining.widthFactors, tabIDs: remaining.tabs.map(\.id))
                replaceSplit(remaining)
                notifyGroupOrPlain(parent(of: split.id))
            }
            return
        }
        guard let location = locate(id) else { return }
        if let tab = tab(withID: id), case .pinned(let spaceID) = location {
            appendArchiveRecord(tab, spaceID: spaceID, reason: .manual)
        } else if let tab = tab(withID: id), case .today(let spaceID) = location {
            appendArchiveRecord(tab, spaceID: spaceID, reason: .manual)
        } else if let tab = tab(withID: id), case .tabGroup(let spaceID, _) = location {
            // Closing a group's tab takes it out of the group, in every space that shows it.
            appendArchiveRecord(tab, spaceID: spaceID, reason: .manual)
        }
        let ordered = displayEntries()
        let index = ordered.firstIndex(where: { $0.id == id })
        removeFromContainer(id)
        reconcileSelectionAfterRemoval(removedID: id, priorIndex: index)
        if case .tabGroup(_, let groupID) = location {
            notifyMutation(.upsertItem(id: groupID))
        } else {
            notifyMutation(.deleteItem(id: id))
        }
    }

    /// Cmd+W on a favorite: Arc unloads it and keeps it in the strip. The model
    /// only moves selection away; the shell drops the tab's engine.
    @discardableResult
    public func unloadFavorite(_ id: Tab.ID) -> Bool {
        guard case .favorite = locate(id) else { return false }
        if selectedItemID == id {
            let ordered = displayEntries()
            let index = ordered.firstIndex(where: { $0.id == id }) ?? 0
            selectedItemID = closeSuccessor(in: ordered.filter { $0.id != id }, at: index)
            notifyMutation()
        }
        return true
    }

    /// Closes the split item and all contained tabs; ⇧⌘T brings the split back.
    public func closeSplit(_ splitID: SplitViewItem.ID) {
        guard let location = locateSplit(splitID),
              let split = split(withID: splitID) else { return }
        recordClosedSplit(splitID)
        let closedFromGroup = tabGroupID(holding: splitID)
        let priorIndex = displayEntries(in: location.spaceID).firstIndex(where: { $0.id == splitID })
        // From the section's top level or from the folder holding it.
        removeFromContainer(splitID)
        let tabIDs = Set(split.tabs.map(\.id))
        if let selected = selectedItemID, tabIDs.contains(selected) || selected == splitID {
            reconcileSelectionAfterRemoval(removedID: splitID, priorIndex: priorIndex)
        }
        // A group's split is not an item of its own on disk or in iCloud: the group changed.
        if let groupID = closedFromGroup { notifyMutation(.upsertItem(id: groupID)) } else { notifyMutation(.deleteItem(id: splitID)) }
    }

    /// Reorders an entry within the container that holds it (favorites strip,
    /// section, or folder). `destinationIndex` is the index after removal.
    @discardableResult
    public func moveTab(_ id: Tab.ID, to destinationIndex: Int) -> Bool {
        guard let parent = parent(of: id) else { return false }
        return moveItem(id, to: destination(for: parent), index: destinationIndex)
    }

    @discardableResult
    public func moveEntry(_ id: UUID, to destinationIndex: Int, in spaceID: Space.ID, section: ItemContainerKind.SpaceSection) -> Bool {
        moveItem(id, to: .section(spaceID: spaceID, section: section), index: destinationIndex)
    }

    /// Moves an entry to any container: reorder, pin/unpin across sections,
    /// favorite/unfavorite, into or out of folders, or to another space.
    /// Rules: favorites hold plain tabs; folders hold tabs, splits, easels and
    /// folders and live in the pinned section; Today holds no folders; split panes move with
    /// their split; a tab group holds tabs and splits of its own profile (a split whole,
    /// never one pane), and its
    /// row stays in its own space, in either section. Tab kinds follow the
    /// destination. `index` counts the destination's children after the entry
    /// is removed.
    @discardableResult
    public func moveItem(_ id: UUID, to destination: ItemDestination, index: Int) -> Bool {
        guard let source = parent(of: id), let entry = entry(withID: id) else { return false }
        let target = resolvedParent(destination)
        guard canPlace(entry, in: target) else { return false }
        // Pinning an extension's group hands it over to the person (tab/116), once the row is pinned.
        var pinnedGroup: TabGroup.ID?
        if case .tabGroup(let reference) = entry, case .section(_, .pinned) = target { pinnedGroup = reference.groupID }
        defer {
            if let group = pinnedGroup, case .section(_, .pinned)? = parent(of: id) { handOverExtensionGroup(group) }
        }

        var removed = entry
        if case .favorites(let profileID) = source {
            favoritesByProfile[profileID]?.removeAll { $0.id == id }
        } else {
            removeFromContainer(id)
        }

        let kind: Tab.Kind
        switch target {
        case .favorites: kind = .favorite
        case .section(_, .pinned), .folder: kind = .pinned
        case .section(_, .unpinned), .tabGroup: kind = .today
        }
        removed = SidebarTree.settingKind(kind, on: removed)

        let siblings = entries(in: target)
        let clamped = max(0, min(index, siblings.count))
        let rank = rankForNewItem(in: siblings, atIndex: clamped)
        var single = [removed]
        updateEntryRank(id, in: &single, newRank: rank)
        removed = single[0]

        switch target {
        case .favorites(let profileID):
            guard case .tab(let tab) = removed else { return false }
            favoritesByProfile[profileID, default: []].append(tab)
            notifyMutation(.moveItem(id: id, spaceID: nil, container: .favorite, sortRank: rank))
        case .section(let spaceID, let section):
            var entries = sectionEntries(for: section, spaceID: spaceID)
            entries.append(removed)
            setSectionEntries(entries, for: section, spaceID: spaceID)
            let container: SidebarItemContainer = section == .pinned ? .pinned : .unpinned
            notifyMutation(.moveItem(id: id, spaceID: spaceID, container: container, sortRank: rank))
        case .folder(let folderID):
            insertIntoFolder(removed, folderID: folderID)
            notifyMutation(.placeItemInFolder(id: id, folderID: folderID, sortRank: rank))
        case .tabGroup(let groupID):
            guard let member = TabGroupMember(removed) else { return false }
            insertIntoTabGroup(member, groupID: groupID)
            notifyMutation(.upsertItem(id: groupID))
        }
        // The group a tab left changed too.
        if case .tabGroup(let groupID) = source, target != source { mutationJournal.record(.upsertItem(id: groupID)) }

        // The selected tab or split joined a group that is closed here: the group opens, so the page on screen keeps its row.
        if id == selectedItemID, case .tabGroup = target { openTabGroupRow(holding: id) }
        if let selected = selectedItemID, !displayEntries().contains(where: { $0.id == selected }) {
            selectedItemID = restoredSelection(for: activeSpaceID)
        }
        return true
    }

    /// Drop before or after a row: moves `id` into the container holding
    /// `targetID`, next to it (sidebar drag feedback line).
    @discardableResult
    public func moveItem(_ id: UUID, relativeTo targetID: UUID, after: Bool) -> Bool {
        guard id != targetID, let parent = parent(of: targetID) else { return false }
        let siblings = entries(in: parent).filter { $0.id != id }
        guard let targetIndex = siblings.firstIndex(where: { $0.id == targetID }) else { return false }
        return moveItem(id, to: destination(for: parent), index: after ? targetIndex + 1 : targetIndex)
    }

    /// A tab group's tab leaves its group to be pinned, in the space it is shown in.
    @discardableResult
    public func pinTab(_ id: Tab.ID) -> Bool {
        let spaceID: Space.ID
        switch locate(id) {
        case .today(let space), .tabGroup(let space, _): spaceID = space
        default: return false
        }
        guard case .tab = entry(withID: id) else { return false }
        let count = sectionEntries(for: .pinned, spaceID: spaceID).count
        return moveItem(id, to: .section(spaceID: spaceID, section: .pinned), index: count)
    }

    /// Moves a pinned tab (top level or in a folder) to the top of Today.
    @discardableResult
    public func unpinTab(_ id: Tab.ID) -> Bool {
        guard case .pinned(let spaceID) = locate(id), case .tab = entry(withID: id) else { return false }
        return moveItem(id, to: .section(spaceID: spaceID, section: .unpinned), index: 0)
    }

    /// Adds a pinned or Today tab to its space's profile favorites (end of strip).
    @discardableResult
    public func addToFavorites(_ id: Tab.ID) -> Bool {
        guard let spaceID = spaceContaining(tabID: id),
              case .tab = entry(withID: id),
              let profileID = space(withID: spaceID)?.profileID else { return false }
        return moveItem(id, to: .favorites(profileID), index: favorites(in: profileID).count)
    }

    /// A title or address that is the tab's already changes nothing: no journal entry, no
    /// save, nothing for sync (`updateTabInStore` says so). A page says its address and
    /// title again whenever a load of its ends (a frame of it loads, or it reloads itself),
    /// and each of those was an `upsertItem` and a save of the sidebar every few minutes on
    /// an idle Mac.
    public func updateTab(_ id: Tab.ID, title: String? = nil, url: URL? = nil) {
        // A new tab that opened as a pinned tab with no page yet (`addNewTab`): its first page
        // is the one it is pinned at.
        let isFirstAddress = url.map { !BlankTab.isBlank($0) && pinnedTabsAwaitingAddress.remove(id) != nil } ?? false
        guard updateTabInStore(id, { tab in
            if let title { tab.title = title }
            if let url {
                tab.url = url
                tab.faviconToken = Tab.makeFaviconToken(for: url)
            }
            if isFirstAddress, tab.kind == .pinned {
                tab.savedURL = tab.url
                tab.savedTitle = tab.title
            }
        }) else { return }
        notifyMutation(.upsertItem(id: id))
    }

    /// Sets (or with nil/blank clears) the user title that overrides the page title.
    /// `automatic`: Max › Tidy Tab Titles set it, so a later tidy may replace it.
    @discardableResult
    public func renameTab(_ id: Tab.ID, to title: String?, automatic: Bool = false) -> Bool {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let isThere = tab(withID: id) != nil
        let changed = updateTabInStore(id) { tab in
            tab.customTitle = custom
            tab.customTitleIsAutomatic = automatic && custom != nil
        }
        // The name it has already (a rename confirmed as it was, a tidy that gives the same
        // title again) is no change to journal.
        if changed { notifyMutation(.upsertItem(id: id)) }
        return isThere || changed
    }

    /// This Mac's state: saved, not journaled for sync. A tab that is read or unread already
    /// is left as it is, and nothing is saved.
    public func setUnread(_ isUnread: Bool, for id: Tab.ID) {
        guard updateTabInStore(id, { $0.isUnread = isUnread }) else { return }
        notifyMutation()
    }

    /// Copies a tab right below itself; a favorite's copy opens at the top of Today.
    @discardableResult
    public func duplicateTab(_ id: Tab.ID) -> Tab? {
        guard let original = tab(withID: id), let parent = parent(of: id) else { return nil }
        if case .favorites = parent {
            let copy = addTab(kind: .today, title: original.title, url: original.url)
            renameTab(copy.id, to: original.customTitle, automatic: original.customTitleIsAutomatic)
            setCustomIcon(original.customIcon, for: copy.id)
            return tab(withID: copy.id)
        }
        let siblings = entries(in: parent)
        guard let sourceIndex = siblings.firstIndex(where: { $0.id == id }) else { return nil }
        let rank = rankForNewItem(in: siblings, atIndex: sourceIndex + 1)
        var copy = Tab(
            kind: original.kind,
            title: original.title,
            url: original.url,
            sortRank: rank,
            customTitle: original.customTitle,
            lastActiveAt: now(),
            savedURL: original.savedURL,
            savedTitle: original.savedTitle,
            customIcon: original.customIcon
        )
        copy.customTitleIsAutomatic = original.customTitleIsAutomatic
        switch parent {
        case .favorites:
            return nil
        case .section(let spaceID, let section):
            var entries = sectionEntries(for: section, spaceID: spaceID)
            entries.append(.tab(copy))
            setSectionEntries(entries, for: section, spaceID: spaceID)
            let container: SidebarItemContainer = section == .pinned ? .pinned : .unpinned
            notifyMutation(.insertItem(id: copy.id, spaceID: spaceID, container: container, sortRank: rank))
        case .folder(let folderID):
            insertIntoFolder(.tab(copy), folderID: folderID)
            notifyMutation(.placeItemInFolder(id: copy.id, folderID: folderID, sortRank: rank))
        case .tabGroup(let groupID):
            insertIntoTabGroup(copy, groupID: groupID)
            notifyMutation(.upsertItem(id: groupID))
        }
        return copy
    }

    // MARK: - Selection

    public func selectTab(_ id: Tab.ID) {
        guard tab(withID: id) != nil else { return }
        if let splitLoc = splitContaining(tabID: id) {
            selectSplit(splitLoc.split.id, focusTabID: id)
            return
        }
        guard displayEntries().contains(where: { $0.id == id }) else { return }
        // A closed tab group shows none of its tabs: selecting one opens the group here.
        openTabGroupRow(holding: id)
        selectedItemID = id
        markActive(id)
        setUnread(false, for: id)
        notifyMutation()
    }

    public func selectSplit(_ splitID: SplitViewItem.ID, focusTabID: Tab.ID? = nil) {
        guard var split = split(withID: splitID) else { return }
        if let focusTabID, split.tabs.contains(where: { $0.id == focusTabID }) {
            split.focusTabID = focusTabID
            replaceSplit(split)
        }
        // A closed tab group shows none of its members: selecting its split opens the group here.
        openTabGroupRow(holding: splitID)
        selectedItemID = splitID
        if let focus = tab(withID: split.focusTabID) {
            markActive(focus.id)
            setUnread(false, for: focus.id)
        }
        notifyMutation()
    }

    @discardableResult
    public func focusTab(_ id: Tab.ID) -> Bool {
        guard tab(withID: id) != nil else { return false }
        if let splitLoc = splitContaining(tabID: id) {
            guard listedSpace(withID: splitLoc.spaceID) != nil else { return false }
            if activeSpaceID != splitLoc.spaceID { selectSpace(splitLoc.spaceID) }
            // A split in a closed folder: the folder opens, as for a tab in it.
            revealInFolders(splitLoc.split.id)
            selectSplit(splitLoc.split.id, focusTabID: id)
            return true
        }
        guard let location = locate(id) else { return false }
        switch location {
        case .pinned(let spaceID), .today(let spaceID), .tabGroup(let spaceID, _):
            // A tab in an archived space waits there; nothing brings the space back but Restore.
            if listedSpace(withID: spaceID) == nil { return false }
        default: break
        }
        switch location {
        case .favorite:
            if let owner = favoriteOwner(of: id), owner != activeProfileID { selectProfile(owner) }
            selectTab(id)
        case .pinned(let spaceID), .today(let spaceID):
            if activeSpaceID != spaceID { selectSpace(spaceID) }
            revealInFolders(id)
            selectTab(id)
        case .tabGroup(let spaceID, _):
            if activeSpaceID != spaceID { selectSpace(spaceID) }
            // `selectTab` opens the group's row when it is closed.
            selectTab(id)
        case .splitPane:
            break
        }
        return true
    }

    public func selectNextTab() { advanceSelection(by: 1) }
    public func selectPreviousTab() { advanceSelection(by: -1) }

    /// Stamps the tab's last-active time (auto-archive clock), without notifying.
    private func markActive(_ id: Tab.ID) {
        let stamp = now()
        updateTabInStore(id) { $0.lastActiveAt = stamp }
    }

    // MARK: - Closed tabs

    private func recordClosedTabIfNeeded(tabID: Tab.ID) {
        guard let tab = tab(withID: tabID), let location = locate(tabID) else { return }
        let spaceID: Space.ID
        let placement: ClosedTabPlacement
        // A pane's split may sit in a folder.
        var splitFolderID: UUID?
        switch location {
        case .favorite:
            guard let owner = favoriteOwner(of: tabID) else { return }
            spaceID = activeSpaceID
            placement = .favorite(profileID: owner, index: favorites(in: owner).firstIndex(where: { $0.id == tabID }) ?? 0)
        case .splitPane(let sid, let splitID):
            guard let split = split(withID: splitID), let section = locateSplit(splitID)?.section,
                  let splitParent = parent(of: splitID) else { return }
            spaceID = sid
            placement = .splitPane(
                splitID: splitID,
                paneIndex: split.tabs.firstIndex(where: { $0.id == tabID }) ?? 0,
                section: section,
                index: entries(in: splitParent).firstIndex(where: { $0.id == splitID }) ?? 0
            )
            splitFolderID = parentFolderID(of: splitID)
            if let groupID = tabGroupID(holding: splitID), let group = tabGroup(withID: groupID) {
                // A pane of a group's split: the existing placement and the existing optional
                // group fields, so a build that decodes the stack strictly still reads it. No
                // new case (security P-2).
                closedTabStack.push(ClosedTabRecord(
                    tab: tab, spaceID: spaceID, placement: placement, batchID: closedTabBatchID,
                    tabGroupID: groupID, tabGroupIndex: group.tabs.firstIndex(where: { $0.id == tabID })
                ))
                notifyMutation()
                return
            }
        case .pinned(let sid), .today(let sid):
            guard let parent = parent(of: tabID) else { return }
            let index = entries(in: parent).firstIndex(where: { $0.id == tabID }) ?? 0
            spaceID = sid
            switch parent {
            case .folder(let folderID): placement = .folder(folderID, index: index)
            case .section(_, let section): placement = .section(section, index: index)
            case .favorites, .tabGroup: return
            }
        case .tabGroup(let sid, let groupID):
            // Older builds read `placement`: beside the group's row.
            guard let place = tabGroupPlaces(of: groupID).first(where: { $0.spaceID == sid }) else { return }
            spaceID = sid
            placement = .section(place.section, index: sectionEntries(for: place.section, spaceID: sid).firstIndex(where: { $0.id == place.referenceID }) ?? 0)
            closedTabStack.push(ClosedTabRecord(
                tab: tab, spaceID: spaceID, placement: placement, batchID: closedTabBatchID,
                tabGroupID: groupID, tabGroupIndex: tabGroup(withID: groupID)?.tabs.firstIndex(where: { $0.id == tabID })
            ))
            notifyMutation()
            return
        }
        closedTabStack.push(ClosedTabRecord(tab: tab, spaceID: spaceID, placement: placement, batchID: closedTabBatchID,
                                            splitFolderID: splitFolderID))
        notifyMutation()
    }

    private func recordClosedSplit(_ splitID: SplitViewItem.ID) {
        guard let split = split(withID: splitID), let location = locateSplit(splitID), let parent = parent(of: splitID) else { return }
        let index = entries(in: parent).firstIndex(where: { $0.id == splitID }) ?? 0
        let focus = split.tabs.first(where: { $0.id == split.focusTabID }) ?? split.tabs[0]
        let placement: ClosedTabPlacement
        var groupID: TabGroup.ID?, groupIndex: Int?
        if case .folder(let folderID) = parent {
            placement = .folder(folderID, index: index)
        } else if case .tabGroup(let holder) = parent, let place = tabGroupPlaces(of: holder).first(where: { $0.spaceID == location.spaceID }) {
            // Older builds read `placement`: beside the group's row. This build reads the group fields.
            placement = .section(place.section, index: sectionEntries(for: place.section, spaceID: location.spaceID).firstIndex(where: { $0.id == place.referenceID }) ?? 0)
            (groupID, groupIndex) = (holder, tabGroup(withID: holder)?.tabIndex(ofMember: splitID))
        } else {
            placement = .section(location.section, index: index)
        }
        closedTabStack.push(ClosedTabRecord(
            tab: focus,
            spaceID: location.spaceID,
            placement: placement,
            split: split,
            batchID: closedTabBatchID,
            tabGroupID: groupID,
            tabGroupIndex: groupIndex
        ))
    }

    /// Forgets the closed tabs of a profile's spaces, so none of them can be
    /// reopened: their addresses go with the profile's website data (iOS,
    /// "Clear website data"; the Mac's Clear Browsing Data). A closed favourite
    /// counts as its strip owner's. A closed tab whose space is gone is
    /// forgotten too: nothing says whose it was. Other profiles' closed tabs
    /// stay. Returns how many were forgotten.
    @discardableResult
    public func forgetClosedTabs(ofProfile profileID: Profile.ID) -> Int {
        forgetClosedTabsForClear(ofProfile: profileID)
    }

    /// Forgets every profile's closed tabs (the Mac's Clear History, which
    /// clears every profile's history). Returns how many were forgotten.
    @discardableResult
    public func forgetAllClosedTabs() -> Int {
        forgetClosedTabsForClear(ofProfile: nil)
    }

    private func forgetClosedTabsForClear(ofProfile profileID: Profile.ID?) -> Int {
        let forgotten = closedTabStack.forgetForClear(ofProfile: profileID) { space(withID: $0)?.profileID }
        // Saved with the sidebar, not journaled for sync.
        if forgotten > 0 { notifyMutation() }
        return forgotten
    }

    /// Puts the newest closed tab back where it was: same container and index,
    /// back into its split if that split still has room. A missing folder
    /// falls back to the end of Pinned, a missing or archived space to the active one, a
    /// missing profile to the active profile's favorites.
    @discardableResult
    public func reopenMostRecentClosedTab() -> Tab? {
        guard let record = closedTabStack.popMostRecent() else { return nil }
        archivedTabs.removeAll { $0.id == record.tab.id }
        let spaceID = listedSpace(withID: record.spaceID) != nil ? record.spaceID : activeSpaceID
        let restored: Tab
        if let split = record.split {
            restored = reopenSplit(split, placement: record.placement, spaceID: spaceID, record: record)
        } else if case .splitPane(let splitID, let paneIndex, _, _)? = record.placement,
                  let rejoined = rejoinSplit(splitID, tab: record.tab, at: paneIndex) {
            restored = rejoined
        } else {
            let (parent, index) = reopenTarget(for: record, spaceID: spaceID)
            restored = insertReopened(record.tab, into: parent, at: index)
        }
        focusTab(restored.id)
        notifyMutation()
        return restored
    }

    private func reopenTarget(for record: ClosedTabRecord, spaceID: Space.ID) -> (ItemParent, Int) {
        // Back into its tab group while a listed space still shows the group.
        if let groupID = liveTabGroup(record.tabGroupID), let group = tabGroupsByID[groupID] {
            // The record keeps the tab's place in the flat list; a split is one member.
            return (.tabGroup(groupID), record.tabGroupIndex.map(group.memberIndex(forTabIndex:)) ?? group.members.count)
        }
        switch record.placement {
        case .favorite(let profileID, let index):
            let owner = profiles.contains(where: { $0.id == profileID }) ? profileID : activeProfileID
            return (.favorites(owner), index)
        case .splitPane(_, _, let section, let index):
            // Its split is gone or full. One that sat in a folder: the pane goes back to that folder.
            if let folderID = liveFolder(record.splitFolderID) { return (.folder(folderID), index) }
            return (.section(spaceID: spaceID, section: section), index)
        case .section(let section, let index):
            return (.section(spaceID: spaceID, section: section), index)
        case .folder(let folderID, let index):
            if let folderID = liveFolder(folderID) { return (.folder(folderID), index) }
            return (.section(spaceID: spaceID, section: .pinned), .max)
        case nil:
            return record.tab.kind == .pinned
                ? (.section(spaceID: spaceID, section: .pinned), .max)
                : (.section(spaceID: spaceID, section: .unpinned), 0)
        }
    }

    /// A fresh id, so the engine and sync treat the reopened tab as new.
    func reopenedCopy(of tab: Tab, kind: Tab.Kind, sortRank: String = "") -> Tab {
        var copy = Tab(
            kind: kind,
            title: tab.title,
            url: tab.url,
            faviconToken: tab.faviconToken,
            isUnread: tab.isUnread,
            sortRank: sortRank,
            customTitle: tab.customTitle,
            lastActiveAt: now(),
            savedURL: tab.savedURL,
            savedTitle: tab.savedTitle,
            customIcon: tab.customIcon
        )
        copy.customTitleIsAutomatic = tab.customTitleIsAutomatic
        // Reopen Closed Tab is an undo: the tab's "Keep from Auto-Archive" mark comes back with it.
        copy.isKeptFromAutoArchive = tab.isKeptFromAutoArchive
        return copy
    }

    private func insertReopened(_ tab: Tab, into parent: ItemParent, at index: Int) -> Tab {
        let siblings = entries(in: parent)
        let clamped = max(0, min(index, siblings.count))
        switch parent {
        case .favorites(let profileID):
            let copy = reopenedCopy(of: tab, kind: .favorite, sortRank: rankForNewFavorite(at: clamped, profileID: profileID))
            favoritesByProfile[profileID, default: []].append(copy)
            notifyMutation(.insertItem(id: copy.id, spaceID: nil, container: .favorite, sortRank: copy.sortRank))
            return copy
        case .section(let spaceID, let section):
            let kind: Tab.Kind = section == .pinned ? .pinned : .today
            let copy = reopenedCopy(of: tab, kind: kind, sortRank: rankForNewItem(in: siblings, atIndex: clamped))
            var entries = siblings
            entries.insert(.tab(copy), at: clamped)
            setSectionEntries(entries, for: section, spaceID: spaceID)
            let container: SidebarItemContainer = section == .pinned ? .pinned : .unpinned
            notifyMutation(.insertItem(id: copy.id, spaceID: spaceID, container: container, sortRank: copy.sortRank))
            return copy
        case .folder(let folderID):
            let copy = reopenedCopy(of: tab, kind: .pinned, sortRank: rankForNewItem(in: siblings, atIndex: clamped))
            insertIntoFolder(.tab(copy), folderID: folderID)
            notifyMutation(.placeItemInFolder(id: copy.id, folderID: folderID, sortRank: copy.sortRank))
            return copy
        case .tabGroup(let groupID):
            let copy = reopenedCopy(of: tab, kind: .today, sortRank: rankForNewItem(in: siblings, atIndex: clamped))
            insertIntoTabGroup(.tab(copy), groupID: groupID)
            notifyMutation(.upsertItem(id: groupID))
            return copy
        }
    }

    /// `id` when it is a tab group that can take a tab or a split back: one a listed space shows.
    func liveTabGroup(_ id: TabGroup.ID?) -> TabGroup.ID? {
        guard let id, tabGroupsByID[id] != nil,
              tabGroupPlaces(of: id).contains(where: { listedSpace(withID: $0.spaceID) != nil }) else { return nil }
        return id
    }

    private func rejoinSplit(_ splitID: SplitViewItem.ID, tab: Tab, at paneIndex: Int) -> Tab? {
        guard var split = split(withID: splitID), split.tabs.count < 4,
              let location = locateSplit(splitID), listedSpace(withID: location.spaceID) != nil else { return nil }
        // A group's panes are Today tabs, wherever the group's row sits.
        let inGroup = tabGroupID(holding: splitID)
        let copy = reopenedCopy(of: tab, kind: inGroup == nil && location.section == .pinned ? .pinned : .today)
        split.tabs.insert(copy, at: min(paneIndex, split.tabs.count))
        split.widthFactors[copy.id] = 1.0 / Double(split.tabs.count)
        split.widthFactors = SplitViewItem.normalizedFactors(split.widthFactors, tabIDs: split.tabs.map(\.id))
        replaceSplit(split)
        if let inGroup { mutationJournal.record(.upsertItem(id: inGroup)) }
        return copy
    }

    /// Rebuilds a closed split with fresh tab ids; returns its focused pane.
    private func reopenSplit(_ closed: SplitViewItem, placement: ClosedTabPlacement?, spaceID: Space.ID, record: ClosedTabRecord? = nil) -> Tab {
        var parent = ItemParent.section(spaceID: spaceID, section: .unpinned), index = 0
        // Back into its tab group, at its place among the members, while a listed space shows the group.
        if let groupID = liveTabGroup(record?.tabGroupID), let group = tabGroupsByID[groupID] {
            return reopenSplit(closed, in: .tabGroup(groupID), at: record?.tabGroupIndex.map(group.memberIndex(forTabIndex:)) ?? group.members.count,
                               kind: .today)
        }
        switch placement {
        case .section(let section, let i)?:
            (parent, index) = (.section(spaceID: spaceID, section: section), i)
        case .folder(let folderID, let i)?:
            // Back into its folder; a missing folder falls back to the end of Pinned, as a tab's does.
            if let folderID = liveFolder(folderID) { (parent, index) = (.folder(folderID), i) }
            else { (parent, index) = (.section(spaceID: spaceID, section: .pinned), .max) }
        case .favorite?, .splitPane?, nil:
            break
        }
        let kind: Tab.Kind = parent == .section(spaceID: spaceID, section: .unpinned) ? .today : .pinned
        return reopenSplit(closed, in: parent, at: index, kind: kind)
    }

    private func reopenSplit(_ closed: SplitViewItem, in parent: ItemParent, at index: Int, kind: Tab.Kind) -> Tab {
        let tabs = closed.tabs.map { reopenedCopy(of: $0, kind: kind) }
        let newID = Dictionary(uniqueKeysWithValues: zip(closed.tabs.map(\.id), tabs.map(\.id)))
        let siblings = entries(in: parent)
        let clamped = max(0, min(index, siblings.count))
        let split = SplitViewItem(
            orientation: closed.orientation,
            focusTabID: newID[closed.focusTabID],
            widthFactors: Dictionary(uniqueKeysWithValues: closed.widthFactors.compactMap { key, value in newID[key].map { ($0, value) } }),
            tabs: tabs,
            memberPlacements: Dictionary(uniqueKeysWithValues: closed.memberPlacements.compactMap { key, value in newID[key].map { ($0, value) } }),
            sortRank: rankForNewItem(in: siblings, atIndex: clamped),
            customIcon: closed.customIcon,
            title: closed.title
        )
        var entries = siblings
        entries.insert(.split(split), at: clamped)
        setEntries(entries, in: parent)
        if case .tabGroup(let groupID) = parent { mutationJournal.record(.upsertItem(id: groupID)) }
        return tabs.first(where: { $0.id == split.focusTabID }) ?? tabs[0]
    }

    /// Moves a plain tab (from anywhere in a space, folders included) to the
    /// top of another space's Today section.
    @discardableResult
    public func moveTab(_ id: Tab.ID, toSpace destinationSpaceID: Space.ID) -> Bool {
        guard listedSpace(withID: destinationSpaceID) != nil,
              tab(withID: id) != nil,
              let location = locate(id) else { return false }
        let wasSelected = selectedTabID == id
        switch location {
        case .favorite, .splitPane:
            return false
        case .pinned(let sid), .today(let sid):
            guard sid != destinationSpaceID else { return false }
        case .tabGroup:
            // Out of its group, wherever the group shows: it becomes the destination's own tab.
            break
        }
        guard moveItem(id, to: .section(spaceID: destinationSpaceID, section: .unpinned), index: 0) else {
            return false
        }
        if wasSelected {
            selectSpace(destinationSpaceID)
            selectTab(id)
        } else if selectedItemID == id {
            selectedItemID = restoredSelection(for: activeSpaceID)
        }
        notifyMutation()
        return true
    }

    public func bumpCommandUsage(_ commandID: String) {
        commandBarUsageBumps[commandID, default: 0] += 1
        notifyMutation()
    }

    // MARK: - Boosts

    public func boostLibrary(for profileID: Profile.ID? = nil) -> ProfileBoostLibrary {
        let id = profileID ?? activeProfileID
        return boostLibrariesByProfileID[id] ?? BoostLibraryOps.empty(for: id)
    }

    /// Every local boost edit lands here, so CSS written or changed on this Mac is approved
    /// here; CSS from sync is not (`approveBoostStyle`).
    private func updateBoostLibrary(_ library: ProfileBoostLibrary) {
        var library = library
        library.approveLocalStyleEdits(since: boostLibrariesByProfileID[library.profileID])
        boostLibrariesByProfileID[library.profileID] = library
        notifyMutation()
    }

    /// Applies a boost's CSS as it stands now, after the user has seen it (Boosts library).
    /// `shownHash`: the style approval hash of what the sheet showed; a sync change that
    /// landed while it was open is not approved unseen (RC-0.1.0-602 F-12).
    @discardableResult
    public func approveBoostStyle(packageID: UUID, shownHash: String? = nil) -> Bool {
        var library = boostLibrary(for: activeProfileID)
        if let shownHash, library.package(id: packageID).flatMap(BoostLibraryOps.styleApprovalHash) != shownHash { return false }
        guard BoostLibraryOps.approveStyle(packageID: packageID, library: &library) else { return false }
        boostLibrariesByProfileID[library.profileID] = library
        notifyMutation()
        return true
    }

    @discardableResult
    public func addBoost(_ package: BoostPackage, enabled: Bool? = nil, approvingStyle: Bool = true) -> BoostLibraryMutationError? {
        var library = boostLibrary(for: activeProfileID)
        library.profileID = activeProfileID
        let defaultEnabled = enabled ?? !package.hasScript
        if let err = BoostLibraryOps.add(package, to: &library, enabled: defaultEnabled, approvingStyle: approvingStyle) {
            return err
        }
        if approvingStyle {
            updateBoostLibrary(library)
        } else {
            // Not a local edit: `updateBoostLibrary` would approve the new package's CSS.
            boostLibrariesByProfileID[library.profileID] = library
            notifyMutation()
        }
        return nil
    }

    @discardableResult
    public func duplicateBoost(packageID: UUID) -> BoostPackage? {
        var library = boostLibrary(for: activeProfileID)
        guard let copy = BoostLibraryOps.duplicate(packageID: packageID, in: &library) else { return nil }
        updateBoostLibrary(library)
        return copy
    }

    public func removeBoost(packageID: UUID) {
        var library = boostLibrary(for: activeProfileID)
        library.removePackage(id: packageID)
        updateBoostLibrary(library)
    }

    /// Switches off every installed boost that came from a file, carries a
    /// script and is scoped to a public suffix (`web.app`, `or.jp`), in
    /// every profile, and returns their names.
    ///
    /// Such a boost is not the person's own code, and until the engine's
    /// suffix list was asked its script ran on every site under that suffix
    /// (security BO-01). It cannot run any more (`BoostScopeMatcher`
    /// refuses the scope), and its row says so. This also takes it out of
    /// the "on" state, so that it is off on a Mac whose build still runs it.
    /// A boost the person made, one without a script and one scoped to a
    /// real site are left as they are. Nothing happens without the engine's
    /// answer. Switched on again by the person, or brought switched on by
    /// sync, it is switched off the next time this is asked, for as long as
    /// its scope stays a suffix: the shell asks at launch and after every
    /// change of the sidebar's state.
    @discardableResult
    public func switchOffFileScriptBoostsScopedToASuffix(names: SiteNames? = .shared) -> [String] {
        guard let names else { return [] }
        var switchedOff: [String] = []
        for profileID in boostLibrariesByProfileID.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard var library = boostLibrariesByProfileID[profileID] else { continue }
            var changed = false
            for package in library.packages where package.provenance.imported && package.hasScript
                && package.manifest.hostScope.contains(where: { names.site(of: $0.host)?.isSuffix == true }) {
                guard library.installation(for: package.manifest.id)?.enabled == true,
                      BoostLibraryOps.setInstallationEnabled(packageID: package.manifest.id, enabled: false, library: &library) else { continue }
                switchedOff.append(package.manifest.name)
                changed = true
            }
            if changed { updateBoostLibrary(library) }
        }
        return switchedOff
    }

    public func setBoostInstallationEnabled(packageID: UUID, enabled: Bool) {
        var library = boostLibrary(for: activeProfileID)
        guard BoostLibraryOps.setInstallationEnabled(packageID: packageID, enabled: enabled, library: &library) else {
            return
        }
        updateBoostLibrary(library)
    }

    /// `shownHash`: when allowing, the script approval hash of what the sheet showed (F-12).
    @discardableResult
    public func setBoostScriptUserEnabled(packageID: UUID, enabled: Bool, shownHash: String? = nil) -> Bool {
        var library = boostLibrary(for: activeProfileID)
        if enabled, let shownHash, library.package(id: packageID).flatMap(BoostLibraryOps.scriptApprovalHash) != shownHash { return false }
        guard BoostLibraryOps.setScriptUserEnabled(packageID: packageID, enabled: enabled, library: &library) else {
            return false
        }
        updateBoostLibrary(library)
        return true
    }

    public func setBoostSpacePolicy(packageID: UUID, spaceID: Space.ID, policy: BoostSpacePolicy) {
        var library = boostLibrary(for: activeProfileID)
        guard BoostLibraryOps.setSpacePolicy(
            packageID: packageID,
            spaceID: spaceID,
            policy: policy,
            library: &library
        ) else { return }
        updateBoostLibrary(library)
    }

    public func setBoostMasterEnabled(_ enabled: Bool, profileID: Profile.ID? = nil) {
        let pid = profileID ?? activeProfileID
        var library = boostLibrary(for: pid)
        library.masterEnabled = enabled
        updateBoostLibrary(library)
    }

    @discardableResult
    public func updateBoostStyleCSS(packageID: UUID, css: String) -> Bool {
        var library = boostLibrary(for: activeProfileID)
        guard let package = library.package(id: packageID),
              let install = library.installation(for: packageID),
              let saved = BoostEditorSave.applySave(package: package, draftCSS: css) else {
            return false
        }
        library.upsertPackage(saved, installation: install)
        updateBoostLibrary(library)
        return true
    }

    /// New Legacy Boost (Advanced) (Arc `newLegacyBoost`, BOOSTS §1): a CSS
    /// and JavaScript boost for the page's site. It is installed on, but its
    /// script runs only after the user allows it.
    @discardableResult
    public func createLegacyBoost(name: String, pageURL: URL) -> BoostPackage? {
        guard let rule = BoostScopeMatcher.defaultRule(forPage: pageURL) else { return nil }
        let package = BoostPackage.newScript(name: name, hostScope: [rule], js: BoostPackage.legacyScriptTemplate, css: "")
        guard addBoost(package, enabled: true) == nil else { return nil }
        return package
    }

    /// Saves a legacy boost's CSS and script. Returns the validation errors,
    /// empty on success; the user's permission to run the script stays as it was.
    @discardableResult
    public func updateBoostScript(packageID: UUID, css: String, js: String) -> [BoostSecurityError] {
        var library = boostLibrary(for: activeProfileID)
        guard var package = library.package(id: packageID), package.scriptBoost != nil,
              let install = library.installation(for: packageID) else { return [.emptyScriptPayload] }
        let errors = BoostSecurity.validateCSS(css, allowInStyle: false) + BoostSecurity.validateJS(js)
        guard errors.isEmpty else { return errors }
        guard package.scriptBoost?.css != css || package.scriptBoost?.js != js else { return [] }
        package.scriptBoost?.css = css
        package.scriptBoost?.js = js
        // Saving code locally is an explicit edit on this Mac. Approval of
        // these bytes still cannot travel with the package to another Mac.
        library.adoptLegacyScriptApprovals()
        if package.scriptBoost?.userScriptEnabled == true {
            library.approvedScriptHashes?[packageID] = BoostLibraryOps.scriptApprovalHash(package)
        }
        package.manifest.updatedAt = now()
        package.manifest.version += 1
        library.upsertPackage(package, installation: install)
        updateBoostLibrary(library)
        return []
    }

    @discardableResult
    public func createBoostForCurrentSite(name: String, css: String, pageURL: URL) -> BoostPackage? {
        guard let rule = BoostScopeMatcher.defaultRule(forPage: pageURL) else { return nil }
        let package = BoostPackage.newStyle(name: name, hostScope: [rule], css: css)
        guard addBoost(package) == nil else { return nil }
        return package
    }

    /// Renames a boost (Arc `renameBoost`); empty names are refused.
    @discardableResult
    public func renameBoost(packageID: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var library = boostLibrary(for: activeProfileID)
        guard !trimmed.isEmpty,
              var package = library.package(id: packageID),
              let install = library.installation(for: packageID) else { return false }
        guard package.manifest.name != trimmed else { return true }
        package.manifest.name = trimmed
        package.manifest.updatedAt = now()
        library.upsertPackage(package, installation: install)
        updateBoostLibrary(library)
        return true
    }

    /// A boost file from elsewhere: its CSS applies once reviewed (Review CSS…), its script once allowed.
    public func importBoostPackage(_ package: BoostPackage) -> BoostLibraryMutationError? {
        let enabled = BoostInterchange.defaultEnabledOnImport(package)
        return addBoost(package, enabled: enabled, approvingStyle: false)
    }

    public func activeBoostEntries(for tab: Tab, isPrivate: Bool = false) -> [BoostRuntimeEntry] {
        // A favourite belongs to its profile's strip, not the active space: a background
        // favourite of another container keeps its own Boosts (RC-0.1.0-564 S-04).
        let profileID = profileID(ofTab: tab.id)
        let spaceID = spaceContaining(tabID: tab.id)
        let context = BoostTabContext(
            profileID: profileID,
            spaceID: spaceID,
            url: tab.url,
            isPrivate: isPrivate,
            spaceBoostsEnabled: spaceID.flatMap { space(withID: $0)?.boostsEnabled } ?? true
        )
        return BoostActivation.activeEntries(library: boostLibrary(for: profileID), context: context)
    }

    public func boostsMatchingPage(_ url: URL, profileID: Profile.ID? = nil) -> [(BoostPackage, BoostInstallation)] {
        BoostActivation.matchingForHost(library: boostLibrary(for: profileID), url: url)
    }

    // MARK: - Snapshot

    public func makeSnapshot() -> SidebarSnapshot {
        var tabsByID: [UUID: Tab] = [:]
        var topAppsByProfile: [Profile.ID: ItemContainerRecord] = [:]
        for profile in profiles {
            let favorites = favorites(in: profile.id)
            for tab in favorites { tabsByID[tab.id] = tab }
            topAppsByProfile[profile.id] = ItemContainerRecord(
                id: topAppsContainerID(for: profile.id),
                kind: .topApps,
                childIDs: favorites.map(\.id)
            )
        }
        var splitsByID: [UUID: SplitViewItem] = [:]
        var easelRefsByID: [UUID: SidebarEaselRef] = [:]
        var foldersByID: [UUID: SidebarFolderRecord] = [:]
        var spaceContainers: [Space.ID: SidebarSnapshot.SpaceContainerBundle] = [:]

        for space in spaces {
            let content = content(for: space.id)
            var pinnedIDs: [UUID] = []
            var todayIDs: [UUID] = []
            for entry in content.pinned {
                pinnedIDs.append(entry.id)
                ingest(entry, tabsByID: &tabsByID, splitsByID: &splitsByID, easelRefsByID: &easelRefsByID, foldersByID: &foldersByID)
            }
            for entry in content.today {
                todayIDs.append(entry.id)
                ingest(entry, tabsByID: &tabsByID, splitsByID: &splitsByID, easelRefsByID: &easelRefsByID, foldersByID: &foldersByID)
            }
            let pinnedRecord = ItemContainerRecord(
                id: space.pinnedContainerID,
                kind: .spaceItems(spaceID: space.id, section: .pinned),
                childIDs: pinnedIDs
            )
            let unpinnedRecord = ItemContainerRecord(
                id: space.unpinnedContainerID,
                kind: .spaceItems(spaceID: space.id, section: .unpinned),
                childIDs: todayIDs,
                unpinnedShared: space.unpinnedShared
            )
            spaceContainers[space.id] = SidebarSnapshot.SpaceContainerBundle(
                pinned: pinnedRecord,
                unpinned: unpinnedRecord
            )
        }

        let defaultProfileID = profiles[0].id
        let topApps = topAppsByProfile[defaultProfileID]
            ?? ItemContainerRecord(id: topAppsContainerID(for: defaultProfileID), kind: .topApps)

        let journalState = mutationJournal.snapshotTail()
        return SidebarSnapshot(
            schemaVersion: SidebarSnapshot.schemaVersion,
            lastFlushedSequence: journalState.lastFlushedSequence,
            journalPersistedTail: journalState.tail,
            profiles: profiles,
            activeProfileID: activeProfileID,
            lastActiveSpaceByProfile: lastActiveSpaceByProfile,
            spaces: spaces,
            activeSpaceID: activeSpaceID,
            selectedItemID: selectedItemID,
            selectionBySpace: selectionBySpace,
            topAppsContainer: topApps,
            spaceContainers: spaceContainers,
            tabsByID: tabsByID,
            splitsByID: splitsByID,
            closedTabStack: closedTabStack,
            commandBarUsageBumps: commandBarUsageBumps,
            littleArcWindows: littleArcWindows,
            archivedLittleArcWindows: archivedLittleArcWindows,
            boostLibrariesByProfileID: boostLibrariesByProfileID,
            easelRefsByID: easelRefsByID,
            capturesByID: capturesByID,
            topAppsContainersByProfileID: topAppsByProfile,
            foldersByID: foldersByID,
            expandedFolderIDs: expandedFolderIDs.sorted { $0.uuidString < $1.uuidString },
            archivedTabs: archivedTabs,
            autoArchiveThresholdByProfile: autoArchiveThresholdByProfile,
            tabGroups: tabGroupsSnapshot(),
            contentBlocking: ContentBlockingSnapshot(rollout: contentBlockingRollout, settingsByProfile: contentBlockingByProfile)
        )
    }

    func applySnapshot(_ snapshot: SidebarSnapshot) {
        profiles = snapshot.profiles.isEmpty ? [Profile.personalDefault()] : snapshot.profiles
        activeProfileID = snapshot.activeProfileID
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles[0].id
        }
        lastActiveSpaceByProfile = snapshot.lastActiveSpaceByProfile
        let defaultProfileID = profiles[0].id
        if snapshot.spaces.isEmpty {
            spaces = [Space(name: "Personal", profileID: defaultProfileID)]
        } else {
            // A space never moves to another profile's storage: one whose profile is missing
            // gets that profile back under the same UUID (RC-0.1.0-564 S-05).
            spaces = snapshot.spaces
            for space in spaces where !profiles.contains(where: { $0.id == space.profileID }) {
                profiles.append(Profile.recovered(space.profileID, from: snapshot.profiles))
            }
        }
        // Schema 10 keys favorites by profile; older snapshots carry one global
        // strip, which belongs to the default (first) profile.
        var topApps = snapshot.topAppsContainersByProfileID.filter { key, _ in profiles.contains(where: { $0.id == key }) }
        if topApps.isEmpty {
            topApps = [defaultProfileID: snapshot.topAppsContainer]
        }
        favoritesByProfile = [:]
        topAppsContainerIDByProfile = [:]
        for profile in profiles {
            let record = topApps[profile.id]
            topAppsContainerIDByProfile[profile.id] = record?.id ?? UUID()
            favoritesByProfile[profile.id] = (record?.childIDs ?? []).compactMap { id in
                snapshot.tabsByID[id].map { tab in
                    var favorite = tab
                    favorite.setKind(.favorite)
                    return favorite
                }
            }
        }
        contentBySpace = [:]
        // A row is in one place: a file listing one id in two spaces (copies
        // of an Arc space, up to 608) shows it in the first only, so a later
        // move or close never leaves a second, stale copy behind.
        var visited = Set(favoritesByProfile.values.flatMap { $0.map(\.id) })
        // A tab group's tabs are in its record, and only there.
        let groupRows = restoreTabGroups(from: snapshot.tabGroups, visited: &visited)
        for space in spaces {
            let rows = groupRows[space.id] ?? SpaceContent()
            guard let bundle = snapshot.spaceContainers[space.id] else {
                contentBySpace[space.id] = rows
                continue
            }
            let pinned = bundle.pinned.childIDs.compactMap { resolveEntry(id: $0, snapshot: snapshot, visited: &visited) }
            let today = bundle.unpinned.childIDs.compactMap { resolveEntry(id: $0, snapshot: snapshot, visited: &visited) }
            contentBySpace[space.id] = SpaceContent(pinned: pinned + rows.pinned, today: today + rows.today)
            if let index = spaces.firstIndex(where: { $0.id == space.id }) {
                spaces[index].pinnedContainerID = bundle.pinned.id
                spaces[index].unpinnedContainerID = bundle.unpinned.id
                spaces[index].unpinnedShared = bundle.unpinned.unpinnedShared
            }
        }
        selectionBySpace = snapshot.selectionBySpace
        // Two Macs can each archive the other's last listed space: one comes back.
        if visibleSpaces.isEmpty { spaces[0].archivedAt = nil }
        if let active = listedSpace(withID: snapshot.activeSpaceID) {
            activeSpaceID = active.id
        } else {
            let owner = space(withID: snapshot.activeSpaceID).map { owningProfileID(of: $0.profileID) }
            activeSpaceID = (owner.flatMap { spaces(listedIn: $0).first } ?? visibleSpaces[0]).id
            activeProfileID = space(withID: activeSpaceID)?.profileID ?? activeProfileID
        }
        var liveFolderIDs = Set(spaces.flatMap { SidebarTree.folders(contentBySpace[$0.id]?.pinned ?? []).map(\.id) })
        // A tab group's row opens and closes as a folder does.
        liveFolderIDs.formUnion(contentBySpace.values.flatMap { SidebarTree.tabGroups($0.pinned + $0.today).map(\.id) })
        expandedFolderIDs = Set(snapshot.expandedFolderIDs).intersection(liveFolderIDs)
        // ReArc 2026.1117.849 kept a closed tab group's selected tab on show, so its file can
        // have one selected or remembered. A closed group shows no tab: such a space is blank,
        // and opening the group selects nothing.
        for (spaceID, remembered) in selectionBySpace where isInClosedTabGroup(remembered, in: spaceID) {
            selectionBySpace[spaceID] = nil
            if spaceID != activeSpaceID { spacesLeftBlank.insert(spaceID) }
        }
        if let selected = snapshot.selectedItemID,
           displayEntries().contains(where: { $0.id == selected }) {
            selectedItemID = isInClosedTabGroup(selected) ? nil : selected
        } else {
            selectedItemID = restoredSelection(for: activeSpaceID)
        }
        closedTabStack = snapshot.closedTabStack
        commandBarUsageBumps = snapshot.commandBarUsageBumps
        // A Little ReArc of a profile that no longer exists never reopens its storage (S-07).
        let liveProfiles = Set(profiles.map(\.id))
        littleArcWindows = snapshot.littleArcWindows.filter { liveProfiles.contains($0.profileID) }
        archivedLittleArcWindows = snapshot.archivedLittleArcWindows.filter { liveProfiles.contains($0.window.profileID) }
        // Libraries saved before approvals existed are migrated here, once: what this Mac
        // applied counts as approved, and the maps are saved with the sidebar (F-12).
        boostLibrariesByProfileID = snapshot.boostLibrariesByProfileID.mapValues { library in
            var library = library
            library.adoptLegacyApprovals()
            return library
        }
        easelRefsByID = snapshot.easelRefsByID
        capturesByID = snapshot.capturesByID
        archivedTabs = TabArchivePolicy.pruned(snapshot.archivedTabs, now: now())
        autoArchiveThresholdByProfile = snapshot.autoArchiveThresholdByProfile
        contentBlockingRollout = snapshot.contentBlocking.rollout
        contentBlockingByProfile = snapshot.contentBlocking.settingsByProfile.filter { liveProfiles.contains($0.key) }
        for profile in profiles where boostLibrariesByProfileID[profile.id] == nil {
            boostLibrariesByProfileID[profile.id] = BoostLibraryOps.empty(for: profile.id)
        }
        if lastActiveSpaceByProfile[activeProfileID] == nil {
            lastActiveSpaceByProfile[activeProfileID] = activeSpaceID
        }
        mutationJournal.restore(from: snapshot)
        assignRanksFromLegacyOrderIfNeeded()
        stampMissingLastActiveDates()
    }

    // MARK: - Internal helpers

    func assignRanksFromLegacyOrderIfNeeded() {
        for (profileID, list) in favoritesByProfile {
            var favorites = RankedSortable.sortedTabs(list)
            let favRanks = LexoRank.initialSequence(count: favorites.count)
            for index in favorites.indices where favorites[index].sortRank.isEmpty {
                favorites[index].sortRank = favRanks[index]
            }
            favoritesByProfile[profileID] = Self.repairRanks(of: RankedSortable.sortedTabs(favorites), list: .favorites)
        }
        spaces = RankedSortable.sortedSpaces(spaces)
        let spaceRanks = LexoRank.initialSequence(count: spaces.count)
        for index in spaces.indices where spaces[index].sortRank.isEmpty {
            spaces[index].sortRank = spaceRanks[index]
        }
        spaces = Self.repairRanks(of: RankedSortable.sortedSpaces(spaces), list: .spaces)
        for space in spaces {
            var content = contentBySpace[space.id] ?? SpaceContent()
            content.pinned = repairRanks(of: assignRanks(to: content.pinned), synced: true, list: .pinned)
            content.today = repairRanks(of: assignRanks(to: content.today), synced: false, list: .today)
            contentBySpace[space.id] = content
        }
    }

    /// A list sync writes whole (a profile's favorites, the spaces), in the
    /// order shown, with ranks that say that order (`LexoRank.repaired`).
    static func repairRanks<Row: SidebarRanked>(of rows: [Row], list: SidebarRankLog.List, gap: LexoRank.Gap? = nil) -> [Row] {
        let ranks = rows.map(\.sortRank)
        let repaired = LexoRank.repaired(ranks, syncedRows: { _ in true }, list: list, gap: gap)
        guard repaired != ranks else { return rows }
        return zip(rows, repaired).map { row, rank in
            var row = row
            row.sortRank = rank
            return row
        }
    }

    /// Tabs saved before schema 10 have no last-active time: their
    /// auto-archive clock starts now (Arc keeps `autoArchiveStartTime`).
    private func stampMissingLastActiveDates() {
        let stamp = now()
        for (profileID, list) in favoritesByProfile {
            favoritesByProfile[profileID] = list.map { tab in
                var copy = tab
                if copy.lastActiveAt == nil { copy.lastActiveAt = stamp }
                return copy
            }
        }
        func stamped(_ entries: [SidebarEntry]) -> [SidebarEntry] {
            entries.map { entry in
                switch entry {
                case .tab(var tab):
                    if tab.lastActiveAt == nil { tab.lastActiveAt = stamp }
                    return .tab(tab)
                case .split(var split):
                    split.tabs = split.tabs.map { tab in
                        var copy = tab
                        if copy.lastActiveAt == nil { copy.lastActiveAt = stamp }
                        return copy
                    }
                    return .split(split)
                case .easel, .tabGroup:
                    return entry
                case .folder(var folder):
                    folder.children = stamped(folder.children)
                    return .folder(folder)
                }
            }
        }
        for (spaceID, content) in contentBySpace {
            contentBySpace[spaceID] = SpaceContent(pinned: stamped(content.pinned), today: stamped(content.today))
        }
    }

    /// The active space's selection, kept for when it is shown again;
    /// nothing selected is kept too (`spacesLeftBlank`).
    private func rememberSelectionOnLeaving() {
        selectionBySpace[activeSpaceID] = selectedItemID
        if selectedItemID == nil { spacesLeftBlank.insert(activeSpaceID) } else { spacesLeftBlank.remove(activeSpaceID) }
    }

    /// What a space shows when it comes back on screen. Nothing loads by
    /// itself: only a page that is open now can take the selection. The
    /// remembered row if it is open, else the space's open row focused last,
    /// else none (the space is blank until a tab is chosen).
    func restoredSelection(for spaceID: Space.ID) -> UUID? {
        guard !spacesLeftBlank.contains(spaceID) else { return nil }
        let rows = displayRows(in: spaceID)
        if let remembered = selectionBySpace[spaceID], rows.ids.contains(remembered) {
            // A closed tab group shows none of its tabs: the space is blank, as when the group was closed.
            if isInClosedTabGroup(remembered, in: spaceID) { return nil }
            if let entry = rows.entries.first(where: { $0.id == remembered }), hasOpenPage(entry) { return remembered }
        }
        // The space's own rows: a favorite's last focus may have been in another space.
        let favorites = Set(sortedFavorites(in: space(withID: spaceID)?.profileID ?? activeProfileID).map(\.id))
        return rows.entries
            .filter { !favorites.contains($0.id) && !isInClosedTabGroup($0.id, in: spaceID) && hasOpenPage($0) }
            .max { lastFocused($0) < lastFocused($1) }?.id
    }

    /// Whether a row can take the selection without loading a page: an open
    /// tab, a split with an open pane, or an easel. A returning space asks
    /// only this. A close asks it with two exceptions (`isOpenSuccessor`).
    private func hasOpenPage(_ entry: SidebarEntry) -> Bool {
        switch entry {
        case .tab(let tab): return isTabOpen(tab.id)
        case .split(let split): return split.tabs.contains { isTabOpen($0.id) }
        case .easel: return true
        case .folder, .tabGroup: return false
        }
    }

    private func lastFocused(_ entry: SidebarEntry) -> Date {
        switch entry {
        case .tab(let tab): return tab.lastActiveAt ?? .distantPast
        case .split(let split): return split.tabs.compactMap(\.lastActiveAt).max() ?? .distantPast
        case .easel, .folder, .tabGroup: return .distantPast
        }
    }

    public func spaceContaining(tabID: Tab.ID) -> Space.ID? {
        switch locate(tabID) {
        case .pinned(let spaceID), .today(let spaceID): return spaceID
        case .splitPane(let spaceID, _): return spaceID
        case .tabGroup(let spaceID, _): return spaceID
        case .favorite, nil: return nil
        }
    }

    /// The space holding any entry (tab, split, easel, folder or tab group's
    /// row) at any depth. A tab group's tab: the space it is shown in for now.
    public func spaceContaining(entryID: UUID) -> Space.ID? {
        switch parent(of: entryID) {
        case .section(let spaceID, _): return spaceID
        case .folder(let folderID): return spaceContaining(entryID: folderID)
        case .tabGroup(let groupID): return shownPlace(ofTabGroup: groupID)?.spaceID
        case .favorites, nil: return spaceContaining(tabID: entryID)
        }
    }

    public func snoozeAutoPiP(forHost host: String, now: Date = Date(), duration: TimeInterval = 3600) {
        autoPiPPolicy = AutoPiPPolicy.snooze(
            host: host,
            from: autoPiPPolicy,
            now: now,
            duration: duration
        )
        onDidMutate?()
    }

    public func setAutoPiPDisabled(forHost host: String) {
        autoPiPPolicy.perHost[host] = .disabled
        onDidMutate?()
    }

    /// Back to the default (allowed), ending a block or a snooze.
    public func allowAutoPiP(forHost host: String) {
        guard autoPiPPolicy.perHost.removeValue(forKey: host) != nil else { return }
        onDidMutate?()
    }

    func locate(_ id: Tab.ID) -> TabLocation? {
        switch indexed(id)?.place {
        case .favorite: return .favorite
        case .tree(let spaceID, .pinned, _): return .pinned(spaceID)
        case .tree(let spaceID, .unpinned, _): return .today(spaceID)
        case .splitPane(let spaceID, _, let splitID): return .splitPane(spaceID: spaceID, splitID: splitID)
        case .groupTab(let groupID):
            return shownPlace(ofTabGroup: groupID).map { .tabGroup(spaceID: $0.spaceID, groupID: groupID) }
        case .groupPane(let groupID, let splitID):
            // A pane of a group's split, in the space the group is shown in for now.
            return shownPlace(ofTabGroup: groupID).map { .splitPane(spaceID: $0.spaceID, splitID: splitID) }
        case .groupSplit, nil: return nil
        }
    }

    /// The space and section a split is in: at the section's top level or,
    /// in Pinned, inside a folder (`parent(of:)` says which).
    ///
    /// A tab group's split: the space the group is shown in for now and its
    /// row's section there (`shownPlace(ofTabGroup:)`); nil when no space
    /// shows the group.
    public func locateSplit(_ splitID: UUID) -> (spaceID: Space.ID, section: ItemContainerKind.SpaceSection)? {
        guard let item = indexed(splitID), case .split = item.entry else { return nil }
        switch item.place {
        case .tree(let spaceID, let section, _): return (spaceID, section)
        case .groupSplit(let groupID): return shownPlace(ofTabGroup: groupID).map { ($0.spaceID, $0.section) }
        default: return nil
        }
    }

    /// The split a tab is a pane of, and the space it is in (for a tab
    /// group's split, the space the group is shown in for now). nil for a
    /// pane of a group no space shows: `paneSplitID(of:)` still answers.
    public func splitContaining(tabID: Tab.ID) -> (spaceID: Space.ID, split: SplitViewItem)? {
        switch indexed(tabID)?.place {
        case .splitPane(let spaceID, _, let splitID):
            guard case .split(let split) = lookupIndex()[splitID]?.entry else { return nil }
            return (spaceID, split)
        case .groupPane(let groupID, let splitID):
            guard case .split(let split) = lookupIndex()[splitID]?.entry,
                  let spaceID = shownPlace(ofTabGroup: groupID)?.spaceID else { return nil }
            return (spaceID, split)
        default:
            return nil
        }
    }

    /// The split `tabID` is a pane of, wherever it is: in a section, a
    /// folder or a tab group, shown or not. The rules that keep a split
    /// together ask this (a pane never moves, joins a group or is grouped by
    /// an extension on its own).
    public func paneSplitID(of tabID: Tab.ID) -> SplitViewItem.ID? {
        switch lookupIndex()[tabID]?.place {
        case .splitPane(_, _, let splitID), .groupPane(_, let splitID): return splitID
        default: return nil
        }
    }

    func sectionEntries(for section: ItemContainerKind.SpaceSection, spaceID: Space.ID) -> [SidebarEntry] {
        let content = content(for: spaceID)
        switch section {
        case .pinned: return content.pinned
        case .unpinned: return content.today
        }
    }

    func setSectionEntries(_ entries: [SidebarEntry], for section: ItemContainerKind.SpaceSection, spaceID: Space.ID) {
        var content = content(for: spaceID)
        switch section {
        case .pinned: content.pinned = entries
        case .unpinned: content.today = entries
        }
        contentBySpace[spaceID] = content
    }

    /// Several spaces' trees in one write, so their observers hear of it once.
    func updateContent(_ change: (inout [Space.ID: SpaceContent]) -> Void) {
        var content = contentBySpace
        change(&content)
        contentBySpace = content
    }

    /// Writes a section's or a folder's children (a split's or an easel's row
    /// sits in either), or a tab group's members (tabs and splits; anything
    /// else is left out). Favorites keep their tabs elsewhere.
    func setEntries(_ entries: [SidebarEntry], in parent: ItemParent) {
        switch parent {
        case .section(let spaceID, let section):
            setSectionEntries(entries, for: section, spaceID: spaceID)
        case .folder(let folderID):
            guard let spaceID = spaceContaining(entryID: folderID) else { return }
            var pinned = sectionEntries(for: .pinned, spaceID: spaceID)
            guard SidebarTree.setChildren(entries, of: folderID, in: &pinned) else { return }
            setSectionEntries(pinned, for: .pinned, spaceID: spaceID)
        case .tabGroup(let groupID):
            guard var group = tabGroupsByID[groupID] else { return }
            group.members = entries.compactMap(TabGroupMember.init)
            writeTabGroup(group)
        case .favorites:
            break
        }
    }

    /// Whether a split in `parent` comes apart where it sits: in a folder or
    /// a tab group. In a section its panes go back where they were split from.
    func comesApartInPlace(_ parent: ItemParent?) -> Bool {
        switch parent {
        case .folder, .tabGroup: return true
        case .section, .favorites, nil: return false
        }
    }

    /// A change inside a container: a tab group's is journalled as the group's
    /// (its split is not an item of its own on disk or in iCloud).
    func notifyGroupOrPlain(_ parent: ItemParent?) {
        if case .tabGroup(let groupID) = parent { notifyMutation(.upsertItem(id: groupID)) } else { notifyMutation() }
    }

    /// `id` when it is a folder that can take a row back: one that still
    /// exists, in a listed space.
    func liveFolder(_ id: UUID?) -> UUID? {
        guard let id, folder(withID: id) != nil, listedSpaceID(holding: id) != nil else { return nil }
        return id
    }

    func replaceSplit(_ split: SplitViewItem) {
        if case .groupSplit(let groupID) = lookupIndex()[split.id]?.place {
            // A member of a tab group: written through the group, in every space that shows it.
            guard var group = tabGroupsByID[groupID], let index = group.members.firstIndex(where: { $0.id == split.id }) else { return }
            group.members[index] = .split(split)
            writeTabGroup(group)
            return
        }
        guard let location = locateSplit(split.id) else { return }
        var entries = sectionEntries(for: location.section, spaceID: location.spaceID)
        // Wherever it sits: at the section's top level or inside a folder.
        guard SidebarTree.update(split.id, in: &entries, { $0 = .split(split) }) else { return }
        setSectionEntries(entries, for: location.section, spaceID: location.spaceID)
    }

    /// Removes an entry from favorites or from any depth of a space tree.
    @discardableResult
    func removeFromContainer(_ id: UUID) -> SidebarEntry? {
        if let owner = favoriteOwner(of: id),
           let index = favoritesByProfile[owner]?.firstIndex(where: { $0.id == id }) {
            guard let removed = favoritesByProfile[owner]?.remove(at: index) else { return nil }
            return .tab(removed)
        }
        switch lookupIndex()[id]?.place {
        case .groupTab(let groupID), .groupSplit(let groupID):
            return removeFromTabGroup(id, groupID: groupID)?.entry
        default:
            break
        }
        for space in spaces {
            var content = contentBySpace[space.id] ?? SpaceContent()
            if let removed = SidebarTree.remove(id, from: &content.pinned)
                ?? SidebarTree.remove(id, from: &content.today) {
                contentBySpace[space.id] = content
                return removed
            }
        }
        return nil
    }

    func reconcileSelectionAfterRemoval(removedID: UUID, priorIndex: Int?) {
        if selectedItemID == removedID {
            selectedItemID = closeSuccessor(in: displayEntries(), at: priorIndex ?? 0)
        }
    }

    /// The row that takes the selection from a closed or unloaded one: the
    /// next open row from its position, else the previous, else none.
    /// `entries` no longer holds the closed row; `index` is where it was.
    func closeSuccessor(in entries: [SidebarEntry], at index: Int) -> UUID? {
        let start = min(max(index, 0), entries.count)
        let after = entries[start...].first(where: isOpenSuccessor)
        return (after ?? entries[..<start].last(where: isOpenSuccessor))?.id
    }

    private func isOpenSuccessor(_ entry: SidebarEntry) -> Bool {
        // A closed tab group's tabs are not on screen.
        if isInClosedTabGroup(entry.id) { return false }
        switch entry {
        // The two ways a close differs from a space's return: it goes on to a
        // Today tab whose page was unloaded, and to a split whatever its panes.
        case .tab(let tab) where tab.kind == .today: return true
        case .split, .folder, .tabGroup: return true
        case .tab, .easel: return hasOpenPage(entry)
        }
    }

    private func advanceSelection(by delta: Int) {
        // Next Tab and Previous Tab step through the rows on screen: a closed tab group's tabs are passed.
        let ordered = displayEntries().filter { !isInClosedTabGroup($0.id) }
        guard !ordered.isEmpty else { selectedItemID = nil; return }
        guard let selectedItemID,
              let index = ordered.firstIndex(where: { $0.id == selectedItemID }) else {
            self.selectedItemID = delta >= 0 ? ordered.first?.id : ordered.last?.id
            notifyMutation()
            return
        }
        let count = ordered.count
        let next = ordered[(index + delta + count) % count]
        self.selectedItemID = next.id
        switch next {
        case .tab(let tab):
            markActive(tab.id)
            setUnread(false, for: tab.id)
        case .split(let split):
            markActive(split.focusTabID)
            setUnread(false, for: split.focusTabID)
        case .easel, .folder, .tabGroup:
            break
        }
        notifyMutation()
    }

    /// Applies `change` to a tab wherever it lives (favorites, folders, split panes, tab
    /// groups). True when the tab is there and `change` made it another tab than it was.
    ///
    /// A change that changes nothing changes nothing here: the store is not written, and the
    /// caller, told so, journals nothing and asks for no save. That is the store's rule for
    /// every edit of a tab, not one function's: an `upsertItem` of a tab that is as it was
    /// would still be saved and handed to sync. `change` is first tried on a copy, so it must
    /// do nothing but set the tab's fields.
    @discardableResult
    func updateTabInStore(_ id: Tab.ID, _ change: (inout Tab) -> Void) -> Bool {
        if let current = tab(withID: id) {
            var changed = current
            change(&changed)
            guard changed != current else { return false }
        }
        return writeTab(id, change)
    }

    /// `change` applied to the tab where it is kept. True when the tab is there.
    private func writeTab(_ id: Tab.ID, _ change: (inout Tab) -> Void) -> Bool {
        if let owner = favoriteOwner(of: id),
           let index = favoritesByProfile[owner]?.firstIndex(where: { $0.id == id }) {
            change(&favoritesByProfile[owner]![index])
            return true
        }
        if let groupID = lookupIndex()[id]?.place.tabGroupID {
            guard var group = tabGroupsByID[groupID] else { return false }
            for index in group.members.indices {
                switch group.members[index] {
                case .tab(var tab) where tab.id == id:
                    change(&tab)
                    group.members[index] = .tab(tab)
                case .split(var split):
                    guard let pane = split.tabs.firstIndex(where: { $0.id == id }) else { continue }
                    change(&split.tabs[pane])
                    group.members[index] = .split(split)
                case .tab:
                    continue
                }
                writeTabGroup(group)
                return true
            }
            return false
        }
        for space in spaces {
            var content = contentBySpace[space.id] ?? SpaceContent()
            if updateTabInEntries(&content.pinned, id: id, change)
                || updateTabInEntries(&content.today, id: id, change) {
                contentBySpace[space.id] = content
                return true
            }
        }
        return false
    }

    private func updateTabInEntries(_ entries: inout [SidebarEntry], id: Tab.ID, _ change: (inout Tab) -> Void) -> Bool {
        for index in entries.indices {
            switch entries[index] {
            case .tab(var tab) where tab.id == id:
                change(&tab)
                entries[index] = .tab(tab)
                return true
            case .split(var split):
                if let tabIndex = split.tabs.firstIndex(where: { $0.id == id }) {
                    change(&split.tabs[tabIndex])
                    entries[index] = .split(split)
                    return true
                }
            case .folder(var folder):
                if updateTabInEntries(&folder.children, id: id, change) {
                    entries[index] = .folder(folder)
                    return true
                }
            case .tab, .easel, .tabGroup:
                continue
            }
        }
        return false
    }

    private func ingest(
        _ entry: SidebarEntry,
        tabsByID: inout [UUID: Tab],
        splitsByID: inout [UUID: SplitViewItem],
        easelRefsByID: inout [UUID: SidebarEaselRef],
        foldersByID: inout [UUID: SidebarFolderRecord]
    ) {
        switch entry {
        case .tab(let tab):
            tabsByID[tab.id] = tab
        case .split(let split):
            splitsByID[split.id] = split
            for tab in split.tabs { tabsByID[tab.id] = tab }
        case .easel(let ref):
            easelRefsByID[ref.id] = ref
        case .folder(let folder):
            foldersByID[folder.id] = SidebarFolderRecord(folder)
            for child in folder.children {
                ingest(child, tabsByID: &tabsByID, splitsByID: &splitsByID, easelRefsByID: &easelRefsByID, foldersByID: &foldersByID)
            }
        case .tabGroup:
            // Saved apart from the trees (`tabGroupsSnapshot`).
            break
        }
    }

    /// `visited` guards against a corrupt snapshot listing an id twice or a folder cycle.
    private func resolveEntry(id: UUID, snapshot: SidebarSnapshot, visited: inout Set<UUID>) -> SidebarEntry? {
        guard visited.insert(id).inserted else { return nil }
        if let record = snapshot.foldersByID[id] {
            let children = record.childIDs.compactMap { resolveEntry(id: $0, snapshot: snapshot, visited: &visited) }
            return .folder(SidebarFolder(id: record.id, title: record.title, children: children, sortRank: record.sortRank, customIcon: record.customIcon))
        }
        if let split = snapshot.splitsByID[id] {
            for tab in split.tabs { visited.insert(tab.id) }
            return .split(split)
        }
        if let easel = snapshot.easelRefsByID[id] { return .easel(easel) }
        if let tab = snapshot.tabsByID[id] { return .tab(tab) }
        return nil
    }

    func index(for placement: TabPlacement) -> Int {
        switch placement {
        case .favorite(let index), .pinned(_, let index), .today(_, let index):
            return index
        }
    }

    public func resolvedParent(_ destination: ItemDestination) -> ItemParent {
        switch destination {
        case .favorites(let profileID): return .favorites(profileID ?? activeProfileID)
        case .section(let spaceID, let section): return .section(spaceID: spaceID, section: section)
        case .folder(let folderID): return .folder(folderID)
        case .tabGroup(let groupID): return .tabGroup(groupID)
        }
    }

    public func destination(for parent: ItemParent) -> ItemDestination {
        switch parent {
        case .favorites(let profileID): return .favorites(profileID)
        case .section(let spaceID, let section): return .section(spaceID: spaceID, section: section)
        case .folder(let folderID): return .folder(folderID)
        case .tabGroup(let groupID): return .tabGroup(groupID)
        }
    }

    /// Placement rules for `moveItem` (see there).
    func canPlace(_ entry: SidebarEntry, in target: ItemParent) -> Bool {
        switch target {
        case .favorites(let profileID):
            guard profiles.contains(where: { $0.id == profileID }) else { return false }
            if case .tab = entry { return true }
            return false
        case .section(let spaceID, let section):
            guard listedSpace(withID: spaceID) != nil else { return false }
            // A group's row moves within its own space only (another space adds its own row).
            if case .tabGroup = entry { return spaceContaining(entryID: entry.id) == spaceID }
            return section == .pinned || !entry.isFolder
        case .tabGroup(let groupID):
            // A tab, or a split whole, whose pages are in the group's profile already
            // (`profileID(ofTab:)`, for every pane: a split with one pane of another profile
            // is refused whole). A pane never enters or leaves on its own.
            guard let group = tabGroupsByID[groupID] else { return false }
            switch entry {
            case .tab(let tab):
                guard paneSplitID(of: tab.id) == nil, lookupIndex()[tab.id] != nil else { return false }
                if tabGroupID(holding: tab.id) == groupID { return true }
                return profileID(ofTab: tab.id) == group.profileID
            case .split(let split):
                guard lookupIndex()[split.id] != nil, (2 ... SplitViewItem.maxPanes).contains(split.tabs.count) else { return false }
                if tabGroupID(holding: split.id) == groupID { return true }
                return split.tabs.allSatisfy { lookupIndex()[$0.id] != nil && profileID(ofTab: $0.id) == group.profileID }
            case .easel, .folder, .tabGroup:
                return false
            }
        case .folder(let folderID):
            guard folder(withID: folderID) != nil, listedSpaceID(holding: folderID) != nil, folderID != entry.id else { return false }
            switch entry {
            case .tab:
                return true
            case .folder(let moving):
                // A folder cannot go inside itself or one of its descendants.
                return !SidebarTree.contains(folderID, in: moving.children)
            case .split, .easel:
                // As Arc's folders do (owner, 2026-12-03): the row sits among the folder's tabs.
                return true
            case .tabGroup:
                // A group's row sits at section level.
                return false
            }
        }
    }

    /// Appends `entry` to a folder's children (its rank decides the position).
    func insertIntoFolder(_ entry: SidebarEntry, folderID: UUID) {
        for space in spaces {
            var content = contentBySpace[space.id] ?? SpaceContent()
            guard var children = SidebarTree.children(of: folderID, in: content.pinned) else { continue }
            children.append(entry)
            SidebarTree.setChildren(children, of: folderID, in: &content.pinned)
            contentBySpace[space.id] = content
            return
        }
    }

    /// Expands every folder on the path to `id` so a focused tab is visible.
    func revealInFolders(_ id: UUID) {
        for space in spaces {
            if let path = SidebarTree.ancestorFolderIDs(of: id, in: contentBySpace[space.id]?.pinned ?? []) {
                expandedFolderIDs.formUnion(path)
                return
            }
        }
    }

    func appendArchiveRecord(_ tab: Tab, spaceID: Space.ID?, reason: TabArchiveReason) {
        guard tab.url.absoluteString != "about:blank" else { return }
        archivedTabs.removeAll { $0.id == tab.id }
        archivedTabs.append(ArchivedTabRecord(tab: tab, spaceID: spaceID, archivedAt: now(), reason: reason))
        archivedTabs = TabArchivePolicy.pruned(archivedTabs, now: now())
    }

    // MARK: - Starter and sample content

    /// What a real install starts on until the onboarding makes its spaces,
    /// and keeps when it is skipped or makes none: one empty space in the
    /// default profile, no tabs, no favorites.
    public static func starter() -> SidebarStore {
        SidebarStore()
    }

    /// Developer fixture for tests, previews and benches; never a real
    /// install's sidebar. Earlier builds started on it, so sync still knows
    /// it as untouched (`SidebarSyncProjection.isPristine`).
    public static func sample() -> SidebarStore {
        let store = SidebarStore()
        let personal = store.spaces[0].id
        store.spaces[0].name = "Personal"
        store.spaces[0].theme = SpaceTheme.presets[0]
        store.spaces[0].iconName = "house.fill"
        let work = store.addSpace(
            name: "Work",
            theme: SpaceTheme.presets[1],
            iconName: "briefcase.fill"
        )

        store.addTab(kind: .favorite, title: "GitHub", url: URL(string: "https://github.com")!)
        store.addTab(kind: .favorite, title: "Wikipedia", url: URL(string: "https://www.wikipedia.org")!)

        store.addTab(kind: .pinned, title: "Hacker News", url: URL(string: "https://news.ycombinator.com")!, in: personal)
        let swiftDocs = store.addTab(kind: .today, title: "SwiftUI Documentation", url: URL(string: "https://developer.apple.com/documentation/swiftui")!, in: personal)

        store.addTab(kind: .pinned, title: "Swift Forums", url: URL(string: "https://forums.swift.org")!, in: work.id)
        store.addTab(kind: .today, title: "Swift Package Index", url: URL(string: "https://swiftpackageindex.com")!, in: work.id)

        store.selectTab(swiftDocs.id)
        return store
    }
}
