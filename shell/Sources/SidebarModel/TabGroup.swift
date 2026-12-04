import Foundation

/// A tab group's colour: Chrome's nine, in Chrome's order.
public enum TabGroupColor: String, CaseIterable, Sendable {
    case grey, blue, red, yellow, green, pink, purple, cyan, orange

    public var title: String {
        switch self {
        case .grey: return "Grey"
        case .blue: return "Blue"
        case .red: return "Red"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .pink: return "Pink"
        case .purple: return "Purple"
        case .cyan: return "Cyan"
        case .orange: return "Orange"
        }
    }

    /// The header's fill and the bar beside the group's tabs: Chrome's
    /// tab-group colours, the lighter set on a dark sidebar.
    public func fill(dark: Bool) -> SpaceColor {
        let hex: String
        switch self {
        case .grey: hex = dark ? "#DADCE0" : "#5F6368"
        case .blue: hex = dark ? "#8AB4F8" : "#1A73E8"
        case .red: hex = dark ? "#F28B82" : "#D93025"
        case .yellow: hex = dark ? "#FDD663" : "#F9AB00"
        case .green: hex = dark ? "#81C995" : "#188038"
        case .pink: hex = dark ? "#FF8BCB" : "#D01884"
        case .purple: hex = dark ? "#C58AF9" : "#A142F4"
        case .cyan: hex = dark ? "#78D9EC" : "#007B83"
        case .orange: hex = dark ? "#FCAD70" : "#FA903E"
        }
        return SpaceColor(hex: hex) ?? SpaceColor(red: 0.5, green: 0.5, blue: 0.5)
    }

    /// Whether the header's name and icon are dark on `fill(dark:)`, or
    /// white: whichever has the greater contrast with the fill (dark ink wins
    /// above a relative luminance of about 0.18), as the page-coloured
    /// toolbar decides (`PageColor.prefersLightInk`).
    public func inkIsDark(dark: Bool) -> Bool {
        let color = fill(dark: dark)
        return !PageColor(red: color.red, green: color.green, blue: color.blue).prefersLightInk
    }

    /// The colour a new group takes: the first one no group in `used` has,
    /// else the least used.
    public static func next(after used: [TabGroupColor]) -> TabGroupColor {
        let counts = Dictionary(used.map { ($0, 1) }, uniquingKeysWith: +)
        return allCases.min { (counts[$0] ?? 0) < (counts[$1] ?? 0) } ?? .grey
    }
}

extension TabGroupColor: Codable {
    /// A colour a newer ReArc added reads as grey instead of failing the file.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TabGroupColor(rawValue: raw) ?? .grey
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One member of a tab group: a tab, or a split view of two to four of the
/// group's tabs (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md). A split is one
/// row of the group, as it is one row of a section or a folder.
public enum TabGroupMember: Identifiable, Equatable {
    case tab(Tab)
    case split(SplitViewItem)

    public var id: UUID {
        switch self {
        case .tab(let tab): return tab.id
        case .split(let split): return split.id
        }
    }

    public var sortRank: String {
        get {
            switch self {
            case .tab(let tab): return tab.sortRank
            case .split(let split): return split.sortRank
            }
        }
        set {
            switch self {
            case .tab(var tab): tab.sortRank = newValue; self = .tab(tab)
            case .split(var split): split.sortRank = newValue; self = .split(split)
            }
        }
    }

    /// The member's tabs: itself, or its panes in pane order.
    public var tabs: [Tab] {
        switch self {
        case .tab(let tab): return [tab]
        case .split(let split): return split.tabs
        }
    }

    /// The member as a sidebar row.
    public var entry: SidebarEntry {
        switch self {
        case .tab(let tab): return .tab(tab)
        case .split(let split): return .split(split)
        }
    }

