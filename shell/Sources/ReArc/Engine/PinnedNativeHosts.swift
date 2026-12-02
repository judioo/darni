import Foundation
import Security
import SidebarModel

/// Native messaging hosts Darni writes a manifest for, each behind its own switch (security
/// PRE-openai-native-host.md §7; the 2026-11-15 per-host rule). Each entry is its own decision:
/// adding one needs a PRE, never a data change. 1Password's mirror (`ChromiumNativeMessagingHosts`)
/// is unchanged. Claude Code's host is not here: its PRE is unused (Claude Code reaches Claude in
/// Chrome through Anthropic's bridge).
///
/// | Host | Extension | Signer | Switch |
/// |---|---|---|---|
/// | `com.openai.codexextension` | ChatGPT `hehggadaopoacecdllhhajmbjkdcmajg` | Developer ID, Team 2DC432GLL2, hardened runtime | `ReArcAllowOpenAIHost` |
struct PinnedNativeHost: Equatable, Sendable {
    let hostName: String
    let extensionID: String
    /// The extension's name, for Settings' reasons.
    let extensionName: String
    /// The app that installs the host, for Settings' reasons.
    let appName: String
    /// A code requirement the resolved helper must satisfy, or nil for a host that is a script
    /// (no signature to pin; a Mach-O must still have a valid signature).
    let signerRequirement: String?
    let requiresHardenedRuntime: Bool
    let preferenceKey: String
    let label: String
    let detail: String
    /// Unshipped bundles only: on for this launch without the shared defaults key.
    let qaOverrideEnvironmentKey: String
    /// Unshipped bundles only: a code requirement used instead of `signerRequirement` (the
    /// self-test's ad-hoc fixture host).
    let testRequirementEnvironmentKey: String

    var manifestName: String { hostName + ".json" }
    var origin: String { "chrome-extension://\(extensionID)/" }

    /// OpenAI's host for the ChatGPT extension: the ChatGPT and Codex desktop apps reach the
    /// extension only through it (security PRE-openai-native-host.md).
    static let openAI = PinnedNativeHost(
        hostName: "com.openai.codexextension",
        extensionID: "hehggadaopoacecdllhhajmbjkdcmajg",
        extensionName: "ChatGPT",
        appName: "the ChatGPT app",
        // Apple-anchored, Developer ID CA, Developer ID Application leaf, OpenAI's Team ID. The
        // identifier is not pinned: OpenAI may rename it between plugin versions (PRE §3).
        signerRequirement: """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "2DC432GLL2"
        """,
        requiresHardenedRuntime: true,
        preferenceKey: "ReArcAllowOpenAIHost",
        label: "Allow the ChatGPT app to use the ChatGPT extension",
        detail: "Lets the ChatGPT and Codex apps on this Mac read and act on your pages through the ChatGPT extension, "
            + "and read your history and bookmarks, in every profile where it is installed, including sites you are "
            + "signed in to. What they read goes to OpenAI with your ChatGPT account.",
        qaOverrideEnvironmentKey: "REARC_QA_OPENAI_HOST",
        testRequirementEnvironmentKey: "REARC_QA_OPENAI_HOST_REQUIREMENT"
    )

    /// The table. Every entry here is a security decision (PRE-openai-native-host.md §7).
    static let all: [PinnedNativeHost] = [.openAI]

    static func entry(forManifest name: String) -> PinnedNativeHost? {
        all.first { $0.manifestName == name }
    }

    func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preferenceKey) == nil ? false : defaults.bool(forKey: preferenceKey)
    }

    /// The QA override: honoured only by an unshipped bundle, decided from the signed Info.plist.
    func qaOverride(environment: [String: String] = ProcessInfo.processInfo.environment,
                    infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        !ShippedBuild.isShipped(infoDictionary: infoDictionary) && environment[qaOverrideEnvironmentKey] == "1"
    }

    /// The requirement the helper must meet: the pinned one, unless an unshipped bundle is given a
    /// test requirement (the environment's, or `testRequirement` from the self-test). A shipped
    /// bundle always uses the pinned one.
    func requirement(testRequirement: String? = nil,
                     environment: [String: String] = ProcessInfo.processInfo.environment,
                     infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        guard !ShippedBuild.isShipped(infoDictionary: infoDictionary) else { return signerRequirement }
        if let testRequirement, !testRequirement.isEmpty { return testRequirement }
        if let fromEnvironment = environment[testRequirementEnvironmentKey], !fromEnvironment.isEmpty { return fromEnvironment }
        return signerRequirement
    }
}

