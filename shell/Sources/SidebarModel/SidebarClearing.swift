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
        /// Copies written again without them.
        public var rewritten: [URL] = []
        /// Copies that are not JSON (a damaged file kept by the recovery):
        /// left as they are, nothing in them can be told apart.
        public var unreadable: [URL] = []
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
    /// brings none back. Only the closed tabs change; everything else in a
    /// copy, including what this build doesn't know, is kept as it was. A
    /// copy is written again only when it had some.
    @discardableResult
    public static func forgetClosedTabs(besides fileURL: URL, ofProfile profileID: Profile.ID?) -> ClosedTabsForgotten {
        var result = ClosedTabsForgotten()
        // A test never rewrites the person's own files (security QD-01).
        let ownFolder = ShellDataLocation.defaultRoot.standardizedFileURL.path + "/"
        guard !(ShellFileLog.isTestProcess && fileURL.standardizedFileURL.path.hasPrefix(ownFolder)) else { return result }
        for copy in copies(besides: fileURL) {
            guard let data = try? Data(contentsOf: copy) else { continue }
            guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                result.unreadable.append(copy)
                continue
            }
            guard let stackObject = object["closedTabStack"],
                  let stackData = try? JSONSerialization.data(withJSONObject: stackObject) else { continue }
            guard var stack = try? JSONDecoder().decode(ClosedTabStack.self, from: stackData) else {
                // Closed tabs this build can't read: none can be told apart, so all go.
                object["closedTabStack"] = ["records": [Any]()]
                if write(object, to: copy) { result.rewritten.append(copy) }
                continue
            }
            let forgotten = stack.forgetForClear(ofProfile: profileID) { profileOfSpace(in: object)[$0] }
            guard forgotten > 0,
                  let encoded = try? JSONEncoder().encode(stack),
                  let encodedObject = try? JSONSerialization.jsonObject(with: encoded) else { continue }
            object["closedTabStack"] = encodedObject
            if write(object, to: copy) {
                result.count += forgotten
                result.rewritten.append(copy)
            }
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

/// What Settings says about Clear Browsing Data, in Darni's words; kept out
/// of the views so tests can read it.
public enum ClearBrowsingDataText {
    /// The line under Clear Browsing Data, for a profile and a container.
    public static let keeps = "Clearing also forgets recently closed tabs. Open and pinned tabs, folders, Favorites and the Archive stay, and the Archive includes tabs you closed."
}