    /// A row a group can hold: a tab or a split. Nothing else is a member.
    public init?(_ entry: SidebarEntry) {
        switch entry {
        case .tab(let tab): self = .tab(tab)
        case .split(let split): self = .split(split)
        case .easel, .folder, .tabGroup: return nil
        }
    }
}

/// A split of a group as `sidebar.json` and iCloud describe it: apart from
/// the group's flat list of tabs, naming its panes by id. A build that does
/// not know the key reads the flat list and shows the panes as plain tabs.
/// `panes` and `widths` are two lists, not a map: a UUID-keyed map encodes
/// in hash order (docs/SYNC-RECORDS.md).
public struct TabGroupSplitLayout: Equatable, Codable {
    public var id: UUID
    public var orientation: SplitLayoutOrientation
    /// Two to four different tab ids, in pane order.
    public var panes: [Tab.ID]
    /// Parallel to `panes`; anything else gives the panes equal widths.
    public var widths: [Double]
    /// This Mac's focused pane. Not synced.
    public var focus: Tab.ID?
    public var title: String?
    public var customIcon: SidebarItemIcon?

    public init(id: UUID, orientation: SplitLayoutOrientation, panes: [Tab.ID], widths: [Double] = [], focus: Tab.ID? = nil,
                title: String? = nil, customIcon: SidebarItemIcon? = nil) {
        self.id = id
        self.orientation = orientation
        self.panes = panes
        self.widths = widths
        self.focus = focus
        self.title = title
        self.customIcon = customIcon
    }

    enum CodingKeys: String, CodingKey { case id, orientation, panes, widths, focus, title, customIcon }

    /// The id, the orientation and the panes must read: without them there is
    /// no split to describe. The rest is read leniently: a width list that is
    /// not one gives equal widths, and a bad focus, name or icon gives none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        orientation = try c.decode(SplitLayoutOrientation.self, forKey: .orientation)
        panes = try c.decode([Tab.ID].self, forKey: .panes)
        widths = (try? c.decodeIfPresent([Double].self, forKey: .widths)) ?? []
        focus = (try? c.decodeIfPresent(Tab.ID.self, forKey: .focus)) ?? nil
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil
        customIcon = (try? c.decodeIfPresent(SidebarItemIcon.self, forKey: .customIcon)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(orientation, forKey: .orientation)
        try c.encode(panes, forKey: .panes)
        try c.encode(widths, forKey: .widths)
        try c.encodeIfPresent(focus, forKey: .focus)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(customIcon, forKey: .customIcon)
    }

    public init(_ split: SplitViewItem) {
        // As kept, when there is one for each pane: normalizing again would drift the values
        // a little on every save and sync.
        let ids = split.tabs.map(\.id)
        let factors = Set(split.widthFactors.keys) == Set(ids) ? split.widthFactors : SplitViewItem.normalizedFactors(split.widthFactors, tabIDs: ids)
        self.init(id: split.id, orientation: split.orientation, panes: split.tabs.map(\.id),
                  widths: split.tabs.map { factors[$0.id] ?? 0 }, focus: split.focusTabID, title: split.title, customIcon: split.customIcon)
    }

    /// Whether the values are ones a split can have: two to four different
    /// panes, none of them the split itself. Widths are checked when used.
    public var isWellFormed: Bool {
        (2 ... SplitViewItem.maxPanes).contains(panes.count) && Set(panes).count == panes.count && !panes.contains(id)
    }