enum PinnedNativeHosts {
    /// The engine's extension events that tell of an extension loaded (1 added: installed, turned
    /// on, updated) or unloaded (2 removed: turned off, removed) in a profile. A change of an
    /// icon or a badge (0) and a popup's size (3) say nothing of whether it is installed.
    static func extensionEventChangesInstall(kind: UInt32) -> Bool { kind == 1 || kind == 2 }

    static let maximumManifestSize = ChromiumNativeMessagingHosts.maximumManifestSize
    /// Never a helper here, raw or resolved.
    static let forbiddenPlaces = ["/tmp", "/private", "/Volumes"]

    /// Why Darni does not write the manifest. `message(for:)` is what Settings shows.
    enum Refusal: Error, Equatable {
        case notFromWebStore
        case noSourceManifest
        case sourceIsSymlink
        case sourceNotRegularFile
        case sourceNotOwned
        case sourceWritableByOthers
        case sourceTooLarge
        case sourceNotJSON
        case wrongName
        case notStdio
        case originMissing
        case pathNotAbsolute
        case pathUnresolved
        case pathOutsideHome
        case pathInForbiddenPlace
        case helperNotRegularFile
        case helperNotExecutable
        case helperNotOwned
        case helperWritableByOthers
        case folderNotOwned(String)
        case folderWritableByOthers(String)
        case notMachO
        case badSignature
        case wrongSigner
        case noHardenedRuntime
        case foreignManifest

        func message(for host: PinnedNativeHost) -> String {
            switch self {
            case .notFromWebStore: return "\(host.extensionName) isn’t installed from the Chrome Web Store in any profile."
            case .noSourceManifest: return "\(host.appName.prefix(1).uppercased() + host.appName.dropFirst()) isn’t set up to connect to Chrome on this Mac."
            case .sourceIsSymlink, .sourceNotRegularFile, .sourceNotOwned, .sourceWritableByOthers, .sourceTooLarge,
                 .sourceNotJSON, .wrongName, .notStdio, .originMissing:
                return "The connection file of \(host.appName) isn’t one Darni can trust."
            case .pathNotAbsolute, .pathUnresolved, .pathOutsideHome, .pathInForbiddenPlace, .helperNotRegularFile,
                 .helperNotExecutable, .helperNotOwned, .helperWritableByOthers, .folderNotOwned, .folderWritableByOthers:
                return "The helper of \(host.appName) isn’t in a place on this Mac that only you can change."
            case .notMachO, .badSignature, .wrongSigner, .noHardenedRuntime:
                return "The helper of \(host.appName) isn’t signed by its maker as Darni expects."
            case .foreignManifest: return "Another app put a connection file for \(host.appName) in Darni’s folder."
            }
        }
    }

    /// What was checked about the helper's signature, logged when the copy is written.
    struct Signer: Equatable, Sendable {
        var identifier: String
        var version: String
    }

    /// The manifest Darni writes, with what it names.
    struct Written: Equatable {
        var data: Data
        var helper: String
        /// The path as the source wrote it (with `latest`): its symlinks' folders are watched.
        var rawPath: String
        var signer: Signer?
    }

    enum Status: Equatable {
        case off
        case on(helper: String)
        case unavailable(Refusal)
    }

    /// What Darni needs to know about a file, so the tests can stand in for the owner (root
    /// folders, other users) where they cannot make one.
    struct FileFacts {
        struct Info: Equatable {
            var isSymlink: Bool
            var isRegularFile: Bool
            var isDirectory: Bool
            var owner: uid_t
            var mode: mode_t
            var size: Int
        }

        var info: (String) -> Info?
        var resolve: (String) -> String?
        var isExecutable: (String) -> Bool
        var isMachO: (String) -> Bool
        /// The signature checked against a requirement (nil: validity only).
        var signature: (_ path: String, _ requirement: String?, _ hardenedRuntime: Bool) -> Result<Signer, Refusal>
        var user: uid_t

