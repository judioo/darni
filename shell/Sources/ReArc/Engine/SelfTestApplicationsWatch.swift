import Foundation

/// Security WA-01: Chromium made `~/Applications/Chromium Apps.localized` (a strings file and an
/// icon in it, and `~/Applications` itself when missing) the first time an extension left a profile
/// in a process, and Darni removes its blocker extension when blocking is switched off or a list
/// update takes over. Engine patch tab/121 gives that code an empty path. The self-test lists the
/// person's Applications folder before and after the steps that remove the blocker, and fails when
/// anything is new.
///
/// Only the folder's listing is read: names and times from `lstat`, never what an entry holds. The
/// one folder looked into is Chromium's own, for the times of the files that code writes, so that a
/// Mac where an earlier build already left the folder still shows a write. Nothing is ever deleted
/// or changed: a failure names what is new and leaves it for a person.
enum SelfTestApplicationsWatch {
    struct Entry: Equatable {
        var name: String
        /// The birth time, in nanoseconds since 1970 (0 when `lstat` failed).
        var born: Int64
    }

    struct Snapshot: Equatable {
        /// The folder's entries by name, hidden ones too; nil when there is no such folder.
        var entries: [Entry]?
        /// With Chromium's own apps folder there already: the latest change time among the files
        /// an engine without tab/121 writes in it (0 when it holds none). Nil without that folder.
        var engineFolderChanged: Int64?
    }

    /// The name Chromium gives the folder on an unbranded build (`apps_folder_support.mm`).
    static let engineFolderName = "Chromium Apps.localized"

    /// The person's own Applications folder, by the lookup the engine itself uses
    /// (`NSApplicationDirectory` in the user domain), so both follow a moved home folder alike.
    static var folder: URL? { FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).first }

    static func snapshot(of folder: URL) -> Snapshot {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return Snapshot() }
        let entries = names.sorted().map { Entry(name: $0, born: times(folder.appendingPathComponent($0).path)?.born ?? 0) }
        return Snapshot(entries: entries, engineFolderChanged: engineFolderChanged(in: folder))
    }

    /// What `after` has that `before` did not: a new name, or a name made again (another birth time).
    static func new(before: Snapshot, after: Snapshot) -> [Entry] {
        let known = Dictionary((before.entries ?? []).map { ($0.name, $0.born) }, uniquingKeysWith: { first, _ in first })
        return (after.entries ?? []).filter { known[$0.name] != $0.born }
    }

    /// Why the step fails, or nil when the folder is as it was.
    static func problem(before: Snapshot, after: Snapshot, step: String) -> String? {
        var found: [String] = []
        if before.entries == nil, after.entries != nil { found.append("the Applications folder itself was made") }
        let made = new(before: before, after: after)
        if !made.isEmpty { found.append("new: " + made.map { "\"\(printable($0.name))\" (born \(clock($0.born)))" }.joined(separator: ", ")) }
        if made.allSatisfy({ $0.name != engineFolderName }), let was = before.engineFolderChanged, let now = after.engineFolderChanged, was != now {
            found.append("\"\(engineFolderName)\", which was there before, was written to at \(clock(now))")
        }
        guard !found.isEmpty else { return nil }
        return "the person's Applications folder changed while \(step) (\(found.joined(separator: "; "))): an engine with tab/121 makes "
            + "nothing there (security WA-01). Nothing was deleted: it is a person's to look at and remove"
    }

    /// For the log of a step that passed. Counts only: the names are the person's own.
    static func summary(_ snapshot: Snapshot) -> String {
        guard let entries = snapshot.entries else { return "there is no Applications folder in the home folder, before or after" }
        return "\(entries.count) entries before and after, nothing new"
            + (snapshot.engineFolderChanged == nil ? "" : "; an earlier build's \"\(engineFolderName)\" is there and was not written to")
    }

    // MARK: Which engines the check applies to

    enum Gate: Equatable {
        case check
        case skip(String)
    }

    /// `REARC_SELFTEST_APPLICATIONS_CHECK=1` runs the check on any engine, `=0` never.
    static let environmentKey = "REARC_SELFTEST_APPLICATIONS_CHECK"
    /// The pin tab/121 was written at. Every engine of an earlier version was built without it.
    static let firstVersion = [159, 0, 8154, 59]
    /// The engines built at that pin without it, by overlay revision (`ReArcEngineRevision`, which
    /// release.sh stamps): the engine of Darni 1807. An engine has no version, ABI or feature
    /// marker for tab/121, since the patch is the early return alone.
    static let revisionsWithoutThePatch: Set<String> = ["3b0df620873abf15463f348ec981ec8fada71416"]

    /// On unless the engine is known to be without tab/121, so the check comes on by itself with
    /// the first release engine that has the patch, and an engine nothing is known about is checked.
    static func gate(engineVersion: String, engineRevision: String?, environment: [String: String]) -> Gate {
        switch environment[environmentKey] {
        case "1": return .check
        case "0": return .skip("switched off by \(environmentKey)=0")
        default: break
        }
        let parts = engineVersion.split(separator: ".").map { Int($0) }
        guard parts.count == firstVersion.count, !parts.contains(nil) else { return .check }
        let version = parts.compactMap { $0 }
        if version.lexicographicallyPrecedes(firstVersion) {
            return .skip("engine \(engineVersion) is older than \(firstVersion.map(String.init).joined(separator: ".")), the first with tab/121")
        }
        if version == firstVersion, let engineRevision, revisionsWithoutThePatch.contains(engineRevision) {
            return .skip("engine \(engineVersion) at overlay \(engineRevision.prefix(10)) was built without tab/121")
        }
        return .check
    }

    // MARK: Times

    private static func times(_ path: String) -> (born: Int64, changed: Int64)? {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }
        return (nanoseconds(status.st_birthtimespec), max(nanoseconds(status.st_ctimespec), nanoseconds(status.st_mtimespec)))
    }

    /// The folder's `Icon\r`, its `.localized` folder and the strings files in that: what
    /// `GetChromeAppsFolder()` writes on every first call. The folder's own times are left out, so
    /// an app a real Chromium puts there is no write of ours; no app bundle in it is looked at.
    private static func engineFolderChanged(in folder: URL) -> Int64? {
        let own = folder.appendingPathComponent(engineFolderName)
        guard times(own.path) != nil else { return nil }
        let strings = own.appendingPathComponent(".localized")
        var paths = [own.appendingPathComponent("Icon\r").path, strings.path]
        paths += ((try? FileManager.default.contentsOfDirectory(atPath: strings.path)) ?? []).map { strings.appendingPathComponent($0).path }
        return paths.compactMap { times($0)?.changed }.reduce(0, max)
    }

    private static func clock(_ nanoseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(nanoseconds) / 1_000_000_000))
    }

    /// A name for a log line: Finder's icon file ends in a carriage return.
    private static func printable(_ name: String) -> String { name.replacingOccurrences(of: "\r", with: "\\r") }
}
