import Foundation

/// Where the shell keeps its own files: the sidebar, history, favicons,
/// easels, captures, its logs and the Chromium user data dir. By default
/// `~/Library/Application Support/ReArc`. `REARC_DATA_DIR` moves all of it,
/// so a manual test launch (`open --env REARC_DATA_DIR=… ReArc.app`) never
/// reads or writes the user's data. Chromium's `--user-data-dir` alone moves
/// only the engine's profile directories (perf-6).
///
/// A launch that is not the person's own and names no `REARC_DATA_DIR` (the
/// self-test, a launch probe, the bench, any launch given an engine folder
/// with `--user-data-dir`, a test process) gets a new folder of its own in
/// the temporary directory, for as long as it runs (security QD-01). Until 2026-12-04 such a launch
/// resolved to the person's folder, and whatever the run did not redirect
/// file by file went there: the release self-test appended its debugger
/// sessions to the person's `debugger.log`, and read that file back. Every
/// path the shell writes or reads derives from `root`, so the one rule here
/// covers them all.
///
/// A shipped bundle ignores `REARC_DATA_DIR` (RC-0.1.0-602 T-04): once the
/// person grants ReArc Full Disk Access, any process could otherwise start
/// it on a folder that process prepared and borrow the grant. It always runs
/// on the person's own folder, whatever its arguments say.
public enum ShellDataLocation {
    public static let environmentKey = "REARC_DATA_DIR"

    /// The launch arguments of a run that is not the person's own. The one
    /// definition: `EngineLaunchOptions` and `ChromiumLaunchArguments` name
    /// their flags from here, so the modes and the data rule cannot part.
    public static let selfTestFlag = "--rearc-selftest"
    public static let launchProbeFlagPrefix = "--rearc-launch-probe="
    public static let benchFlag = "--rearc-bench"
    public static let userDataDirFlag = "--user-data-dir"

    /// Why a launch keeps its files in a folder of its own.
    public enum Throwaway: String, Equatable, Sendable {
        /// `--rearc-selftest`, and the self-test's cold launches (`--rearc-selftest-…`).
        case selfTest = "the self-test"
        case launchProbe = "a launch probe"
        case bench = "the bench"
        /// `--user-data-dir`: an engine folder that is not the person's.
        case engineFolder = "a launch on another engine folder"
        /// XCTest: a test never reads or writes the person's folder.
        case testProcess = "a test process"
    }

    /// Whose data a launch runs on.
    public enum Place: Equatable, Sendable {
        /// The person's own folder.
        case person
        /// The folder `REARC_DATA_DIR` names.
        case given(String)
        /// A new folder made for this launch alone.
        case throwaway(Throwaway)
        /// A verify copy (`BundleIdentity.verifyIdentifier`) started with no mode and no
        /// `REARC_DATA_DIR`: its own default folder, never the person's
        /// (`defaultRoot(bundleIdentifier:)`). Not the person's own run.
        case verifyCopy
    }

    /// This process's.
    public static let place: Place = place(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)

    /// The data root for this process. A throwaway one is made on first use
    /// and removed when the process ends.
    public static let root: URL = {
        switch place {
        case .person, .verifyCopy: return defaultRoot
        case .given(let dir): return URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL
        case .throwaway:
            let made = makeThrowawayRoot(sweeps: .behind)
            removeAtExit(made)
            return made
        }
    }()

    /// Whether the root is somewhere other than the user's data: `REARC_DATA_DIR`
    /// moved it, or the launch is not the person's own. Always so in a verify
    /// copy, whose default folder is its own: it is never the person's own run
    /// (no iCloud, no look at their sidebar's backups).
    public static let isOverridden: Bool = place != .person

    /// The data root of this copy when the environment names none: the person's own for the
    /// product, a folder of its own for a verify copy.
    public static var defaultRoot: URL { defaultRoot(bundleIdentifier: Bundle.main.bundleIdentifier) }

