import Foundation

/// Clearing browsing data, for the sidebar's own files: the closed tabs
/// (⇧⌘T's stack) are the only page addresses the sidebar keeps that are not
/// the person's own lists. Open tabs, pinned tabs, folders, favourites and the
/// Archive stay. The sync journal in `sidebar.json` holds ids only.
extension SidebarSnapshot {
    /// Forgets the closed tabs of `profileID`'s storage, or every closed tab
    /// when it is nil, as `SidebarStore.forgetClosedTabs(ofProfile:)` does.
    @discardableResult
    public mutating func forgetClosedTabs(ofProfile profileID: Profile.ID?) -> Int {
        let profileOfSpace = Dictionary(spaces.map { ($0.id, $0.profileID) }, uniquingKeysWith: { first, _ in first })
        return closedTabStack.forgetForClear(ofProfile: profileID) { profileOfSpace[$0] }
    }
}

extension SidebarBackup {
    /// What a clear did to the copies of the sidebar file kept beside it.
    public struct ClosedTabsForgotten: Equatable {
        /// Closed tabs forgotten across the copies.
        public var count = 0
        /// Archived tabs forgotten across the copies ("Also clear the Archive").
        public var archived = 0
        /// Copies written again without them.
        public var rewritten: [URL] = []
        /// Copies that are not JSON: left as they are, nothing in them can
        /// be told apart (a profile's clear, or not a damaged copy).
        public var unreadable: [URL] = []
        /// Damaged copies (`sidebar.corrupt-*.json` that are not JSON) a full
        /// clear deleted: nothing in them could be cleared any other way.
        public var deleted: [URL] = []

        public init() {}
    }

    /// Every copy of the sidebar file Darni keeps: `Backups/sidebar-*.json`
    /// (before iCloud replaced it), and beside it `sidebar.before-arc-twin-repair-*.json`
    /// and `sidebar.corrupt-*.json` (a file the recovery set aside).
    public static func copies(besides fileURL: URL) -> [URL] {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        let beside = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).filter {
            let name = $0.lastPathComponent
            return name.hasSuffix(".json") && (name.hasPrefix(arcTwinRepairPrefix) || name.hasPrefix(corruptPrefix))
        }
        let backups = ((try? fm.contentsOfDirectory(at: folder(besides: fileURL), includingPropertiesForKeys: nil)) ?? []).filter {
            $0.lastPathComponent.hasPrefix(backupPrefix) && $0.pathExtension == "json"
        }
        return (beside + backups).sorted { $0.path < $1.path }
    }

    /// Clearing browsing data: forgets the closed tabs of `profileID` (nil:
    /// every profile's) in each copy of the sidebar file, so restoring one
    /// brings none back, and the archived tabs `clearsArchive` names (by
    /// the profile of their space; nil when that space is gone). Only those
    /// change; everything else in a copy, including what this build doesn't
    /// know, is kept as it was. A copy is written again only when it had
    /// some. `deletingDamagedCopies` (a full clear) deletes the damaged
    /// copies that are not JSON at all.
    @discardableResult
    public static func forgetClosedTabs(besides fileURL: URL, ofProfile profileID: Profile.ID?,
                                        clearsArchive: (Profile.ID?) -> Bool = { _ in false },
                                        deletingDamagedCopies: Bool = false) -> ClosedTabsForgotten {
        var result = ClosedTabsForgotten()
        // A test never rewrites the person's own files (security QD-01).
        let ownFolder = ShellDataLocation.defaultRoot.standardizedFileURL.path + "/"
        guard !(ShellFileLog.isTestProcess && fileURL.standardizedFileURL.path.hasPrefix(ownFolder)) else { return result }
        for copy in copies(besides: fileURL) {
            guard let data = try? Data(contentsOf: copy) else { continue }
            guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                if deletingDamagedCopies, copy.lastPathComponent.hasPrefix(corruptPrefix),
                   (try? FileManager.default.removeItem(at: copy)) != nil {
                    result.deleted.append(copy)
                } else {
                    result.unreadable.append(copy)
                }
                continue
            }
            let profiles = profileOfSpace(in: object)
            var changed = false
            if let stackObject = object["closedTabStack"], let stackData = try? JSONSerialization.data(withJSONObject: stackObject) {
                if var stack = try? JSONDecoder().decode(ClosedTabStack.self, from: stackData) {
                    let forgotten = stack.forgetForClear(ofProfile: profileID) { profiles[$0] }
                    if forgotten > 0, let encoded = try? JSONEncoder().encode(stack),
                       let encodedObject = try? JSONSerialization.jsonObject(with: encoded) {
                        object["closedTabStack"] = encodedObject
                        result.count += forgotten
                        changed = true
                    }
                } else {
                    // Closed tabs this build can't read: none can be told apart, so all go.
                    object["closedTabStack"] = ["records": [Any]()]
                    changed = true
                }
            }
            if let archiveObject = object["archivedTabs"], let archiveData = try? JSONSerialization.data(withJSONObject: archiveObject) {
                if var archive = try? JSONDecoder().decode([ArchivedTabRecord].self, from: archiveData) {
                    let forgotten = archive.forgetForClear(where: clearsArchive) { profiles[$0] }
                    if forgotten > 0, let encoded = try? JSONEncoder().encode(archive),
                       let encodedObject = try? JSONSerialization.jsonObject(with: encoded) {
                        object["archivedTabs"] = encodedObject
                        result.archived += forgotten
                        changed = true
                    }
                } else if clearsArchive(nil) {
                    // An archive this build can't read: none of it can be told apart.
                    object["archivedTabs"] = [Any]()
                    changed = true
                }
            }
            if changed, write(object, to: copy) { result.rewritten.append(copy) }
        }
        return result
    }

    /// The profile of each space in a copy, read from its `spaces` list.
    private static func profileOfSpace(in object: [String: Any]) -> [Space.ID: Profile.ID] {
        var map: [Space.ID: Profile.ID] = [:]
        for space in object["spaces"] as? [[String: Any]] ?? [] {
            guard let id = (space["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let profile = (space["profileID"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
            map[id] = map[id] ?? profile
        }
        return map
    }

    private static func write(_ object: [String: Any], to url: URL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return false }
        return (try? data.write(to: url, options: [.atomic])) != nil
    }
}

