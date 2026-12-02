import XCTest
import SidebarModel
@testable import ReArc

/// OpenAI's native messaging host behind its own switch (security PRE-openai-native-host.md,
/// unit tests). The signer checks run against real signatures: copies of /bin/ls, as Apple signed
/// it (another team), signed again ad hoc with and without the hardened runtime, and with a byte
/// changed after signing.
final class PinnedNativeHostTests: XCTestCase {
    private let host = PinnedNativeHost.openAI
    private var root: URL!
    private var home: String!
    private let chatGPT = "chrome-extension://hehggadaopoacecdllhhajmbjkdcmajg/"
    /// OpenAI's Edge add-on, which its manifest also lists.
    private let edge = "chrome-extension://odlomjlbamekndcpllcnffbgeohgkmjh/"
    /// The test folder sits under /private/var/folders; the real list is tested on its own.
    private let forbidden = ["/tmp", "/Volumes"]
    private let pluginFolder = ".codex/plugins/chatgpt"

    /// Structure only: the helper passes as a Mach-O with OpenAI's signature.
    private var signedStub: PinnedNativeHosts.FileFacts {
        var facts = PinnedNativeHosts.FileFacts.live
        facts.isMachO = { _ in true }
        facts.signature = { _, _, _ in .success(.init(identifier: "extension-host", version: "1.2.3")) }
        return facts
    }

