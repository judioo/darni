import Foundation
@testable import SidebarModel

// Frozen copies of what Darni 2026.1204.1940 (and 2026.1203.1807: the same code for these types)
// reads from `sidebar.json`, kept here so that "an older build" in the tests is that build's
// decoders and not this one's. Copied from tag v0.1.0-1940. Do not update them when the product
// types change: a test that then fails is saying a shipped build can no longer read the file.
//
// `Tab`, `SplitViewItem`, `TabGroupColor` and `TabGroupsSnapshot.Reference` are this build's:
// a change to how those read is caught by their own tests.

/// `TabGroup` as 1940 has it: six keys read by name, the rest ignored, and `encode` synthesised
/// from the same six (so its save drops any key it does not know).
struct Frozen1940TabGroup: Identifiable, Equatable, Codable {
    let id: UUID
    var profileID: UUID
    var name: String
    var color: TabGroupColor
    var tabs: [Tab]
    var extensionOwnerID: String?

    enum CodingKeys: String, CodingKey { case id, profileID, name, color, tabs, extensionOwnerID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        profileID = try c.decode(UUID.self, forKey: .profileID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try c.decodeIfPresent(TabGroupColor.self, forKey: .color) ?? .grey
        tabs = Frozen1940TabGroup.normalized(try c.decodeIfPresent([Tab].self, forKey: .tabs) ?? [])
        extensionOwnerID = try c.decodeIfPresent(String.self, forKey: .extensionOwnerID)
    }

    /// 1940's `TabGroup.normalized`: `today` tabs, one per id, ordered by rank.
    static func normalized(_ tabs: [Tab]) -> [Tab] {
        var seen = Set<UUID>()
        let unique = tabs.filter { seen.insert($0.id).inserted }.map { tab -> Tab in
            var tab = tab
            tab.setKind(.today)
            return tab
        }
        guard unique.contains(where: { $0.sortRank.isEmpty }) || Set(unique.map(\.sortRank)).count != unique.count else {
            // 1940's `RankedSortable.sortedTabs`: rank order, ties in list order.
            let ranks = unique.map { $0.sortRank.isEmpty ? "U" : $0.sortRank }
            return unique.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { unique[$0] }
        }
        let ranks = LexoRank.initialSequence(count: unique.count)
        return zip(unique, ranks).map { tab, rank in
            var tab = tab
            tab.sortRank = rank
            return tab
        }
    }
}

/// `TabGroupsSnapshot` as 1940 has it: one group that does not read is left out, and the next
/// save then writes the file without it.
struct Frozen1940TabGroupsSnapshot: Equatable, Codable {
    var version: Int
    var groups: [Frozen1940TabGroup]
    var references: [TabGroupsSnapshot.Reference]

    enum CodingKeys: String, CodingKey { case version, groups, references }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        groups = (try c.decodeIfPresent([Lenient<Frozen1940TabGroup>].self, forKey: .groups) ?? []).compactMap(\.value)
        references = (try c.decodeIfPresent([Lenient<TabGroupsSnapshot.Reference>].self, forKey: .references) ?? []).compactMap(\.value)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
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

/// `ClosedTabPlacement` as 1940 has it. Synthesised, so an unknown case fails the decode, and with
/// it the whole file.
enum Frozen1940ClosedTabPlacement: Equatable, Codable {
    case favorite(profileID: UUID, index: Int)
    case section(ItemContainerKind.SpaceSection, index: Int)
    case folder(UUID, index: Int)
    case splitPane(splitID: UUID, paneIndex: Int, section: ItemContainerKind.SpaceSection, index: Int)
}

struct Frozen1940ClosedTabRecord: Equatable, Codable {
    var tab: Tab
    var spaceID: UUID
    var placement: Frozen1940ClosedTabPlacement?
    var split: SplitViewItem?
    var batchID: UUID?
    var tabGroupID: UUID?
    var tabGroupIndex: Int?
    var splitFolderID: UUID?
}

struct Frozen1940ClosedTabStack: Equatable, Codable {
    var records: [Frozen1940ClosedTabRecord]
}

/// The journal's mutation enum as 1940 has it. Synthesised and strict, as the placement is.
enum Frozen1940JournalMutation: Equatable, Codable {
    case insertItem(id: UUID, spaceID: UUID?, container: SidebarItemContainer?, sortRank: String)
    case upsertItem(id: UUID)
    case moveItem(id: UUID, spaceID: UUID?, container: SidebarItemContainer?, sortRank: String)
    case placeItemInFolder(id: UUID, folderID: UUID, sortRank: String)
    case deleteItem(id: UUID)
    case insertSpace(id: UUID, sortRank: String)
    case upsertSpace(id: UUID)
    case moveSpace(id: UUID, sortRank: String)
    case deleteSpace(id: UUID)
    case focusSpace(spaceID: UUID)
}

struct Frozen1940JournalEntry: Equatable, Codable {
    let sequence: UInt64
    let timestamp: Date
    let deviceID: UUID
    let mutation: Frozen1940JournalMutation
}

/// The parts of `sidebar.json` the storage tests read with 1940's decoders. `schemaVersion` is
/// checked as 1940 checks it: a higher number refuses the file.
struct Frozen1940SidebarFile: Decodable {
    static let schemaVersion = 10