    /// The person's own data root, `~/Library/Application Support/ReArc`, whatever copy runs
    /// and whatever the environment says.
    public static var personRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReArc", isDirectory: true)
    }

    /// A verify copy (`BundleIdentity.verifyIdentifier`) runs on Chromium's mock keychain, so
    /// it must never open the person's profile: it could not read their cookies and saved
    /// passwords, and what it wrote there the person's Darni could not read back. Started
    /// without a data folder (a double click, a reopen from System Settings) it uses
    /// `~/Library/Application Support/com.rearc.browser.verify`, which
    /// `scripts/release/verify-bundle.sh cleanup` removes.
    public static func defaultRoot(bundleIdentifier: String?, applicationSupport: URL? = nil) -> URL {
        let support = applicationSupport ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if BundleIdentity.isVerifyCopy(bundleIdentifier: bundleIdentifier) {
            return support.appendingPathComponent(BundleIdentity.verifyIdentifier, isDirectory: true)
        }
        return support.appendingPathComponent("ReArc", isDirectory: true)
    }

    /// The same folder, or one inside the other, links followed first: a data folder that
    /// overlaps a protected one is refused (`VerifyCopyData`, `ReleaseVerificationDataDir`).
    public static func overlaps(_ a: URL, _ b: URL) -> Bool {
        let x = a.standardizedFileURL.resolvingSymlinksInPath().path, y = b.standardizedFileURL.resolvingSymlinksInPath().path
        func inside(_ inner: String, _ outer: String) -> Bool { inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/") }
        return inside(x, y) || inside(y, x)
    }

    /// The root `REARC_DATA_DIR` gives, else the person's. Arguments are not
    /// looked at: `place` decides for a launch.
    public static func root(environment: [String: String], honoursOverride: Bool = !ShippedBuild.current) -> URL {
        if let dir = override(in: environment, honoursOverride: honoursOverride) { return URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL }
        return defaultRoot
    }

    /// Whose data a launch with these arguments and this environment runs on.
    /// `REARC_DATA_DIR` first; then a launch that is not the person's own gets
    /// a folder of its own; only what is left is the person's. A shipped
    /// bundle (`honoursOverride` false) is always the person's: it has no
    /// self-test, probe or bench, and refuses `--user-data-dir` at launch.
    ///
    /// A verify copy is never the person's, whatever else is said: with no
    /// `REARC_DATA_DIR` and no mode it is `.verifyCopy`, on its own default
    /// folder. (It refuses to start without its verification key, so
    /// `honoursOverride` is true in every verify copy that runs.)
    public static func place(arguments: [String], environment: [String: String],
                             honoursOverride: Bool = !ShippedBuild.current,
                             testProcess: Bool = ShellFileLog.isTestProcess,
                             verifyCopy: Bool = BundleIdentity.isVerifyCopy) -> Place {
        guard honoursOverride else { return verifyCopy ? .verifyCopy : .person }
        if let dir = override(in: environment, honoursOverride: true) { return .given(dir) }
        if let why = throwaway(arguments: arguments) { return .throwaway(why) }
        if verifyCopy { return .verifyCopy }
        return testProcess ? .throwaway(.testProcess) : .person
    }

    /// This copy's own engine folder when nothing names another: `Chromium` in its default
    /// data root (the person's for the product, a verify copy's own for a verify copy).
    public static var defaultEngineFolder: URL { defaultRoot.appendingPathComponent("Chromium", isDirectory: true) }

    /// Why a launch with these arguments is not the person's own, or nil.
    /// The program's own path (the first element) is never read as a flag.
    /// `--user-data-dir` naming the copy's own default engine folder says
    /// nothing: that is where a launch without it runs.
    public static func throwaway(arguments: [String], ownEngineFolder: URL = defaultEngineFolder) -> Throwaway? {
        var found: Throwaway?
        for argument in arguments.dropFirst() {
            let why: Throwaway
            if argument.hasPrefix(selfTestFlag) {
                why = .selfTest
            } else if argument.hasPrefix(launchProbeFlagPrefix) {
                why = .launchProbe
            } else if argument == benchFlag || argument.hasPrefix(benchFlag + "=") {
                why = .bench
            } else if argument == userDataDirFlag {
                why = .engineFolder
            } else if argument.hasPrefix(userDataDirFlag + "=") {
                let given = (String(argument.dropFirst(userDataDirFlag.count + 1)) as NSString).expandingTildeInPath
                if URL(fileURLWithPath: given, isDirectory: true).standardizedFileURL.path == ownEngineFolder.standardizedFileURL.path { continue }
                why = .engineFolder
            } else {
                continue
            }
            // A mode says more than the folder it was given.
            if found == nil || found == .engineFolder { found = why }
        }
        return found
    }

    /// `darni-data-<pid>-<random>` in the temporary directory, the person's
    /// alone. Never a name another run could have left: a file found there
    /// is this launch's. Roots older than a day that an ended run left behind
    /// are removed as well (`sweepStaleThrowawayRoots`): `sweeps` says when.
    /// A launch does it behind its own start, since listing a full temporary
    /// directory takes seconds and the bench times the launch.
    static func makeThrowawayRoot(in parent: URL = FileManager.default.temporaryDirectory,
                                  pid: Int32 = ProcessInfo.processInfo.processIdentifier, sweeps: Sweep = .now) -> URL {
        switch sweeps {
        case .now: sweepStaleThrowawayRoots(in: parent)
        case .behind: DispatchQueue.global(qos: .utility).async { sweepStaleThrowawayRoots(in: parent) }
        }
        let url = parent.appendingPathComponent("\(throwawayPrefix)\(pid)-\(UUID().uuidString.prefix(8))", isDirectory: true).standardizedFileURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    enum Sweep { case now, behind }

    static let throwawayPrefix = "darni-data-"
    /// A root left by a run that did not end by itself is removed after this long.
    static let throwawayLifetime: TimeInterval = 24 * 60 * 60

    /// The process number in a throwaway root's name, or nil for any other name.
    /// Only exactly `darni-data-<digits>-<8 hex digits>` is one: nothing else is ever removed.
    static func throwawayOwner(ofName name: String) -> Int32? {
        guard name.hasPrefix(throwawayPrefix) else { return nil }
        let parts = name.dropFirst(throwawayPrefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].allSatisfy(\.isASCII), parts[0].allSatisfy(\.isNumber),
              parts[1].count == 8, parts[1].allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return Int32(parts[0])
    }

    /// Removes the throwaway roots in `parent` that are this user's own real folders, were last
    /// changed more than a day ago and belong to no running process. Returns the names removed.
    @discardableResult
    static func sweepStaleThrowawayRoots(in parent: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
                                         isRunning: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return [] }
        var removed: [String] = []
        for name in names.filter({ $0.hasPrefix(throwawayPrefix) }).sorted() {
            guard let owner = throwawayOwner(ofName: name), !isRunning(owner) else { continue }
            let path = parent.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
                  now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec) > throwawayLifetime else { continue }
            if (try? FileManager.default.removeItem(atPath: path)) != nil { removed.append(name) }
        }
        return removed
    }

    /// Removes a throwaway root: a real folder of this user's with a throwaway root's name.
    /// False, and nothing removed, for anything else.
    @discardableResult
    static func removeThrowawayRoot(_ url: URL) -> Bool {
        var info = stat()
        guard throwawayOwner(ofName: url.lastPathComponent) != nil, lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return false }
        return (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// The root this process made for itself, to remove when it ends.
    nonisolated(unsafe) private static var ownThrowawayRoot: URL?

    /// The launch's own folder goes with the launch: its sidebar, history and logs are a
    /// run's leftovers (security QD-01). A run that is killed leaves it for the sweep.
    private static func removeAtExit(_ url: URL) {
        ownThrowawayRoot = url
        atexit { if let url = ShellDataLocation.ownThrowawayRoot { ShellDataLocation.removeThrowawayRoot(url) } }
    }

    private static func override(in environment: [String: String], honoursOverride: Bool = !ShippedBuild.current) -> String? {
        guard honoursOverride, let dir = environment[environmentKey], !dir.isEmpty else { return nil }
        return (dir as NSString).expandingTildeInPath
    }
}