    override func setUpWithError() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: PinnedNativeHosts.FileFacts.live.resolve(made.path)!, isDirectory: true)
        home = root.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: home + "/" + pluginFolder + "/1.2.3", withIntermediateDirectories: true)
        try chmod(0o755, home, home + "/.codex", home + "/.codex/plugins", home + "/" + pluginFolder, home + "/" + pluginFolder + "/1.2.3")
        try FileManager.default.createSymbolicLink(atPath: home + "/" + pluginFolder + "/latest", withDestinationPath: "1.2.3")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: helpers

    private func chmod(_ mode: mode_t, _ paths: String...) throws {
        for path in paths { XCTAssertEqual(Darwin.chmod(path, mode), 0, path) }
    }

    /// The helper in a version folder: a script unless `binary` is given.
    @discardableResult
    private func helper(version: String = "1.2.3", binary: String? = nil, mode: mode_t = 0o755) throws -> String {
        let folder = home + "/" + pluginFolder + "/" + version
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try chmod(0o755, folder)
        let path = folder + "/extension-host"
        try? FileManager.default.removeItem(atPath: path)
        if let binary {
            // One architecture: a cdhash requirement names one slice's code directory, and the
            // check covers every architecture. The slice keeps its own signature.
            try lipo(["-thin", arm64Slice(binary), binary, "-output", path])
        } else {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: path))
        }
        try chmod(mode, path)
        return path
    }

    private var latestPath: String { home + "/" + pluginFolder + "/latest/extension-host" }

    private func sourceFolder(_ name: String = "chrome") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func source(in folder: URL, name: String? = nil, file: String? = nil, path: String? = nil,
                        type: String = "stdio", origins: [String]? = nil) throws -> String {
        let name = name ?? host.hostName
        let json: [String: Any] = ["name": name, "description": "ChatGPT for Chrome", "path": path ?? latestPath,
                                   "type": type, "allowed_origins": origins ?? [chatGPT, edge]]
        let url = folder.appendingPathComponent(file ?? name + ".json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try chmod(0o644, url.path)
        return url.path
    }

    private func check(_ path: String, facts: PinnedNativeHosts.FileFacts? = nil,
                       requirement: String? = PinnedNativeHost.openAI.signerRequirement) -> Result<PinnedNativeHosts.Written, PinnedNativeHosts.Refusal> {
        PinnedNativeHosts.manifest(for: host, fromSourceAt: path, home: home, requirement: requirement,
                                   facts: facts ?? signedStub, forbidden: forbidden)
    }

    private func refusal(_ result: Result<PinnedNativeHosts.Written, PinnedNativeHosts.Refusal>) -> PinnedNativeHosts.Refusal? {
        if case .failure(let refusal) = result { return refusal }
        return nil
    }

    private func written(_ result: Result<PinnedNativeHosts.Written, PinnedNativeHosts.Refusal>) throws -> [String: Any] {
        guard case .success(let made) = result else { XCTFail("refused: \(result)"); return [:] }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: made.data) as? [String: Any])
    }

    private func dataFolder() throws -> URL { try sourceFolder("data") }
    private func copyExists(_ data: URL) -> Bool {
        FileManager.default.fileExists(atPath: data.appendingPathComponent("NativeMessagingHosts/\(host.manifestName)").path)
    }

    private func apply(_ data: URL, enabled: Bool, store: Bool = true, sources: [URL],
                       facts: PinnedNativeHosts.FileFacts? = nil) -> PinnedNativeHosts.Status {
        let facts = facts ?? signedStub
        return PinnedNativeHosts.apply(host, enabled: enabled, userDataDir: data, installedFromWebStore: store, manifest: { [home, forbidden, host] in
            PinnedNativeHosts.manifest(for: host, sources: sources, home: home!, requirement: host.signerRequirement,
                                       facts: facts, forbidden: forbidden)
        })
    }

    private func arm64Slice(_ binary: String) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        process.arguments = ["-archs", binary]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let archs = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return try XCTUnwrap(archs.first { $0.hasPrefix("arm64") })
    }

    private func lipo(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "lipo \(arguments)")
    }

    /// `codesign` on a copy, as a developer would sign the helper.
    private func codesign(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments + [path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "codesign \(arguments)")
    }

    private func liveSigner(_ path: String, requirement: String?) -> Result<PinnedNativeHosts.Signer, PinnedNativeHosts.Refusal> {
        PinnedNativeHosts.liveSignature(path, requirement: requirement, hardenedRuntime: true)
    }

    private func cdhashRequirement(_ path: String) throws -> String {
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code), errSecSuccess)
        var info: CFDictionary?
        XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(code), SecCSFlags(rawValue: kSecCSSigningInformation), &info), errSecSuccess)
        let hash = try XCTUnwrap((info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data)
        return "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
    }

    // MARK: the manifest Darni writes

    func testAValidSourceGivesDarnisManifestWithTheResolvedPathAndOnlyTheChromeOrigin() throws {
        try helper()
        let out = try written(check(try source(in: try sourceFolder())))
        XCTAssertEqual(out["name"] as? String, "com.openai.codexextension")
        XCTAssertEqual(out["type"] as? String, "stdio")
        XCTAssertEqual(out["allowed_origins"] as? [String], ["chrome-extension://hehggadaopoacecdllhhajmbjkdcmajg/"], "the Edge ID is dropped")
        XCTAssertEqual(out["path"] as? String, home + "/" + pluginFolder + "/1.2.3/extension-host", "latest is resolved")
        XCTAssertEqual(Set(out.keys), ["name", "description", "path", "type", "allowed_origins"])
    }

    func testTheNameIsPinnedNotAPrefix() throws {
        try helper()
        let folder = try sourceFolder()
        XCTAssertEqual(refusal(check(try source(in: folder, name: "com.openai.codexextension2"))), .wrongName)
        XCTAssertEqual(refusal(check(try source(in: folder, name: "com.openai.codex"))), .wrongName)
        XCTAssertEqual(refusal(check(try source(in: folder, file: "com.openai.other.json"))), .wrongName)
        XCTAssertEqual(refusal(check(try source(in: folder, name: "com.openai.x", file: host.manifestName))), .wrongName)
        // The 1Password mirror never takes it, and never removes Darni's copy of it.
        XCTAssertFalse(ChromiumNativeMessagingHosts.isAllowed(host.manifestName))
        XCTAssertEqual(PinnedNativeHost.entry(forManifest: host.manifestName), host)
        XCTAssertNil(PinnedNativeHost.entry(forManifest: "com.anthropic.claude_code_browser_extension.json"), "the unused Claude PRE is not in the table")
    }

    func testWithoutTheChromeOriginNothingIsWritten() throws {
        try helper()
        let folder = try sourceFolder()
        XCTAssertEqual(refusal(check(try source(in: folder, origins: [edge]))), .originMissing)
        XCTAssertEqual(refusal(check(try source(in: folder, origins: []))), .originMissing)
        let data = try dataFolder()
        XCTAssertEqual(apply(data, enabled: true, sources: [folder]), .unavailable(.originMissing))
        XCTAssertFalse(copyExists(data))
    }

    func testTheSourceMustBeStdioJSONOfAtMost64KB() throws {
        try helper()
        let folder = try sourceFolder()
        XCTAssertEqual(refusal(check(try source(in: folder, type: "unix"))), .notStdio)
        let path = folder.appendingPathComponent(host.manifestName).path
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(refusal(check(path)), .sourceNotJSON)
        try Data(repeating: 32, count: 64 * 1024 + 1).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(refusal(check(path)), .sourceTooLarge)
    }

    // MARK: the source file and the path

    func testEveryPathRefusal() throws {
        try helper()
        let folder = try sourceFolder()
        // A symlinked source.
        let real = try source(in: try sourceFolder("real"))
        let link = folder.appendingPathComponent(host.manifestName).path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertEqual(refusal(check(link)), .sourceIsSymlink)
        try FileManager.default.removeItem(atPath: link)
        // A source others can change.
        let writable = try source(in: folder)
        try chmod(0o666, writable)
        XCTAssertEqual(refusal(check(writable)), .sourceWritableByOthers)
        try chmod(0o644, writable)
        // Not absolute, outside home, a forbidden place.
        XCTAssertEqual(refusal(check(try source(in: folder, path: "extension-host"))), .pathNotAbsolute)
        XCTAssertEqual(refusal(check(try source(in: folder, path: "/bin/ls"))), .pathOutsideHome)
        XCTAssertEqual(refusal(check(try source(in: folder, path: "/tmp/extension-host"))), .pathInForbiddenPlace)
        // Not executable, writable by others, in a folder others can change.
        let path = try helper(mode: 0o644)
        XCTAssertEqual(refusal(check(try source(in: folder))), .helperNotExecutable)
        try chmod(0o777, path)
        XCTAssertEqual(refusal(check(try source(in: folder))), .helperWritableByOthers)
        try chmod(0o755, path)
        try chmod(0o777, home + "/" + pluginFolder)
        guard case .folderWritableByOthers? = refusal(check(try source(in: folder))) else { return XCTFail("a writable folder passed") }
        try chmod(0o755, home + "/" + pluginFolder)
        // The real list of forbidden places.
        XCTAssertEqual(PinnedNativeHosts.forbiddenPlaces, ["/tmp", "/private", "/Volumes"])
    }

    // MARK: the signer

    func testASignerOtherThanOpenAIsIsRefused() throws {
        // /bin/ls: Apple-signed, valid, hardened, but not Developer ID and not Team 2DC432GLL2.
        let apple = try helper(binary: "/bin/ls")
        XCTAssertEqual(PinnedNativeHosts.liveSignature(apple, requirement: nil, hardenedRuntime: false).isSuccess, true, "a valid signature")
        XCTAssertEqual(liveSigner(apple, requirement: host.signerRequirement), .failure(.wrongSigner))
        XCTAssertEqual(refusal(check(try source(in: try sourceFolder()), facts: .live)), .wrongSigner)
    }

    func testAnAdHocSignatureFailsThePin() throws {
        let path = try helper(binary: "/bin/ls")
        try codesign(path, ["--force", "--sign", "-", "--options", "runtime"])
        XCTAssertEqual(liveSigner(path, requirement: host.signerRequirement), .failure(.wrongSigner))
        // With a requirement it meets, it passes: the pin is what refuses it.
        let requirement = try cdhashRequirement(path)
        guard case .success(let signer) = liveSigner(path, requirement: requirement) else { return XCTFail("its own cdhash refused it") }
        XCTAssertFalse(signer.identifier.isEmpty)
    }

    func testNoHardenedRuntimeIsRefused() throws {
        let path = try helper(binary: "/bin/ls")
        try codesign(path, ["--force", "--sign", "-"])
        let requirement = try cdhashRequirement(path)
        XCTAssertEqual(liveSigner(path, requirement: requirement), .failure(.noHardenedRuntime))
    }

    func testABrokenSignatureIsRefused() throws {
        let path = try helper(binary: "/bin/ls")
        try codesign(path, ["--force", "--sign", "-", "--options", "runtime"])
        let requirement = try cdhashRequirement(path)
        // One byte of code changed after signing.
        var bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let at = bytes.count / 2
        bytes[at] ^= 0xff
        try bytes.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(liveSigner(path, requirement: requirement), .failure(.badSignature))
    }

    func testAScriptCannotCarryThePinnedSigner() throws {
        try helper()
        XCTAssertEqual(refusal(check(try source(in: try sourceFolder()), facts: .live)), .notMachO)
    }

    // MARK: the switch and the re-checks

    func testOffAndAFailedRecheckRemoveTheCopy() throws {
        try helper()
        let folder = try sourceFolder()
        try source(in: folder)
        let data = try dataFolder()
        XCTAssertEqual(apply(data, enabled: true, sources: [folder]), .on(helper: home + "/" + pluginFolder + "/1.2.3/extension-host"))
        XCTAssertTrue(copyExists(data))
        XCTAssertEqual(apply(data, enabled: false, sources: [folder]), .off)
        XCTAssertFalse(copyExists(data))
        XCTAssertEqual(apply(data, enabled: true, sources: [folder]), .on(helper: home + "/" + pluginFolder + "/1.2.3/extension-host"))
        // The next check fails (the source loses the Chrome ID): the copy goes.
        try source(in: folder, origins: [edge])
        XCTAssertEqual(apply(data, enabled: true, sources: [folder]), .unavailable(.originMissing))
        XCTAssertFalse(copyExists(data))
        // Not from the Web Store: nothing written.
        try source(in: folder)
        XCTAssertEqual(apply(data, enabled: true, store: false, sources: [folder]), .unavailable(.notFromWebStore))
        XCTAssertFalse(copyExists(data))
    }

    func testANewLatestIsCheckedAgainAndItsFolderIsWatched() throws {
        let first = try helper(binary: "/bin/ls")
        try codesign(first, ["--force", "--sign", "-", "--options", "runtime"])
        let requirement = try cdhashRequirement(first)
        let folder = try sourceFolder()
        try source(in: folder)
        XCTAssertEqual(PinnedNativeHosts.symlinkFolders(of: latestPath), [home + "/" + pluginFolder])
        guard case .success(let made) = PinnedNativeHosts.manifest(for: host, fromSourceAt: folder.appendingPathComponent(host.manifestName).path,
                                                                   home: home, requirement: requirement, forbidden: forbidden) else {
            return XCTFail("the first version was refused")
        }
        XCTAssertEqual(made.helper, home + "/" + pluginFolder + "/1.2.3/extension-host")
        XCTAssertEqual(made.signer?.version, "1.2.3", "logged with the version")
        // A new version moves latest: its binary is checked again (here it does not meet the requirement).
        let second = try helper(version: "1.2.4", binary: "/bin/ls")
        // Another build: another code directory (signing the same bytes ad hoc gives the same cdhash).
        try codesign(second, ["--force", "--sign", "-", "--options", "runtime", "--identifier", "com.example.next"])
        try FileManager.default.removeItem(atPath: home + "/" + pluginFolder + "/latest")
        try FileManager.default.createSymbolicLink(atPath: home + "/" + pluginFolder + "/latest", withDestinationPath: "1.2.4")
        let again = PinnedNativeHosts.manifest(for: host, fromSourceAt: folder.appendingPathComponent(host.manifestName).path,
                                               home: home, requirement: requirement, forbidden: forbidden)
        XCTAssertEqual(refusal(again), .wrongSigner)
    }

    // MARK: the extension comes and goes while Darni runs

    /// The ChatGPT extension's entry in a profile's preferences, as the engine writes it; nil removes it.
    private func setExtension(_ entry: [String: Any]?, in data: URL, profile: String = "Default") throws {
        let folder = data.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings: [String: Any] = entry.map { [host.extensionID: $0] } ?? [:]
        try JSONSerialization.data(withJSONObject: ["extensions": ["settings": settings]])
            .write(to: folder.appendingPathComponent("Secure Preferences"))
    }

    private let fromTheStore: [String: Any] = ["from_webstore": true, "location": 1, "disable_reasons": [Any]()]
    private let turnedOff: [String: Any] = ["from_webstore": true, "location": 1, "disable_reasons": [1]]

    /// A controller on the test's own folders, with the switch as `on`, and the checks it has waiting.
    private func controller(_ data: URL, sources: [URL], on: Bool = true, facts: PinnedNativeHosts.FileFacts? = nil)
        -> (PinnedNativeHostController, waiting: () -> [TimeInterval], run: (Int) -> Void) {
        let defaults = UserDefaults(suiteName: "rearc-pin-\(UUID().uuidString)")!
        if on { defaults.set(true, forKey: host.preferenceKey) }
        let controller = PinnedNativeHostController(host: host, userDataDir: data, mode: .preference, defaults: defaults,
                                                    sources: sources, requirement: host.signerRequirement, home: home,
                                                    forbidden: forbidden, facts: facts ?? signedStub)
        var waiting: [(delay: TimeInterval, check: () -> Void)] = []
        controller.schedule = { waiting.append(($0, $1)) }
        // Runs the first `count` waiting checks, in order, as time passing would.
        return (controller, { waiting.map(\.delay) }, { count in
            let due = Array(waiting.prefix(count))
            waiting.removeFirst(due.count)
            due.forEach { $0.check() }
        })
    }

    private var helperPath: String { home + "/" + pluginFolder + "/1.2.3/extension-host" }

    /// Until 1741 the manifest was written or removed at launch only: the ChatGPT extension
    /// installed while Darni ran could not reach its app until the next launch, and one turned off
    /// or removed kept its manifest until then.
    func testInstallingTurningOffTurningOnAndRemovingTheExtensionChecksAgainWithoutARelaunch() throws {
        try helper()
        let folder = try sourceFolder()
        try source(in: folder)
        let data = try dataFolder()
        let (controller, _, run) = controller(data, sources: [folder])
        let all = PinnedNativeHostController.extensionCheckDelays.count
        var changes: [PinnedNativeHosts.Status] = []
        controller.onChange = { changes.append($0) }

        // Launch: the switch is on, the extension is not installed.
        controller.recheck()
        XCTAssertEqual(controller.status, .unavailable(.notFromWebStore))
        XCTAssertFalse(copyExists(data))

        // Installed from the Web Store: the engine loads it (event 1).
        try setExtension(fromTheStore, in: data)
        controller.extensionChanged(host.extensionID)
        run(all)
        XCTAssertEqual(controller.status, .on(helper: helperPath), "the manifest appears without a relaunch")
        XCTAssertTrue(copyExists(data))

        // Turned off (event 2).
        try setExtension(turnedOff, in: data)
        controller.extensionChanged(host.extensionID)
        run(all)
        XCTAssertEqual(controller.status, .unavailable(.notFromWebStore))
        XCTAssertFalse(copyExists(data), "the manifest goes with the extension turned off")

        // Turned on again.
        try setExtension(fromTheStore, in: data)
        controller.extensionChanged(host.extensionID)
        run(all)
        XCTAssertEqual(controller.status, .on(helper: helperPath))
        XCTAssertTrue(copyExists(data))

        // Removed.
        try setExtension(nil, in: data)
        controller.extensionChanged(host.extensionID)
        run(all)
        XCTAssertEqual(controller.status, .unavailable(.notFromWebStore))
        XCTAssertFalse(copyExists(data), "the manifest goes with the extension")
        XCTAssertEqual(changes.count, 5, "one check at launch and one for each change")
        XCTAssertEqual(controller.extensionChanges, 4)
    }

    /// The engine writes the profile's preferences some seconds after the change: the first check
    /// can still read the old answer, and a later one reads the new.
    func testTheAnswerIsReadAgainAfterTheEngineHasWrittenItsPreferences() throws {
        try helper()
        let folder = try sourceFolder()
        try source(in: folder)
        let data = try dataFolder()
        let (controller, waiting, run) = controller(data, sources: [folder])
        controller.recheck()
        var checks = 0
        controller.onChange = { _ in checks += 1 }

        controller.extensionChanged(host.extensionID)
        XCTAssertEqual(waiting(), PinnedNativeHostController.extensionCheckDelays)
        XCTAssertEqual(waiting().first, 0, "at once, for a file already written")
        XCTAssertTrue(waiting().contains { $0 > 10 }, "and past the 10 s the engine's writer may wait")
        run(2)
        XCTAssertEqual(checks, 0, "the same answer is not checked again: the helper's signature is left alone")
        XCTAssertFalse(copyExists(data))
        // The preferences are written now.
        try setExtension(fromTheStore, in: data)
        run(1)
        XCTAssertEqual(controller.status, .on(helper: helperPath))
        XCTAssertTrue(copyExists(data))
        run(1)
        XCTAssertEqual(checks, 1, "once")
    }

    func testALaterEventReplacesTheChecksStillWaiting() throws {
        try helper()
        let folder = try sourceFolder()
        try source(in: folder)
        let data = try dataFolder()
        let (controller, waiting, run) = controller(data, sources: [folder])
        controller.recheck()
        var checks = 0
        controller.onChange = { _ in checks += 1 }
        controller.extensionChanged(host.extensionID)
        controller.extensionChanged(host.extensionID)
        try setExtension(fromTheStore, in: data)
        let each = PinnedNativeHostController.extensionCheckDelays.count
        XCTAssertEqual(waiting().count, each * 2)
        run(each)
        XCTAssertEqual(checks, 0, "the first event's checks were replaced")
        run(each)
        XCTAssertEqual(checks, 1)
        XCTAssertTrue(copyExists(data))
    }

    /// Every gate stays: an event writes nothing that a launch would not.
    func testAnExtensionEventPassesNoGate() throws {
        try helper()
        let folder = try sourceFolder()
        try source(in: folder)

        // The switch is off: nothing is read, nothing waits, nothing is written.
        var data = try sourceFolder("data-off")
        try setExtension(fromTheStore, in: data)
        var (controller, waiting, run) = controller(data, sources: [folder], on: false)
        controller.recheck()
        controller.extensionChanged(host.extensionID)
        XCTAssertEqual(waiting(), [])
        XCTAssertEqual(controller.status, .off)
        XCTAssertFalse(copyExists(data))

        // An unpacked copy with the extension's ID is not from the Web Store.
        data = try sourceFolder("data-unpacked")
        (controller, waiting, run) = self.controller(data, sources: [folder])
        controller.recheck()
        try setExtension(["from_webstore": false, "location": 4], in: data)
        controller.extensionChanged(host.extensionID)
        run(PinnedNativeHostController.extensionCheckDelays.count)
        XCTAssertEqual(controller.status, .unavailable(.notFromWebStore))
        XCTAssertFalse(copyExists(data))

        // Installed from the store, but the helper is not signed by OpenAI's team.
        data = try sourceFolder("data-signer")
        var facts = signedStub
        facts.signature = { _, _, _ in .failure(.wrongSigner) }
        (controller, waiting, run) = self.controller(data, sources: [folder], facts: facts)
        controller.recheck()
        try setExtension(fromTheStore, in: data)
        controller.extensionChanged(host.extensionID)
        run(1)
        XCTAssertEqual(controller.status, .unavailable(.wrongSigner), "the signer is asked again on every check")
        XCTAssertFalse(copyExists(data))

        // Another extension's events are not this host's.
        data = try sourceFolder("data-other")
        (controller, waiting, run) = self.controller(data, sources: [folder])
        controller.recheck()
        try setExtension(fromTheStore, in: data)
        controller.extensionChanged("menbioahjnfomikmnopaikphnfpjgfei")
        XCTAssertEqual(waiting(), [])
        XCTAssertEqual(controller.extensionChanges, 0)
        XCTAssertFalse(copyExists(data))
    }

    func testOnlyAnExtensionLoadedOrUnloadedChecksAgain() {
        // C-ABI.md, extension action events: 0 changed, 1 added, 2 removed, 3 popup resized.
        XCTAssertFalse(PinnedNativeHosts.extensionEventChangesInstall(kind: 0), "an icon or a badge")
        XCTAssertTrue(PinnedNativeHosts.extensionEventChangesInstall(kind: 1), "installed, turned on, updated")
        XCTAssertTrue(PinnedNativeHosts.extensionEventChangesInstall(kind: 2), "turned off, removed")
        XCTAssertFalse(PinnedNativeHosts.extensionEventChangesInstall(kind: 3), "a popup's size")
    }

    // MARK: QA

    /// Security MERGE-ef8ecd29e..33ee8c8e3, condition 3: the checks' `home`, `forbidden` and
    /// `facts` overrides are for the tests and the self-test only. In the app's sources only
    /// `ChromiumSelfTest` passes one, inside the OpenAI host step, after its shipped-bundle guard
    /// (the self-test itself is refused in shipped and Preview bundles,
    /// `EngineLaunchOptions.allowsVerification`). The launch's controller passes none, so it
    /// takes the real home, the real forbidden places and the real file checks.
    func testThePinnedHostOverridesArePassedOnlyByTheSelfTestBehindItsShippedGuard() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let overrides = ["home:", "forbidden:", "facts:"]
        let calls = ["PinnedNativeHostController(", "PinnedNativeHosts.manifest(", "PinnedNativeHosts.helperPath(",
                     "PinnedNativeHosts.symlinkFolders("]

        /// Each call's argument text (to its closing parenthesis), with its offset in `text`.
        func callArguments(_ text: String) -> [(offset: Int, arguments: String)] {
            var found: [(Int, String)] = []
            for call in calls {
                var start = text.startIndex
                while let range = text.range(of: call, range: start ..< text.endIndex) {
                    var depth = 1, index = range.upperBound
                    while index < text.endIndex, depth > 0 {
                        if text[index] == "(" { depth += 1 } else if text[index] == ")" { depth -= 1 }
                        index = text.index(after: index)
                    }
                    found.append((text.distance(from: text.startIndex, to: range.lowerBound), String(text[range.upperBound ..< index])))
                    start = range.upperBound
                }
            }
            return found
        }
        func passesOverride(_ arguments: String) -> Bool { overrides.contains { arguments.contains($0) } }

        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100, "the app's sources were found at \(sources.path)")
        var selfTestCalls = 0
        for file in files {
            let name = file.lastPathComponent
            // The checks' own file passes its parameters on; its defaults are checked below.
            guard name != "PinnedNativeHosts.swift" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            let overriding = callArguments(text).filter { passesOverride($0.arguments) }
            guard !overriding.isEmpty else { continue }
            XCTAssertEqual(name, "ChromiumSelfTest.swift", "\(name) passes a pinned host override")
            guard name == "ChromiumSelfTest.swift" else { continue }
            // Inside the OpenAI host step, after its guard: from the function's line to its closing brace.
            let start = try XCTUnwrap(text.range(of: "private func openAIHostChecks("), "the self-test's OpenAI host step")
            let end = try XCTUnwrap(text.range(of: "\n    }\n", range: start.upperBound ..< text.endIndex))
            let guardLine = try XCTUnwrap(text.range(of: "guard !ShippedBuild.current else", range: start.upperBound ..< end.lowerBound),
                                          "the OpenAI host step's shipped-bundle guard")
            let guardOffset = text.distance(from: text.startIndex, to: guardLine.lowerBound)
            let endOffset = text.distance(from: text.startIndex, to: end.lowerBound)
            for call in overriding {
                XCTAssertTrue(call.offset > guardOffset && call.offset < endOffset,
                              "an override passed outside the OpenAI host step, or before its guard: \(call.arguments.prefix(120))")
            }
            selfTestCalls += overriding.count
        }
        XCTAssertGreaterThan(selfTestCalls, 0, "the self-test's own calls were found (the scan reads the calls)")

        // The defaults are the real ones, and the only other file builds no file checks of its own.
        let checks = try String(contentsOf: sources.appendingPathComponent("ReArc/Engine/PinnedNativeHosts.swift"), encoding: .utf8)
        XCTAssertTrue(checks.contains("home: String = NSHomeDirectory(), forbidden: [String] = PinnedNativeHosts.forbiddenPlaces"),
                      "the controller's home and forbidden places default to the real ones")
        XCTAssertTrue(checks.contains("facts: PinnedNativeHosts.FileFacts = .live) {"), "the controller's file checks default to the live ones")
        XCTAssertEqual(checks.components(separatedBy: "FileFacts(").count - 1, 1, "only `FileFacts.live` is built in the app")
        XCTAssertEqual(PinnedNativeHosts.forbiddenPlaces, ["/tmp", "/private", "/Volumes"])
        // The launch's controller: no override.
        let runtime = try String(contentsOf: sources.appendingPathComponent("ReArc/Chromium/ChromiumRuntime.swift"), encoding: .utf8)
        let launch = callArguments(runtime).filter { $0.arguments.contains("userDataDir: userDataDir") }
        XCTAssertEqual(launch.count, 1, "the launch's controller")
        XCTAssertFalse(launch.contains { passesOverride($0.arguments) })
    }

    func testAShippedBundleIgnoresTheQAOverrideAndTheTestRequirement() {
        let shipped: [String: Any] = [ShippedBuild.releaseKey: true]
        let verifying: [String: Any] = [ShippedBuild.releaseKey: true, ShippedBuild.verificationKey: true]
        let environment = [host.qaOverrideEnvironmentKey: "1", host.testRequirementEnvironmentKey: "cdhash H\"00\""]
        XCTAssertFalse(host.qaOverride(environment: environment, infoDictionary: shipped))
        XCTAssertTrue(host.qaOverride(environment: environment, infoDictionary: verifying))
        XCTAssertTrue(host.qaOverride(environment: environment, infoDictionary: [:]))
        XCTAssertEqual(host.requirement(environment: environment, infoDictionary: shipped), host.signerRequirement)
        XCTAssertEqual(host.requirement(testRequirement: "cdhash H\"11\"", environment: [:], infoDictionary: shipped), host.signerRequirement)
        XCTAssertEqual(host.requirement(environment: environment, infoDictionary: verifying), "cdhash H\"00\"")
        XCTAssertEqual(host.requirement(testRequirement: "cdhash H\"11\"", environment: environment, infoDictionary: verifying), "cdhash H\"11\"")
        XCTAssertEqual(host.requirement(environment: [:], infoDictionary: verifying), host.signerRequirement)
    }

    func testTheSwitchIsOffByDefaultWithSecuritysText() {
        let defaults = UserDefaults(suiteName: "rearc-pin-\(UUID().uuidString)")!
        XCTAssertFalse(host.isOn(in: defaults))
        XCTAssertEqual(host.label, "Allow the ChatGPT app to use the ChatGPT extension")
        XCTAssertEqual(host.detail, "Lets the ChatGPT and Codex apps on this Mac read and act on your pages through the ChatGPT "
            + "extension, and read your history and bookmarks, in every profile where it is installed, including sites you are "
            + "signed in to. What they read goes to OpenAI with your ChatGPT account.")
        XCTAssertEqual(host.signerRequirement, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"2DC432GLL2\"")
    }

    func testOnlyAWebStoreInstallCounts() {
        func prefs(_ entry: [String: Any]) -> [String: Any] { ["extensions": ["settings": [host.extensionID: entry]]] }
        XCTAssertTrue(PinnedNativeHosts.isWebStoreEntry(prefs(["from_webstore": true, "location": 1, "state": 1]), extensionID: host.extensionID))
        XCTAssertFalse(PinnedNativeHosts.isWebStoreEntry(prefs(["from_webstore": false, "location": 4]), extensionID: host.extensionID), "unpacked")
        XCTAssertFalse(PinnedNativeHosts.isWebStoreEntry(prefs(["from_webstore": true, "location": 3]), extensionID: host.extensionID), "external")
        XCTAssertFalse(PinnedNativeHosts.isWebStoreEntry(prefs(["from_webstore": true, "location": 5]), extensionID: host.extensionID), "policy")
    }

    /// Step 15b's fixture host, as release.sh builds it before the self-test: the script lays it out
    /// as an install does, it is not quarantined, the cdhash it prints is the code's own, and it
    /// answers {"pong":true} with its 13-byte length. Skipped only where this Mac has no compiler.
    func testTheSelfTestFixtureHostScriptBuildsAnUnquarantinedHostThatAnswersPong() throws {
        let find = Process()
        find.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        find.arguments = ["--find", "clang"]
        find.standardOutput = FileHandle.nullDevice
        find.standardError = FileHandle.nullDevice
        try find.run()
        find.waitUntilExit()
        try XCTSkipIf(find.terminationStatus != 0, "no compiler on this Mac")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../scripts/release/selftest-openai-host.sh").standardizedFileURL
        let build = Process()
        build.executableURL = script
        build.arguments = [root.path]
        let output = Pipe(), errors = Pipe()
        build.standardOutput = output
        build.standardError = errors
        try build.run()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0, complaint)
        let fields = printed.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
        XCTAssertEqual(fields.count, 2, printed)
        let home = URL(fileURLWithPath: fields[0], isDirectory: true)
        let binary = home.appendingPathComponent(".codex/plugins/chatgpt/1.0.0/extension-host")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".codex/plugins/chatgpt/latest").path), "1.0.0")
        XCTAssertLessThan(getxattr(binary.path, "com.apple.quarantine", nil, 0, 0, 0), 0, "quarantined")
        var code: SecStaticCode?
        var information: CFDictionary?
        XCTAssertEqual(SecStaticCodeCreateWithPath(binary as CFURL, [], &code), errSecSuccess)
        XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(code), SecCSFlags(rawValue: kSecCSSigningInformation), &information), errSecSuccess)
        let unique = try XCTUnwrap((information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data)
        XCTAssertEqual(fields[1], unique.map { String(format: "%02x", $0) }.joined())
        let run = Process()
        run.executableURL = binary
        let input = Pipe(), answer = Pipe()
        run.standardInput = input
        run.standardOutput = answer
        try run.run()
        input.fileHandleForWriting.write(Data([2, 0, 0, 0]) + Data("{}".utf8))
        try input.fileHandleForWriting.close()
        let reply = answer.fileHandleForReading.readDataToEndOfFile()
        run.waitUntilExit()
        XCTAssertEqual(run.terminationStatus, 0)
        XCTAssertEqual(Array(reply.prefix(4)), [13, 0, 0, 0])
        XCTAssertEqual(String(decoding: reply.dropFirst(4), as: UTF8.self), #"{"pong":true}"#)
    }

    // MARK: Step 15b's fixture host (security MERGE-openai-native-host.md, conditions 2 and 3)

    func testAShippedBundleIgnoresTheFixtureHome() {
        let environment = [SelfTestOpenAIFixture.homeVariable: "/private/var/folders/x/run/fixture/home"]
        XCTAssertNil(SelfTestOpenAIFixture.home(environment: environment, shipped: true))
        XCTAssertEqual(SelfTestOpenAIFixture.home(environment: environment, shipped: false), "/private/var/folders/x/run/fixture/home")
        XCTAssertNil(SelfTestOpenAIFixture.home(environment: [:], shipped: false))
        XCTAssertNil(SelfTestOpenAIFixture.home(environment: [SelfTestOpenAIFixture.homeVariable: ""], shipped: false))
    }

    func testTheFixtureHostChecksRefuseEveryMiss() throws {
        let fm = FileManager.default
        let run = root.appendingPathComponent("run", isDirectory: true)
        let host = run.appendingPathComponent("fixture/home/\(SelfTestOpenAIFixture.hostPath)")
        try fm.createDirectory(at: host.deletingLastPathComponent(), withIntermediateDirectories: true)
        func reset() throws {
            try? fm.removeItem(at: host)
            try Data("#!/bin/sh\n".utf8).write(to: host)
            try chmod(0o755, host.path)
        }
        try reset()
        XCTAssertNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run))
        // A symbolic link, even to a good file.
        let target = run.appendingPathComponent("target")
        try Data("#!/bin/sh\n".utf8).write(to: target)
        try chmod(0o755, target.path)
        try fm.removeItem(at: host)
        try fm.createSymbolicLink(at: host, withDestinationURL: target)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run)?.range(of: "symbolic link"))
        // Group- or other-writable.
        for mode: mode_t in [0o775, 0o757] {
            try reset()
            try chmod(mode, host.path)
            XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run)?.range(of: "writable"), String(mode, radix: 8))
        }
        // Not executable, not there, not a regular file.
        try reset()
        try chmod(0o644, host.path)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run))
        try fm.removeItem(at: host)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run))
        try fm.createDirectory(at: host, withIntermediateDirectories: false)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run)?.range(of: "regular file"))
        try fm.removeItem(at: host)
        // Another owner.
        try reset()
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run, owner: getuid() + 1)?.range(of: "owned"))
        // Outside the run's folder, or a run folder that is the temporary or home folder itself.
        let beside = root.appendingPathComponent("run2", isDirectory: true)
        try fm.createDirectory(at: beside, withIntermediateDirectories: true)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: beside)?.range(of: "not inside"))
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run, temporary: run)?.range(of: "throwaway"))
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run, home: run)?.range(of: "throwaway"))
        // Quarantined (the attribute is set here, by the test; nothing in Darni sets or clears it).
        let value = "0083;00000000;Test;"
        XCTAssertEqual(setxattr(host.path, "com.apple.quarantine", value, value.utf8.count, 0, 0), 0)
        XCTAssertNotNil(SelfTestOpenAIFixture.problem(host: host, runFolder: run)?.range(of: "quarantined"))
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { return true } else { return false } }
}