extension Array where Element == ArchivedTabRecord {
    /// "Also clear the Archive": forgets the archived tabs whose profile (that
    /// of the space they were archived from; nil when it is gone)
    /// `shouldForget` names. Returns how many.
    @discardableResult
    public mutating func forgetForClear(where shouldForget: (Profile.ID?) -> Bool, profileOfSpace: (Space.ID) -> Profile.ID?) -> Int {
        let before = count
        removeAll { shouldForget($0.spaceID.flatMap(profileOfSpace)) }
        return before - count
    }
}

extension SidebarSnapshot {
    /// As `SidebarStore.forgetArchivedTabs(where:)` does.
    @discardableResult
    public mutating func forgetArchivedTabs(where shouldForget: (Profile.ID?) -> Bool) -> Int {
        let profileOfSpace = Dictionary(spaces.map { ($0.id, $0.profileID) }, uniquingKeysWith: { first, _ in first })
        return archivedTabs.forgetForClear(where: shouldForget) { profileOfSpace[$0] }
    }
}

/// What Settings says about Clear Browsing Data, in Darni's words; kept out
/// of the views so tests can read it.
public enum ClearBrowsingDataText {
    /// The line under Clear Browsing Data, for a profile and a container.
    public static let keeps = "Clearing also forgets recently closed tabs. Open and pinned tabs, folders, Favorites and the Archive stay, and the Archive includes tabs you closed."
    /// The same line when the Archive is cleared too.
    public static let keepsWithoutArchive = "Clearing also forgets recently closed tabs and the Archive. Open and pinned tabs, folders and Favorites stay."
    /// The tick under Clear Browsing Data, on unless the person turns it off.
    public static let alsoClearArchive = "Also clear the Archive"

    public static func keeps(clearingArchive: Bool) -> String {
        clearingArchive ? keepsWithoutArchive : keeps
    }
}