    /// The widths by pane, when there is a finite, positive one for each pane.
    var widthFactors: [Tab.ID: Double]? {
        guard widths.count == panes.count, widths.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        return Dictionary(zip(panes, widths), uniquingKeysWith: { first, _ in first })
    }
}

/// A tab group (Chrome's tab groups): a named, coloured, ordered set of tabs
/// kept once per profile. Spaces of that profile show it through a
/// `TabGroupReference` in their pinned or Today section; every reference
/// shows the same tabs, so an edit made in one space is seen in all.
///
/// A group belongs to one profile because its tabs' pages do: a tab has one
/// engine, with one profile's cookies, whichever space shows it.
///
/// A member is a tab or a split (`TabGroupMember`). `sidebar.json` and iCloud
/// keep what they kept before splits could be members: `tabs`, every tab of
/// the group, panes included, in order. Each split is described beside that
/// list (`splits`, `TabGroupSplitLayout`), so a build without the feature
/// shows the panes as plain tabs and loses none.
public struct TabGroup: Identifiable, Equatable, Codable {
    public let id: UUID
    public var profileID: Profile.ID
    /// May be empty (Chrome's unnamed group); `displayName` is what to show.
    public var name: String
    public var color: TabGroupColor
    /// In order. Kept normalized by the store (`TabGroup.normalized(_:)`).
    public var members: [TabGroupMember]
    /// An extension's group (tab/116; security PRE-extension-tab-groups.md): the ID of the
    /// extension that created it. Kept locally, never synced: the group and its tabs make no sync
    /// record of any kind until the person hands it over (shares it into another space or pins
    /// it), which clears this for good. nil: the person's own group.
    public var extensionOwnerID: String?

    /// Every tab of the group, panes included, in order. Group tabs are
    /// `today` tabs: closing one removes it from the group, and it never
    /// auto-archives while it is in a group.
    public var tabs: [Tab] { members.flatMap(\.tabs) }

    /// The group's splits, in order.
    public var splits: [SplitViewItem] {
        members.compactMap { if case .split(let split) = $0 { return split } else { return nil } }
    }

    /// `members`, when given, are the group's members; else `tabs` are, each a plain tab.
    public init(id: UUID = UUID(), profileID: Profile.ID, name: String = "", color: TabGroupColor = .grey, tabs: [Tab] = [],
                extensionOwnerID: String? = nil, members: [TabGroupMember]? = nil) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.color = color
        self.members = members ?? tabs.map { .tab($0) }
        self.extensionOwnerID = extensionOwnerID
    }

    enum CodingKeys: String, CodingKey { case id, profileID, name, color, tabs, extensionOwnerID, splits }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        profileID = try c.decode(UUID.self, forKey: .profileID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try c.decodeIfPresent(TabGroupColor.self, forKey: .color) ?? .grey
        let tabs = try c.decodeIfPresent([Tab].self, forKey: .tabs) ?? []
        // Read leniently, split by split: a bad split must never fail the group. A group that
        // fails to decode is left out of the file's groups, and the next save would then
        // write the file without its tabs (security P-3).
        let layouts = ((try? c.decodeIfPresent([LenientLayout].self, forKey: .splits)) ?? nil)?.compactMap(\.value) ?? []
        members = TabGroup.members(tabs: tabs, splits: layouts)
        extensionOwnerID = try c.decodeIfPresent(String.self, forKey: .extensionOwnerID)
    }