/// A release bundle as people get it (RC-0.1.0-602 T-04, F-03). Its signed
/// Info.plist has `ReArcRelease` and not `ReArcReleaseVerification`, the key
/// `scripts/release.sh` signs into the bundle it verifies and removes, then
/// signs again, before notarizing. A shipped bundle takes no data folder,
/// engine profile folder, self-test or launch probe from its environment or
/// arguments: changing the key breaks the signature the person's Full Disk
/// Access grant is bound to.
public enum ShippedBuild {
    public static let releaseKey = "ReArcRelease"
    public static let verificationKey = "ReArcReleaseVerification"

    /// This process's bundle.
    public static let current: Bool = isShipped(infoDictionary: Bundle.main.infoDictionary)

    public static func isRelease(infoDictionary: [String: Any]?) -> Bool {
        infoDictionary?[releaseKey] as? Bool == true
    }

    /// A release bundle still being verified by `scripts/release.sh`.
    public static func isVerificationBundle(infoDictionary: [String: Any]?) -> Bool {
        isRelease(infoDictionary: infoDictionary) && infoDictionary?[verificationKey] as? Bool == true
    }

    public static func isShipped(infoDictionary: [String: Any]?) -> Bool {
        isRelease(infoDictionary: infoDictionary) && !isVerificationBundle(infoDictionary: infoDictionary)
    }