        static let live = FileFacts(
            info: { path in
                var s = stat()
                guard lstat(path, &s) == 0 else { return nil }
                let kind = s.st_mode & S_IFMT
                return Info(isSymlink: kind == S_IFLNK, isRegularFile: kind == S_IFREG, isDirectory: kind == S_IFDIR,
                            owner: s.st_uid, mode: s.st_mode & 0o7777, size: Int(s.st_size))
            },
            resolve: { path in
                guard let resolved = realpath(path, nil) else { return nil }
                defer { free(resolved) }
                return String(cString: resolved)
            },
            isExecutable: { access($0, X_OK) == 0 },
            isMachO: { path in
                guard let handle = FileHandle(forReadingAtPath: path) else { return false }
                defer { try? handle.close() }
                let magic = (try? handle.read(upToCount: 4)) ?? Data()
                return [[0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf], [0xfe, 0xed, 0xfa, 0xce],
                        [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca]].contains(Array(magic))
            },
            signature: { path, requirement, hardenedRuntime in liveSignature(path, requirement: requirement, hardenedRuntime: hardenedRuntime) },
            user: getuid()
        )
    }

    /// `SecStaticCodeCheckValidity` with strict validation, every architecture and nested code,
    /// against `requirement`; then the hardened runtime flag when asked (PRE §3).
    static func liveSignature(_ path: String, requirement: String?, hardenedRuntime: Bool) -> Result<Signer, Refusal> {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return .failure(.badSignature)
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckAllArchitectures)
                                         | UInt32(kSecCSCheckNestedCode))
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return .failure(.badSignature) }
        if let requirement {
            var compiled: SecRequirement?
            guard SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess, let compiled else {
                return .failure(.wrongSigner)
            }
            guard SecStaticCodeCheckValidity(code, flags, compiled) == errSecSuccess else { return .failure(.wrongSigner) }
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else { return .failure(.badSignature) }
        if hardenedRuntime {
            let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            guard codeFlags & SecCodeSignatureFlags.runtime.rawValue != 0 else { return .failure(.noHardenedRuntime) }
        }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String ?? "?"
        let plist = info[kSecCodeInfoPList as String] as? [String: Any]
        let version = plist?["CFBundleShortVersionString"] as? String ?? plist?["CFBundleVersion"] as? String
            ?? versionFolder(of: path) ?? "?"
        return .success(Signer(identifier: identifier, version: version))
    }

    /// A plugin folder named like a version (`1.2.3`) on the helper's path: the version to log
    /// when the binary carries none.
    static func versionFolder(of path: String) -> String? {
        path.split(separator: "/").reversed().map(String.init).first { component in
            component.first?.isNumber == true && component.contains(".")
                && component.allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }
        }
    }

    private static func writableByOthers(_ mode: mode_t) -> Bool { mode & 0o022 != 0 }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The manifest Darni writes for `host` from the source manifest at `sourcePath`, or why not (PRE §2, §3).
    static func manifest(for host: PinnedNativeHost, fromSourceAt sourcePath: String, home: String, requirement: String?,
                         facts: FileFacts = .live, forbidden: [String] = forbiddenPlaces) -> Result<Written, Refusal> {
        guard let source = facts.info(sourcePath) else { return .failure(.noSourceManifest) }
        if source.isSymlink { return .failure(.sourceIsSymlink) }
        guard source.isRegularFile else { return .failure(.sourceNotRegularFile) }
        guard source.owner == facts.user else { return .failure(.sourceNotOwned) }
        guard !writableByOthers(source.mode) else { return .failure(.sourceWritableByOthers) }
        guard source.size <= maximumManifestSize else { return .failure(.sourceTooLarge) }
        guard let data = FileManager.default.contents(atPath: sourcePath), data.count <= maximumManifestSize,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.sourceNotJSON) }
        guard json["name"] as? String == host.hostName,
              (sourcePath as NSString).lastPathComponent == host.manifestName else { return .failure(.wrongName) }
        guard json["type"] as? String == "stdio" else { return .failure(.notStdio) }
        // Only the pinned Chrome extension; the Edge ID and anything else are dropped (PRE §2).
        guard (json["allowed_origins"] as? [String])?.contains(host.origin) == true else { return .failure(.originMissing) }
        let raw = json["path"] as? String
        switch helperPath(raw, home: home, facts: facts, forbidden: forbidden) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let helper):
            var signer: Signer?
            if host.signerRequirement != nil || requirement != nil {
                // A pinned signer means a signed binary: a script cannot carry it.
                guard facts.isMachO(helper) else { return .failure(.notMachO) }
                switch facts.signature(helper, requirement, host.requiresHardenedRuntime) {
                case .failure(let refusal): return .failure(refusal)
                case .success(let checked): signer = checked
                }
            } else if facts.isMachO(helper), case .failure = facts.signature(helper, nil, false) {
                return .failure(.badSignature)
            }
            let written: [String: Any] = ["name": host.hostName, "description": host.appName, "path": helper,
                                          "type": "stdio", "allowed_origins": [host.origin]]
            guard let out = try? JSONSerialization.data(withJSONObject: written, options: [.sortedKeys, .prettyPrinted]) else {
                return .failure(.sourceNotJSON)
            }
            return .success(Written(data: out, helper: helper, rawPath: raw ?? helper, signer: signer))
        }
    }

    /// The helper's resolved path: absolute, under the home folder, nowhere forbidden, a regular
    /// executable file the person owns and only they can change, in folders only they (or root)
    /// can change, up to the home folder.
    static func helperPath(_ path: String?, home: String, facts: FileFacts = .live,
                           forbidden: [String] = forbiddenPlaces) -> Result<String, Refusal> {
        guard let path, path.hasPrefix("/") else { return .failure(.pathNotAbsolute) }
        if forbidden.contains(where: { isInside(path, $0) }) { return .failure(.pathInForbiddenPlace) }
        guard let resolved = facts.resolve(path), let homeResolved = facts.resolve(home) else { return .failure(.pathUnresolved) }
        if forbidden.contains(where: { isInside(resolved, $0) }) { return .failure(.pathInForbiddenPlace) }
        guard resolved != homeResolved, isInside(resolved, homeResolved) else { return .failure(.pathOutsideHome) }
        guard let helper = facts.info(resolved), helper.isRegularFile, !helper.isSymlink else { return .failure(.helperNotRegularFile) }
        guard facts.isExecutable(resolved) else { return .failure(.helperNotExecutable) }
        guard helper.owner == facts.user else { return .failure(.helperNotOwned) }
        guard !writableByOthers(helper.mode) else { return .failure(.helperWritableByOthers) }
        var folder = (resolved as NSString).deletingLastPathComponent
        while true {
            guard let info = facts.info(folder), info.isDirectory, !info.isSymlink else { return .failure(.pathUnresolved) }
            guard info.owner == facts.user || info.owner == 0 else { return .failure(.folderNotOwned(folder)) }
            guard !writableByOthers(info.mode) else { return .failure(.folderWritableByOthers(folder)) }
            if folder == homeResolved { break }
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent != folder else { return .failure(.pathOutsideHome) }
            folder = parent
        }
        return .success(resolved)
    }

    /// The first source (Arc's folder, then Chrome's) whose manifest passes, or the first refusal.
    static func manifest(for host: PinnedNativeHost, sources: [URL] = ChromiumNativeMessagingHosts.sourceDirectories,
                         home: String = NSHomeDirectory(), requirement: String?, facts: FileFacts = .live,
                         forbidden: [String] = forbiddenPlaces) -> Result<Written, Refusal> {
        var first: Refusal?
        for source in sources {
            switch manifest(for: host, fromSourceAt: source.appendingPathComponent(host.manifestName).path, home: home,
                            requirement: requirement, facts: facts, forbidden: forbidden) {
            case .success(let written): return .success(written)
            case .failure(let refusal): if first == nil || first == .noSourceManifest { first = refusal }
            }
        }
        return .failure(first ?? .noSourceManifest)
    }

    /// The folders holding a symlink on `rawPath` (the plugin's `latest`): when one changes, a new
    /// version has moved in, and the helper is checked again (PRE §3).
    static func symlinkFolders(of rawPath: String, facts: FileFacts = .live) -> [String] {
        var folders: [String] = []
        var prefix = ""
        for component in rawPath.split(separator: "/") {
            let parent = prefix.isEmpty ? "/" : prefix
            prefix += "/" + component
            if facts.info(prefix)?.isSymlink == true { folders.append(parent) }
        }
        return folders
    }

    // MARK: - The extension's install source

    /// The host's extension, installed from the Web Store (an internal, store install), in some
    /// profile of `userDataDir`. Unpacked, external or policy copies with the same ID do not count.
    static func isInstalledFromWebStore(_ host: PinnedNativeHost, userDataDir: URL) -> Bool {
        let profiles = (try? FileManager.default.contentsOfDirectory(at: userDataDir, includingPropertiesForKeys: nil)) ?? []
        return profiles.contains { profile in
            ["Secure Preferences", "Preferences"].contains { name in
                guard let data = try? Data(contentsOf: profile.appendingPathComponent(name)),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return isWebStoreEntry(json, extensionID: host.extensionID)
            }
        }
    }

    /// Chromium's `extensions.settings.<id>`: `from_webstore` true and location 1 (INTERNAL, the
    /// store installer's), not disabled.
    static func isWebStoreEntry(_ preferences: [String: Any], extensionID: String) -> Bool {
        guard let settings = (preferences["extensions"] as? [String: Any])?["settings"] as? [String: Any],
              let entry = settings[extensionID] as? [String: Any] else { return false }
        return entry["from_webstore"] as? Bool == true && entry["location"] as? Int == 1
            && ExtensionInventoryReader.isEnabled(entry)
    }

    // MARK: - Darni's copy

    /// Writes or removes Darni's manifest for `host` in `userDataDir` and records it in the
    /// ledger the 1Password mirror keeps (which leaves pinned names to this). A manifest with
    /// this name that Darni did not write is never touched.
    @discardableResult
    static func apply(_ host: PinnedNativeHost, enabled: Bool, userDataDir: URL, installedFromWebStore: Bool,
                      manifest: () -> Result<Written, Refusal>, written: (Written) -> Void = { _ in }) -> Status {
        let fm = FileManager.default
        let target = userDataDir.appendingPathComponent(ChromiumNativeMessagingHosts.directoryName, isDirectory: true)
        let file = target.appendingPathComponent(host.manifestName)
        let ledgerURL = target.appendingPathComponent(ChromiumNativeMessagingHosts.ledgerName)
        var ledger = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: ledgerURL))) ?? []
        let ours = ledger.contains(host.manifestName)
        let present = fm.fileExists(atPath: file.path)
        func saveLedger() {
            guard fm.fileExists(atPath: target.path) else { return }
            try? JSONEncoder().encode(Array(Set(ledger)).sorted()).write(to: ledgerURL, options: .atomic)
        }
        func remove() {
            if ours { try? fm.removeItem(at: file) }
            ledger.removeAll { $0 == host.manifestName }
            saveLedger()
        }
        guard enabled else { remove(); return .off }
        if present && !ours { return .unavailable(.foreignManifest) }
        guard installedFromWebStore else { remove(); return .unavailable(.notFromWebStore) }
        switch manifest() {
        case .failure(let refusal):
            remove()
            return .unavailable(refusal)
        case .success(let made):
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            let same = (try? Data(contentsOf: file)) == made.data
            guard same || (try? made.data.write(to: file, options: .atomic)) != nil else {
                remove()
                return .unavailable(.foreignManifest)
            }
            if !ledger.contains(host.manifestName) { ledger.append(host.manifestName) }
            saveLedger()
            if !same { written(made) }
            return .on(helper: made.helper)
        }
    }
}