    /// `tabs` is written exactly as before splits could be members: the six
    /// keys a build with tab groups reads by name. `splits` is written only
    /// when the group has one, so a group without one is saved as it always was.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(profileID, forKey: .profileID)
        try c.encode(name, forKey: .name)
        try c.encode(color, forKey: .color)
        try c.encode(tabs, forKey: .tabs)
        try c.encodeIfPresent(extensionOwnerID, forKey: .extensionOwnerID)
        let layouts = splitLayouts
        if !layouts.isEmpty { try c.encode(layouts, forKey: .splits) }
    }

    private struct LenientLayout: Decodable {
        let value: TabGroupSplitLayout?
        init(from decoder: Decoder) throws {
            value = try? TabGroupSplitLayout(from: decoder)
        }
    }

    /// The splits as the file and iCloud describe them.
    public var splitLayouts: [TabGroupSplitLayout] { splits.map(TabGroupSplitLayout.init) }

    /// The name, or what an unnamed group is called ("3 Tabs"). A split counts its panes:
    /// "3 Tabs" means three pages, as in Chrome.
    public var displayName: String {
        name.isEmpty ? TabGroup.countText(tabs.count) : name
    }

    public static func countText(_ count: Int) -> String {
        count == 1 ? "1 Tab" : "\(count) Tabs"
    }

    /// The member with `id`: a tab or a split, not a pane.
    public func member(withID id: UUID) -> TabGroupMember? {
        members.first { $0.id == id }
    }

    /// The split holding the pane `tabID`.
    public func split(holding tabID: Tab.ID) -> SplitViewItem? {
        splits.first { $0.tabs.contains { $0.id == tabID } }
    }

    /// The place of a tab in `tabs` (the flat list a build without splits in
    /// groups keeps) as a place among `members`: a pane counts as its split.
    public func memberIndex(forTabIndex index: Int) -> Int {
        var remaining = max(0, index)
        for (offset, member) in members.enumerated() {
            let count = member.tabs.count
            if remaining < count { return offset }
            remaining -= count
        }
        return members.count
    }

    /// The place among `tabs` of a member's first tab.
    public func tabIndex(ofMember id: UUID) -> Int? {
        var index = 0
        for member in members {
            if member.id == id { return index }
            index += member.tabs.count
        }
        return nil
    }

    // MARK: - The rules every path into a group keeps

    /// Group tabs as the store keeps them: `today` tabs, one per id, ordered by rank.
    static func normalized(_ tabs: [Tab]) -> [Tab] {
        normalized(members: tabs.map { .tab($0) }).flatMap(\.tabs)
    }

    /// Members as the store keeps them, whichever way they came in (a drop,
    /// a menu, the file, iCloud, an extension's event):
    ///
    /// 1. A tab is in the group once, and in at most one split. The first place wins.
    /// 2. A split has two to four panes. With one pane left it is no longer
    ///    a split: the pane is a plain member at the split's place. With more
    ///    than four its panes are plain members.
    /// 3. Every tab is a `today` tab.
    /// 4. A split remembers no places to return its panes to
    ///    (`memberPlacements`): inside a group it comes apart where it sits.
    /// 5. Members are in rank order. A split has its first pane's rank, and
    ///    its other panes rank after it and before the next member, so the
    ///    flat list of tabs is in rank order too: a build without splits in
    ///    groups sorts that list by rank and shows the panes together.
    static func normalized(members: [TabGroupMember]) -> [TabGroupMember] {
        var seen = Set<UUID>()
        func today(_ tab: Tab) -> Tab {
            var tab = tab
            tab.setKind(.today)
            return tab
        }
        var kept: [TabGroupMember] = []
        for member in members {
            switch member {
            case .tab(let tab):
                if seen.insert(tab.id).inserted { kept.append(.tab(today(tab))) }
            case .split(var split):
                let panes = split.tabs.filter { $0.id != split.id && seen.insert($0.id).inserted }.map(today)
                guard (2 ... SplitViewItem.maxPanes).contains(panes.count), seen.insert(split.id).inserted else {
                    for (offset, pane) in panes.enumerated() {
                        var pane = pane
                        // The first takes the split's place; the others follow it in list order.
                        if offset == 0, !split.sortRank.isEmpty { pane.sortRank = split.sortRank }
                        kept.append(.tab(pane))
                    }
                    continue
                }
                split.tabs = panes
                split.memberPlacements = [:]
                // Kept as they are while there is one for each pane (no drift on every write).
                if Set(split.widthFactors.keys) != Set(panes.map(\.id)) {
                    split.widthFactors = SplitViewItem.normalizedFactors(
                        split.widthFactors.filter { key, _ in panes.contains { $0.id == key } }, tabIDs: panes.map(\.id))
                }
                if !panes.contains(where: { $0.id == split.focusTabID }) { split.focusTabID = panes[0].id }
                if split.sortRank.isEmpty { split.sortRank = panes[0].sortRank }
                kept.append(.split(split))
            }
        }
        let ranks = kept.map(\.sortRank)
        if ranks.contains(where: \.isEmpty) || Set(ranks).count != ranks.count {
            // No usable ranks (a hand-edited or synced list): the list's order is the order.
            for (index, rank) in LexoRank.initialSequence(count: kept.count).enumerated() { kept[index].sortRank = rank }
        } else {
            kept = RankedSortable.ordered(kept, by: \.sortRank)
        }
        return rankingPanes(kept)
    }

    /// Rule 5's second half: each split's panes get ranks between the split's
    /// own and the next member's. When a gap has no room, the whole flat list
    /// is ranked afresh, in order.
    private static func rankingPanes(_ members: [TabGroupMember]) -> [TabGroupMember] {
        var out = members
        for index in out.indices {
            guard case .split(var split) = out[index] else { continue }
            let next = index + 1 < out.count ? out[index + 1].sortRank : nil
            var previous = split.sortRank
            split.tabs[0].sortRank = previous
            for pane in split.tabs.indices.dropFirst() {
                let rank = split.tabs[pane].sortRank
                if rank > previous, next.map({ rank < $0 }) ?? true {
                    previous = rank
                    continue
                }
                guard let between = SyncRanks.between(previous, next), between > previous, next.map({ between < $0 }) ?? true else {
                    return respread(members)
                }
                split.tabs[pane].sortRank = between
                previous = between
            }
            out[index] = .split(split)
        }
        return out
    }

    private static func respread(_ members: [TabGroupMember]) -> [TabGroupMember] {
        var ranks = LexoRank.initialSequence(count: members.reduce(0) { $0 + $1.tabs.count })[...]
        return members.map { member in
            switch member {
            case .tab(var tab):
                tab.sortRank = ranks.removeFirst()
                return .tab(tab)
            case .split(var split):
                for pane in split.tabs.indices { split.tabs[pane].sortRank = ranks.removeFirst() }
                split.sortRank = split.tabs[0].sortRank
                return .split(split)
            }
        }
    }

    /// Members from the flat list of tabs and the descriptions of the splits,
    /// as the file and iCloud keep them. A description counts only for what
    /// it can show:
    ///
    /// - one that is not well formed (one pane, five, a repeat) is ignored;
    /// - its panes are the ids that are tabs of this group and that no
    ///   earlier description claimed;
    /// - with two or more such panes it is a split, at its first such pane's
    ///   place, in `panes` order, so panes that sat apart come together;
    /// - with fewer it is no split, and the panes are plain tabs.
    public static func members(tabs: [Tab], splits: [TabGroupSplitLayout]) -> [TabGroupMember] {
        let plain = normalized(members: tabs.map { .tab($0) }).flatMap(\.tabs)
        guard !splits.isEmpty else { return plain.map { .tab($0) } }
        let byID = Dictionary(plain.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var claimed = Set<UUID>()
        var splitIDs = Set<UUID>()
        var made: [Tab.ID: SplitViewItem] = [:]
        for layout in splits where layout.isWellFormed && byID[layout.id] == nil && !splitIDs.contains(layout.id) {
            let panes = layout.panes.compactMap { byID[$0] }.filter { !claimed.contains($0.id) }
            guard panes.count >= 2 else { continue }
            claimed.formUnion(panes.map(\.id))
            splitIDs.insert(layout.id)
            let alive = Set(panes.map(\.id))
            var split = SplitViewItem(
                id: layout.id,
                orientation: layout.orientation,
                focusTabID: layout.focus.flatMap { alive.contains($0) ? $0 : nil },
                widthFactors: (layout.widthFactors ?? [:]).filter { alive.contains($0.key) },
                tabs: panes,
                sortRank: panes[0].sortRank,
                customIcon: layout.customIcon,
                title: layout.title
            )
            // As written when every pane is here, not normalized again.
            if panes.count == layout.panes.count, let factors = layout.widthFactors { split.widthFactors = factors }
            made[panes[0].id] = split
        }
        var members: [TabGroupMember] = []
        for tab in plain {
            if let split = made[tab.id] {
                members.append(.split(split))
            } else if !claimed.contains(tab.id) {
                members.append(.tab(tab))
            }
        }
        return normalized(members: members)
    }
}