    /// Why a shipped bundle will not start: it was given a data folder or an
    /// engine profile folder. Refusing, rather than quietly using the
    /// person's own folder, also keeps a test launch with a throwaway
    /// `REARC_DATA_DIR` from ever opening their real data.
    public static func launchRefusal(arguments: [String], environment: [String: String], shipped: Bool = current) -> String? {
        guard shipped else { return nil }
        if let dir = environment[ShellDataLocation.environmentKey], !dir.isEmpty {
            return "a shipped ReArc ignores \(ShellDataLocation.environmentKey) and does not start with it; "
                + "use a bundle built with scripts/release.sh --qa (never distributed) for test launches"
        }
        if arguments.dropFirst().contains(where: { $0 == ShellDataLocation.userDataDirFlag || $0.hasPrefix(ShellDataLocation.userDataDirFlag + "=") }) {
            return "a shipped ReArc takes no --user-data-dir; use a bundle built with scripts/release.sh --qa for test launches"
        }
        return nil
    }
}

/// What a verify copy refuses at launch (security/PRE-verify-bundle-identifier.md, 2): the
/// person's own data folder, named through `REARC_DATA_DIR` or `--user-data-dir`. It runs on
/// the mock keychain, and that folder's cookies and passwords are under the real key.
///
/// And the verify identifier itself on a bundle that is not in release verification mode
/// (`ShippedBuild.verificationKey` in its signed Info.plist): `verify-bundle.sh` stamps only
/// bundles that have the key, and the release gates refuse the key in what ships, so such a
/// bundle was made some other way. It gets no mock keychain and must not ask the person for
/// their real item, so it does not start (security/MERGE-verify-bundle-id.md, hardening).
public enum VerifyCopyData {
    public static let verificationModeRefusal = "a bundle with the identifier \(BundleIdentity.verifyIdentifier) starts only in release "
        + "verification mode (\(ShippedBuild.verificationKey) in its signed Info.plist); this one has no such key and does not start"

    /// The signed Info.plist carries the verification key.
    public static func isInVerificationMode(infoDictionary: [String: Any]?) -> Bool {
        infoDictionary?[ShippedBuild.verificationKey] as? Bool == true
    }

    public static func launchRefusal(arguments: [String], environment: [String: String],
                                     isVerifyCopy: Bool = BundleIdentity.isVerifyCopy,
                                     inVerificationMode: Bool = VerifyCopyData.isInVerificationMode(infoDictionary: Bundle.main.infoDictionary),
                                     personRoot: URL = ShellDataLocation.personRoot) -> String? {
        guard isVerifyCopy else { return nil }
        guard inVerificationMode else { return verificationModeRefusal }
        var named: [String] = []
        if let dir = environment[ShellDataLocation.environmentKey], !dir.isEmpty { named.append(dir) }
        let flag = ShellDataLocation.userDataDirFlag
        let rest = Array(arguments.dropFirst())
        for (index, argument) in rest.enumerated() {
            if argument.hasPrefix(flag + "=") {
                named.append(String(argument.dropFirst(flag.count + 1)))
            } else if argument == flag, index + 1 < rest.count {
                named.append(rest[index + 1])
            }
        }
        for dir in named where ShellDataLocation.overlaps(URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true), personRoot) {
            return "a verify copy (\(BundleIdentity.verifyIdentifier)) runs on the mock keychain and never opens the person's data folder "
                + "\(personRoot.path); give it a throwaway folder"
        }
        return nil
    }
}