/// One pinned host's switch for this run: launch, Settings, a change in the source folders, a
/// new plugin version and a change of the host's extension (installed, turned on or off, removed)
/// each check again. Main thread only.
final class PinnedNativeHostController {
    enum Mode: Equatable {
        /// The person's switch in Settings (an ordinary launch on their own data).
        case preference
        /// The host's QA variable on an unshipped bundle: on for this launch, the defaults untouched.
        case qaOverride
    }

    let host: PinnedNativeHost
    let userDataDir: URL
    let mode: Mode
    private let defaults: UserDefaults
    private let sources: [URL]
    private let requirement: String?
    /// The person's home folder, which must hold the helper, and the places that never may: the
    /// real ones, but in a test and in the self-test's fixture.
    private let home: String
    private let forbidden: [String]
    private let facts: PinnedNativeHosts.FileFacts
    private(set) var status: PinnedNativeHosts.Status = .off
    /// The Web Store answer of the last check: an extension event checks again only when it changed.
    private var lastInstalledFromWebStore: Bool?
    /// A later extension event replaces the checks an earlier one still has waiting.
    private var extensionCheckRound = 0
    /// Extension events taken for this host's extension, for the self-test.
    private(set) var extensionChanges = 0
    /// Runs a check after a wait; tests and the self-test do not wait.
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, check in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: check)
    }
    /// Settings redraws from this.
    var onChange: ((PinnedNativeHosts.Status) -> Void)?
    /// The engine log, when there is one.
    var log: (String) -> Void = { _ in }
    private var sourceWatchers: [DispatchSourceFileSystemObject] = []
    private var versionWatchers: [String: DispatchSourceFileSystemObject] = [:]

    init(host: PinnedNativeHost, userDataDir: URL, mode: Mode, defaults: UserDefaults = .standard,
         sources: [URL] = ChromiumNativeMessagingHosts.sourceDirectories, requirement: String?,
         home: String = NSHomeDirectory(), forbidden: [String] = PinnedNativeHosts.forbiddenPlaces,
         facts: PinnedNativeHosts.FileFacts = .live) {
        self.host = host
        self.userDataDir = userDataDir
        self.mode = mode
        self.defaults = defaults
        self.sources = sources
        self.requirement = requirement
        self.home = home
        self.forbidden = forbidden
        self.facts = facts
    }

    deinit {
        sourceWatchers.forEach { $0.cancel() }
        versionWatchers.values.forEach { $0.cancel() }
    }

    var isOn: Bool { mode == .qaOverride || host.isOn(in: defaults) }

    private func manifest() -> Result<PinnedNativeHosts.Written, PinnedNativeHosts.Refusal> {
        PinnedNativeHosts.manifest(for: host, sources: sources, home: home, requirement: requirement, facts: facts, forbidden: forbidden)
    }

    /// Writes or removes Darni's manifest for the switch as it is now. Every gate is asked
    /// again each time: the switch, the extension's Web Store install, the helper's place and signer.
    func recheck() {
        var rawPath: String?
        let installed = PinnedNativeHosts.isInstalledFromWebStore(host, userDataDir: userDataDir)
        lastInstalledFromWebStore = installed
        let next = PinnedNativeHosts.apply(
            host, enabled: isOn, userDataDir: userDataDir,
            installedFromWebStore: installed,
            manifest: { [weak self] in
                let result = self?.manifest() ?? .failure(.noSourceManifest)
                if case .success(let made) = result { rawPath = made.rawPath }
                return result
            },
            written: { [host, log] made in
                // The identifier is not pinned: logged with the version each time the copy is written (PRE §3).
                let signer = made.signer.map { "signer \($0.identifier) version \($0.version)" } ?? "no signer pinned"
                log("\(host.hostName): manifest written; \(signer)")
            })
        if next != status { log("\(host.hostName): \(Self.describe(next))") }
        status = next
        watchVersion(rawPath: next == .off ? nil : rawPath)
        onChange?(next)
    }

    /// How long after an extension event the Web Store answer is read again. The answer is in the
    /// profile's preferences file, which the engine writes some seconds after the change (its
    /// writer waits up to 10 s): at once for a file already written, then past that wait, then
    /// once more for a busy Mac.
    static let extensionCheckDelays: [TimeInterval] = [0, 3, 12, 30]

    /// The engine loaded or unloaded an extension in some profile (installed, turned on, updated;
    /// turned off, removed). For this host's extension, with the switch on, the checks run again,
    /// so Darni's manifest appears or goes without a relaunch; until 1741 only a launch, Settings
    /// and the source folders did that. Nothing is decided from the event itself: each check reads
    /// the Web Store install from the profiles as a launch does, and `recheck` asks every gate.
    func extensionChanged(_ extensionID: String) {
        guard extensionID == host.extensionID else { return }
        extensionChanges += 1
        guard isOn else { return }
        extensionCheckRound += 1
        let round = extensionCheckRound
        for delay in Self.extensionCheckDelays {
            schedule(delay) { [weak self] in
                guard let self, self.extensionCheckRound == round else { return }
                self.recheckIfTheExtensionChanged()
            }
        }
    }

    /// The helper's signature is not checked again for an answer that did not change.
    private func recheckIfTheExtensionChanged() {
        guard isOn else { return }
        let installed = PinnedNativeHosts.isInstalledFromWebStore(host, userDataDir: userDataDir)
        guard installed != lastInstalledFromWebStore else { return }
        log("\(host.hostName): \(host.extensionName) is \(installed ? "now" : "no longer") installed from the Web Store and on; checking again")
        recheck()
    }

    /// The person's switch. The QA override has no switch to change.
    func setOn(_ on: Bool) {
        guard mode == .preference else { return }
        defaults.set(on, forKey: host.preferenceKey)
        recheck()
    }

    /// Why the switch cannot be turned on now, or nil when it can.
    func unavailableReason() -> PinnedNativeHosts.Refusal? {
        if case .unavailable(let refusal) = status { return refusal }
        guard PinnedNativeHosts.isInstalledFromWebStore(host, userDataDir: userDataDir) else { return .notFromWebStore }
        if case .failure(let refusal) = manifest() { return refusal }
        return nil
    }

    /// Checks again when the app adds, replaces or removes its manifest for Arc or Chrome (files
    /// there are replaced whole, which changes the folder).
    func watchSources(queue: DispatchQueue = .main) {
        for folder in sources {
            if let watcher = Self.watch(folder.path, queue: queue, { [weak self] in self?.recheck() }) {
                sourceWatchers.append(watcher)
            }
        }
    }

    /// Checks again when a new plugin version moves `latest` (a symlink on the helper's path).
    private func watchVersion(rawPath: String?, queue: DispatchQueue = .main) {
        let folders = Set(rawPath.map { PinnedNativeHosts.symlinkFolders(of: $0) } ?? [])
        for (folder, watcher) in versionWatchers where !folders.contains(folder) {
            watcher.cancel()
            versionWatchers[folder] = nil
        }
        for folder in folders where versionWatchers[folder] == nil {
            versionWatchers[folder] = Self.watch(folder, queue: queue, { [weak self] in self?.recheck() })
        }
    }

    private static func watch(_ path: String, queue: DispatchQueue, _ handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    static func describe(_ status: PinnedNativeHosts.Status) -> String {
        switch status {
        case .off: return "off"
        case .on: return "on"
        case .unavailable(let refusal): return "not written (\(refusal))"
        }
    }
}