    var schemaVersion: Int
    /// nil when the file has no groups: the key is then not written.
    var tabGroups: Frozen1940TabGroupsSnapshot?
    var closedTabStack: Frozen1940ClosedTabStack
    var journalPersistedTail: [Frozen1940JournalEntry]
    var tabsByID: [UUID: Tab]
    var splitsByID: [UUID: SplitViewItem]
    var foldersByID: [UUID: SidebarFolderRecord]
    var selectedItemID: UUID?

    enum CodingKeys: String, CodingKey {
        case schemaVersion, tabGroups, closedTabStack, journalPersistedTail, tabsByID, splitsByID, foldersByID, selectedItemID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        if schemaVersion > Self.schemaVersion {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c, debugDescription: "newer schema")
        }
        tabGroups = try c.decodeIfPresent(Frozen1940TabGroupsSnapshot.self, forKey: .tabGroups)
        closedTabStack = try c.decodeIfPresent(Frozen1940ClosedTabStack.self, forKey: .closedTabStack) ?? Frozen1940ClosedTabStack(records: [])
        journalPersistedTail = try c.decodeIfPresent([Frozen1940JournalEntry].self, forKey: .journalPersistedTail) ?? []
        tabsByID = try c.decode([UUID: Tab].self, forKey: .tabsByID)
        splitsByID = try c.decodeIfPresent([UUID: SplitViewItem].self, forKey: .splitsByID) ?? [:]
        foldersByID = try c.decodeIfPresent([UUID: SidebarFolderRecord].self, forKey: .foldersByID) ?? [:]
        selectedItemID = try c.decodeIfPresent(UUID.self, forKey: .selectedItemID)
    }
}

// MARK: - Sync, as 1940 reads it

/// The record kinds 1940 knows. A payload of any other kind fails to decode there: the transport
/// drops the record (`CloudKitSyncTransport.wire(from:)`), and a saved sync state that holds one
/// does not load (`SidebarSyncStateFile.load`), which is Off.
enum Frozen1940SyncRecordKind: String, Codable {
    case profile = "SidebarProfileRecord"
    case space = "SidebarSpaceRecord"
    case item = "SidebarItemRecord"
    case boost = "SidebarBoostRecord"
    case spaceStyle = "SidebarSpaceStyleRecord"
    case spaceArchive = "SidebarSpaceArchiveRecord"
    case spaceIcon = "SidebarSpaceIconRecord"
    case tabGroup = "SidebarTabGroupRecord"
    case contentBlocking = "SidebarContentBlockingRecord"
}

struct Frozen1940SyncPayload: Codable {
    var kind: Frozen1940SyncRecordKind
    var fields: [String: SyncField]
    var tombstone: SyncStamp?

    /// 1940's `SyncRecordPayload.decode`.
    static func decode(_ data: Data) throws -> Frozen1940SyncPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Frozen1940SyncPayload.self, from: data)
    }
}

struct Frozen1940SyncShadowRecord: Codable {
    var payload: Frozen1940SyncPayload
    var serverTag: Data?
    var pending: Bool
}

/// The parts of `sync-state.json` that decide whether 1940 loads it: all of it must decode.
struct Frozen1940SyncState: Codable {
    var version: Int
    var enabled: Bool
    var records: [String: Frozen1940SyncShadowRecord]

    /// 1940's `SidebarSyncStateFile.load`, as far as "does it load" goes: nil is Off.
    static func load(_ data: Data) -> Frozen1940SyncState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let state = try? decoder.decode(Frozen1940SyncState.self, from: data), state.version == 1 else { return nil }
        return state
    }
}