/// A space's row for a tab group: where the group sits in that space's
/// pinned or Today section. `group` mirrors the profile's one record
/// (`SidebarStore.tabGroupsByID`); the store rewrites it in every space
/// whenever the group changes, so the sidebar's tree, outline and
/// observation see a group's tabs the way they see a folder's children.
public struct TabGroupReference: Identifiable, Equatable, Codable {
    /// The row's id, different in each space.
    public let id: UUID
    public var sortRank: String
    public var group: TabGroup

    public var groupID: TabGroup.ID { group.id }

    public init(id: UUID = UUID(), sortRank: String = "", group: TabGroup) {
        self.id = id
        self.sortRank = sortRank
        self.group = group
    }
}

extension TabGroupReference: SidebarRanked {}

/// Settings › General › Tab groups. On by default (owner, 2026-12-03); a
/// person who turned it off keeps it off. Off: nothing offers to make a
/// group, and the command bar lists none. Groups made while it was on stay
/// in the sidebar and keep working.
public enum TabGroupsPreference {
    public static let defaultsKey = "rearc.tabGroupsEnabled"

    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: defaultsKey)
    }
}

/// Delete Group's confirmation (Chrome's "Delete tab group?"), and the same
/// question when a group's last tab is closed or moved out (Chrome's "Close
/// tab and delete group?"). One "Don't ask again" covers both, as Chrome's does.
public enum TabGroupDeleteConfirmation {
    /// Why the group is about to be deleted.
    public enum Reason: Equatable, Sendable {
        /// Delete Group…
        case deleteGroup
        /// ⌘W, Close Tab or Archive Tab on the group's last tabs (how many).
        case closingLastTabs(Int)
        /// The last tabs leave the group and stay open: Remove from Group, a
        /// drag out, a pin, another group, another space.
        case removingLastTabs(Int)
    }