/// Step 15b's fixture host (security MERGE-openai-native-host.md): built and signed ad hoc by
/// scripts/release/selftest-openai-host.sh outside Darni, before the self-test starts, in the
/// run's own throwaway folder beside the self-test's data folder. Darni compiles and writes no
/// executable, and changes no quarantine attribute. Only an unshipped bundle's self-test reads it.
enum SelfTestOpenAIFixture {
    /// The fixture's home folder (it holds `.codex/plugins/chatgpt/1.0.0/extension-host`).
    static let homeVariable = "REARC_SELFTEST_OPENAI_HOST_HOME"
    static let hostPath = ".codex/plugins/chatgpt/1.0.0/extension-host"

    /// The home folder the launcher named; nil for a shipped bundle, whatever the environment says.
    static func home(environment: [String: String], shipped: Bool) -> String? {
        guard !shipped, let home = environment[homeVariable], !home.isEmpty else { return nil }
        return home
    }

    /// Nil when `host` may be used; else why not. It must be a regular file (not a link), owned by
    /// `owner`, writable by no group or other, without a quarantine attribute, and inside `runFolder`
    /// (the folder that holds this run's data folder), which must not be the temporary or home
    /// folder itself.
    static func problem(host: URL, runFolder: URL, owner: uid_t = getuid(),
                        temporary: URL = FileManager.default.temporaryDirectory,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        func real(_ url: URL) -> String? {
            guard let resolved = realpath(url.path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let run = real(runFolder) else { return "the run's folder \(runFolder.path) does not exist" }
        if run == real(temporary) || run == real(home) || run == "/" {
            return "the run's folder is \(run), not a throwaway folder of its own"
        }
        var status = stat()
        guard lstat(host.path, &status) == 0 else { return "the fixture host \(host.path) does not exist" }
        if (status.st_mode & S_IFMT) == S_IFLNK { return "the fixture host \(host.path) is a symbolic link" }
        guard (status.st_mode & S_IFMT) == S_IFREG else { return "the fixture host \(host.path) is not a regular file" }
        guard status.st_uid == owner else { return "the fixture host is owned by uid \(status.st_uid), not \(owner)" }
        guard status.st_mode & (S_IWGRP | S_IWOTH) == 0 else {
            return "the fixture host is writable by its group or others (mode \(String(status.st_mode & 0o7777, radix: 8)))"
        }
        guard status.st_mode & S_IXUSR != 0 else { return "the fixture host is not executable" }
        guard let path = real(host), path.hasPrefix(run + "/") else { return "the fixture host is not inside the run's folder \(run)" }
        if getxattr(host.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
            return "the fixture host is quarantined; Gatekeeper would ask a person"
        }
        return nil
    }
}
