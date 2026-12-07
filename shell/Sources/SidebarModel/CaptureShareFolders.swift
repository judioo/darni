import Foundation

/// The copies of captures handed to Messages or Markup (the capture menu's
/// Send via iMessage… and Edit): one folder per capture, `<root>/<id>/`.
/// A copy that was handed out is not removed with the menu, as the other app
/// may still read it. Darni removes these folders once they are a day old,
/// at launch and at quit (security's should, review of aac560107..381302a90).
public enum CaptureShareFolders {
    public static let folderName = "Darni-Capture"
    /// A folder whose newest change is older than this goes.
    public static let maximumAge: TimeInterval = 24 * 60 * 60

    /// The root in the system's temporary folder. A launch that is not the
    /// person's own (the self-test, tests) keeps its copies in its own data
    /// root, so it never sweeps the person's.
    public static var defaultRoot: URL {
        let base = ShellDataLocation.isOverridden
            ? ShellDataLocation.root.appendingPathComponent("Temporary", isDirectory: true)
            : FileManager.default.temporaryDirectory
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The folder for one capture.
    public static func folder(for id: UUID, root: URL = defaultRoot) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Removes the capture folders in `root` last changed more than a day
    /// before `now`. Only folders named as a capture's id, directly in
    /// `root`, are looked at; links are never followed, and nothing else in
    /// `root` or outside it is touched. Returns what it removed.
    @discardableResult
    public static func sweep(root: URL = defaultRoot, now: Date, fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles]) else { return [] }
        var removed: [URL] = []
        for entry in entries {
            guard UUID(uuidString: entry.lastPathComponent) != nil,
                  let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let changed = newestChange(of: entry, folderDate: values.contentModificationDate, fileManager: fileManager),
                  now.timeIntervalSince(changed) > maximumAge else { continue }
            if (try? fileManager.removeItem(at: entry)) != nil { removed.append(entry) }
        }
        return removed
    }

    /// The folder's own date or its newest file's: Markup saves over the copy in place.
    private static func newestChange(of folder: URL, folderDate: Date?, fileManager: FileManager) -> Date? {
        let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dates = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return (dates + [folderDate].compactMap { $0 }).max()
    }
}