    /// "Don't ask again" was ticked.
    public static let defaultsKey = "rearc.tabGroupDeleteWithoutAsking"

    public static func asks(in defaults: UserDefaults) -> Bool {
        !defaults.bool(forKey: defaultsKey)
    }

    public static func setAsks(_ asks: Bool, in defaults: UserDefaults) {
        defaults.set(!asks, forKey: defaultsKey)
    }

    public static let title = "Delete tab group?"

    public static func title(for reason: Reason) -> String {
        switch reason {
        case .deleteGroup: title
        case .closingLastTabs(let count): count == 1 ? "Close tab and delete group?" : "Close tabs and delete group?"
        case .removingLastTabs(let count): count == 1 ? "Remove tab and delete group?" : "Remove tabs and delete group?"
        }
    }
    public static let confirmTitle = "Delete Group"
    public static let cancelTitle = "Cancel"
    public static let dontAskTitle = "Don't ask again"

    /// `spaceCount`: the spaces that show the group now. `syncOn`: iCloud
    /// sync carries the delete to the person's other Macs.
    public static func message(groupName: String, tabCount: Int, spaceCount: Int, syncOn: Bool = false) -> String {
        let named = groupName.isEmpty ? "This group" : "“\(groupName)”"
        let spaces: String
        switch spaceCount {
        case 0: spaces = "\(named) is deleted."
        case 1: spaces = "\(named) is removed from the space that shows it."
        default: spaces = "\(named) is removed from every space that shows it (\(spaceCount) spaces)."
        }
        let tabs: String
        switch tabCount {
        case 0: tabs = ""
        case 1: tabs = " Its tab closes and goes to the Archive."
        default: tabs = " Its \(tabCount) tabs close and go to the Archive."
        }
        return spaces + tabs + (syncOn ? " It is deleted on your other Macs too." : "")
    }

