import Foundation

/// The one way Darni's code and tests remove a whole defaults domain (security QD-06, 2026-12-19).
/// Every removal is of a scratch domain: a test's or the self-test's own name. The person's
/// `com.rearc.browser`, any name that starts with it, and the running app's own bundle ID are
/// refused, so one typo in a fixed name can't empty the owner's settings. A refusal stops the
/// process (`preconditionFailure`): a test or self-test that reaches one has a bug to fix.
///
/// `removePersistentDomain` empties a domain but leaves its file in ~/Library/Preferences, and
/// cfprefsd writes the emptied file again a few seconds later (measured 12-19: 27 of 40 came back
/// after a 3 s wait), so a file can't be removed right away for good. Each removed name is noted
/// in a ledger instead (one empty file per name in Caches/darni-scratch-defaults), and the first
/// removal in a later process removes the files that are still empty and the notes. Only names
/// this helper removed are ever swept, each checked again against these rules at the moment its
/// file is deleted (security should 2); other files in the folder are not touched.
///
/// The same rule exists for scripts (shell/scripts/release/defaults_guard.py and .sh). Every name
/// and each side's expected answer is in shell/scripts/release/tests/fixtures/defaults-domains.tsv,
/// which `ScratchDefaultsTests` and the scripts' tests both check. The lists differ on purpose:
/// scripts also clean up QA and verify copies (`com.rearc.qa.*`, `com.rearc.browser.verify`), which
/// no code here ever removes, and only Swift tests name a scratch domain after a test class.
public enum ScratchDefaults {
    /// The person's own Darni settings.
    public static let personsDomain = "com.rearc.browser"
    /// Names that start like this are scratch names (`darni-selftest-sleep-<UUID>`, `rearc-haptics-<UUID>`,
    /// `rearc.tests.<name>.<UUID>`). A test class's name, alone or followed by `.` or `-`, is too.
    public static let scratchPrefixes = ["darni-", "rearc-", "darni.", "rearc."]

    /// Why `name` must not be removed, or nil when it is a scratch domain.
    public static func refusal(_ name: String, bundleID: String? = Bundle.main.bundleIdentifier) -> String? {
        if name.isEmpty { return "an empty domain name" }
        if name.contains("/") || name.contains("..") || name.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return "\"\(name)\" is not a plain domain name"
        }
        if name.hasPrefix(personsDomain) { return "\(name) is (or starts with) the person's own \(personsDomain)" }
        if let bundleID, !bundleID.isEmpty, name == bundleID { return "\(name) is this app's own domain" }
        if scratchPrefixes.contains(where: name.hasPrefix) || isTestClassName(name) { return nil }
        return "\(name) is not a scratch name (darni-…, rearc-…, or a test class's name)"
    }

    /// `FooTests`, `FooTests.<anything>` or `FooTests-<anything>`.
    static func isTestClassName(_ name: String) -> Bool {
        let head = name.prefix { $0 != "." && $0 != "-" }
        guard let first = head.first, first.isUppercase, head.hasSuffix("Tests") else { return false }
        return head.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Removes the scratch domain `name` through `defaults` (or the standard store), and notes it so
    /// its emptied file goes too. Refuses anything that is not a scratch name.
    public static func remove(named name: String, from defaults: UserDefaults? = nil,
                              file: StaticString = #file, line: UInt = #line) {
        if let problem = refusal(name) {
            preconditionFailure("ScratchDefaults refused to remove a domain: \(problem)", file: file, line: line)
        }
        (defaults ?? .standard).removePersistentDomain(forName: name)
        leftovers.removed(name)
    }

    /// The ledger of removed names and their files; swept once per process at the first removal.
    static let leftovers: Leftovers = {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let leftovers = Leftovers(preferences: library.appendingPathComponent("Preferences", isDirectory: true),
                                  ledger: caches.appendingPathComponent("darni-scratch-defaults", isDirectory: true))
        leftovers.sweep()
        return leftovers
    }()

    /// Removed scratch domains' files, and the ledger that names them.
    public struct Leftovers: Sendable {
        public let preferences: URL
        public let ledger: URL
        /// A note or a file younger than this is left for a later sweep: cfprefsd may still write it.
        public let minimumAge: TimeInterval

        public init(preferences: URL, ledger: URL, minimumAge: TimeInterval = 30) {
            self.preferences = preferences
            self.ledger = ledger
            self.minimumAge = minimumAge
        }

        /// Notes `name` as removed, and removes its file if it is already empty.
        public func removed(_ name: String) {
            guard ScratchDefaults.refusal(name) == nil else { return }
            removeIfEmpty(name)
            try? FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: ledger.appendingPathComponent(name).path, contents: nil)
        }

        /// Removes the files of noted names that are still empty and old enough, and their notes. A
        /// name whose domain holds keys again (a test that removes before it writes) is un-noted
        /// and its file kept. Returns the names whose file was removed.
        @discardableResult
        public func sweep(now: Date = Date()) -> [String] {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: ledger.path) else { return [] }
            var swept: [String] = []
            for name in names.sorted() {
                let note = ledger.appendingPathComponent(name)
                guard ScratchDefaults.refusal(name) == nil else {
                    try? fm.removeItem(at: note)
                    continue
                }
                guard isOld(note, now: now) else { continue }
                let file = preferencesFile(name)
                if fm.fileExists(atPath: file.path) {
                    guard isOld(file, now: now) else { continue }
                    if removeIfEmpty(name) { swept.append(name) }
                }
                try? fm.removeItem(at: note)
            }
            return swept
        }

        func preferencesFile(_ name: String) -> URL {
            preferences.appendingPathComponent(name + ".plist")
        }

        /// Removes the domain's file when it holds an empty dictionary; true when it did. A name the
        /// rules refuse is never deleted, whoever asks.
        @discardableResult
        func removeIfEmpty(_ name: String) -> Bool {
            guard ScratchDefaults.refusal(name) == nil else { return false }
            let file = preferencesFile(name)
            guard let data = try? Data(contentsOf: file),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist.isEmpty else { return false }
            return (try? FileManager.default.removeItem(at: file)) != nil
        }

        private func isOld(_ url: URL, now: Date) -> Bool {
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return true }
            return now.timeIntervalSince(modified) >= minimumAge
        }
    }
}