    /// The words under `title(for:)`. For the last tabs: the group has no tab
    /// left, so it is deleted from every space that shows it.
    public static func message(for reason: Reason, groupName: String, tabCount: Int, spaceCount: Int, syncOn: Bool = false) -> String {
        let count: Int, closing: Bool
        switch reason {
        case .deleteGroup: return message(groupName: groupName, tabCount: tabCount, spaceCount: spaceCount, syncOn: syncOn)
        case .closingLastTabs(let tabs): (count, closing) = (tabs, true)
        case .removingLastTabs(let tabs): (count, closing) = (tabs, false)
        }
        let named = groupName.isEmpty ? "this group" : "“\(groupName)”"
        let last = count == 1 ? "This is the last tab of \(named)." : "These are the last tabs of \(named)."
        let it = count == 1 ? "it" : "them"
        let spaces: String
        switch spaceCount {
        case 0: spaces = "deletes the group."
        case 1: spaces = "deletes the group from the space that shows it."
        default: spaces = "deletes the group from every space that shows it (\(spaceCount) spaces)."
        }
        let stays = closing ? "" : (count == 1 ? " The tab stays open." : " The tabs stay open.")
        return "\(last) \(closing ? "Closing" : "Removing") \(it) \(spaces)\(stays)" + (syncOn ? " The group is deleted on your other Macs too." : "")
    }
}

/// Tab groups as `sidebar.json` keeps them, under their own key
/// (`SidebarSnapshot.tabGroups`): the groups once each, and which spaces
/// show them where. They are not in the space trees' tables, so a build
/// from before tab groups reads the rest of the file as it always did.
public struct TabGroupsSnapshot: Equatable, Codable {
    /// The format of this key, apart from the file's `schemaVersion`.
    public static let currentVersion = 1

    public struct Reference: Equatable, Codable {
        public var id: UUID
        public var groupID: TabGroup.ID
        public var spaceID: Space.ID
        /// In the space's pinned section, else Today.
        public var pinned: Bool
        public var sortRank: String

        public init(id: UUID, groupID: TabGroup.ID, spaceID: Space.ID, pinned: Bool, sortRank: String) {
            self.id = id
            self.groupID = groupID
            self.spaceID = spaceID
            self.pinned = pinned
            self.sortRank = sortRank
        }
    }

    public var version: Int
    public var groups: [TabGroup]
    public var references: [Reference]

    public var isEmpty: Bool { groups.isEmpty && references.isEmpty }

    public init(groups: [TabGroup] = [], references: [Reference] = []) {
        self.version = TabGroupsSnapshot.currentVersion
        self.groups = groups
        self.references = references
    }

    enum CodingKeys: String, CodingKey { case version, groups, references }

    /// One group or row that does not read is left out; the others load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        groups = (try c.decodeIfPresent([Lenient<TabGroup>].self, forKey: .groups) ?? []).compactMap(\.value)
        references = (try c.decodeIfPresent([Lenient<Reference>].self, forKey: .references) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(TabGroupsSnapshot.currentVersion, forKey: .version)
        try c.encode(groups, forKey: .groups)
        try c.encode(references, forKey: .references)
    }

    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

/// What a build from before tab groups sees of them in `sidebar.json`.
///
/// Such a build ignores the `tabGroups` key and writes the file back without
/// it, so a group saved only there would be gone after one launch of an
/// older ReArc. Each group is therefore also written as a pinned folder
/// holding copies of its tabs, in the first space that shows it (else the
/// first space of its profile): an older build shows the folder, and keeps
/// it. This build takes the copies out again on reading the file, so they
/// are never in a snapshot in memory, the store, or sync.
///
/// The copies have ids of their own (`id(for:)`), so an older build that
/// syncs the folder writes new records and leaves the group's alone.
enum TabGroupShadow {
    private static let mask: [UInt8] = [0x7A, 0xB6, 0x3D, 0x91, 0x5C, 0xE4, 0x00, 0x00, 0x00, 0x2F, 0xC8, 0x17, 0xA3, 0x6E, 0xD5, 0x49]

    /// The copy's id: the original's with fixed bits flipped (the version and
    /// variant bits are left alone).
    static func id(for original: UUID) -> UUID {
        var bytes = withUnsafeBytes(of: original.uuid) { Array($0) }
        for index in bytes.indices { bytes[index] ^= mask[index] }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    struct Tables {
        var spaceContainers: [Space.ID: SidebarSnapshot.SpaceContainerBundle]
        var foldersByID: [UUID: SidebarFolderRecord]
        var tabsByID: [UUID: Tab]
    }

    /// The snapshot's tables with a folder for each group added.
    static func adding(to snapshot: SidebarSnapshot) -> Tables {
        var tables = Tables(spaceContainers: snapshot.spaceContainers, foldersByID: snapshot.foldersByID, tabsByID: snapshot.tabsByID)
        func rank(of id: UUID) -> String {
            tables.tabsByID[id]?.sortRank ?? tables.foldersByID[id]?.sortRank
                ?? snapshot.splitsByID[id]?.sortRank ?? snapshot.easelRefsByID[id]?.sortRank ?? ""
        }
        for group in snapshot.tabGroups.groups {
            let rows = snapshot.tabGroups.references.filter { $0.groupID == group.id && tables.spaceContainers[$0.spaceID] != nil }
            guard let home = rows.first?.spaceID
                ?? snapshot.spaces.first(where: { $0.profileID == group.profileID && tables.spaceContainers[$0.id] != nil })?.id,
                  var bundle = tables.spaceContainers[home] else { continue }
            let folderID = id(for: group.id)
            guard tables.foldersByID[folderID] == nil else { continue }
            var childIDs: [UUID] = []
            for tab in group.tabs {
                var copy = Tab(
                    id: id(for: tab.id), kind: .pinned, title: tab.title, url: tab.url, faviconToken: tab.faviconToken,
                    isUnread: tab.isUnread, sortRank: tab.sortRank, customTitle: tab.customTitle, lastActiveAt: tab.lastActiveAt,
                    customIcon: tab.customIcon
                )
                copy.customTitleIsAutomatic = tab.customTitleIsAutomatic
                guard tables.tabsByID[copy.id] == nil else { continue }
                tables.tabsByID[copy.id] = copy
                childIDs.append(copy.id)
            }
            // Where the group's row is when it is pinned there, else after the space's pins.
            let pinnedRow = rows.first(where: { $0.spaceID == home && $0.pinned })
            let sortRank = pinnedRow?.sortRank ?? LexoRank.after(bundle.pinned.childIDs.map(rank(of:)).max())
            tables.foldersByID[folderID] = SidebarFolderRecord(id: folderID, title: group.displayName, childIDs: childIDs, sortRank: sortRank)
            bundle.pinned.childIDs.append(folderID)
            tables.spaceContainers[home] = bundle
        }
        return tables
    }

    /// Takes the folders `adding(to:)` wrote out of a snapshot just read.
    static func remove(from snapshot: inout SidebarSnapshot) {
        var ids = Set<UUID>()
        for group in snapshot.tabGroups.groups {
            let folderID = id(for: group.id)
            guard let folder = snapshot.foldersByID.removeValue(forKey: folderID) else { continue }
            ids.insert(folderID)
            for child in folder.childIDs where snapshot.foldersByID[child] == nil && snapshot.splitsByID[child] == nil {
                snapshot.tabsByID[child] = nil
                ids.insert(child)
            }
        }
        guard !ids.isEmpty else { return }
        for (spaceID, var bundle) in snapshot.spaceContainers {
            bundle.pinned.childIDs.removeAll { ids.contains($0) }
            bundle.unpinned.childIDs.removeAll { ids.contains($0) }
            snapshot.spaceContainers[spaceID] = bundle
        }
        snapshot.expandedFolderIDs.removeAll { ids.contains($0) }
    }
}
