import Foundation

/// Preparing a downloaded update before restart (docs/releases/next/update-prewarm.md).
///
/// macOS assesses a newly installed app the first time it runs (Gatekeeper's scan; the
/// "Verifying…" panel when Launch Services starts it). Running the staged copy once, after
/// Sparkle has checked it and before the person restarts, does that scan early; Sparkle's
/// install then swaps that same copy into place, and the relaunch starts without it.
///
/// The run is `<staged executable> --darni-update-prewarm` and nothing else. Its first
/// statement exits (`exitIfPrewarmRun`, the first line of `ReArcMain.main`), so no
/// preference, profile, keychain item, window or connection is ever opened.
public enum UpdatePrewarm {
    public static let flag = "--darni-update-prewarm"
    /// The arguments after the program's path.
    public static let arguments = [flag]
    /// The whole environment of the run. A staged build without the flag (none can be
    /// staged: Sparkle refuses a downgrade) still stops at main's first check, because a
    /// shipped build refuses a data folder (`ShippedBuild.launchRefusal`, exit 64).
    /// `/var/empty` is empty and nobody's to write.
    public static let environment = [ShellDataLocation.environmentKey: "/var/empty"]

    /// Exactly `<program> --darni-update-prewarm`: never with a link, a file or anything else.
    public static func isPrewarmRun(_ arguments: [String]) -> Bool {
        arguments.count == 2 && arguments[1] == flag
    }

    /// The first statement of `ReArcMain.main`: before it there is only the loader.
    public static func exitIfPrewarmRun(_ arguments: [String] = CommandLine.arguments) {
        if isPrewarmRun(arguments) { _exit(0) }
    }

    /// Sparkle 2.10's staging folder for an installation by this user
    /// (`SPULocalCacheDirectory`: `<Caches>/<bundle id>/org.sparkle-project.Sparkle`, then
    /// `Installation`). An installation as root stages elsewhere and is not prewarmed.
    public static func installationRoot(cachesDirectory: URL, bundleIdentifier: String) -> URL {
        cachesDirectory.appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("org.sparkle-project.Sparkle", isDirectory: true)
            .appendingPathComponent("Installation", isDirectory: true)
    }

    public struct StagedBundle: Equatable {
        public let bundle: URL
        public let executable: URL
    }

    /// Sparkle's extracted copy of `version`: `Installation/<folder>/<folder>/<name>.app`
    /// (its installer makes both folders with mkdtemp), a shipped build of this app, no
    /// link anywhere on the way. The newest if there are two. The caller still checks the
    /// running program's signature (`UpdatePrewarmRunner`).
    public static func stagedBundle(installationRoot: URL, bundleIdentifier: String, version: String,
                                    fileManager: FileManager = .default) -> StagedBundle? {
        var found: [(StagedBundle, Date)] = []
        for session in realFolders(in: installationRoot, fileManager) {
            for extraction in realFolders(in: session, fileManager) {
                for app in realFolders(in: extraction, fileManager) where app.pathExtension == "app" {
                    guard let staged = shippedBundle(app, bundleIdentifier: bundleIdentifier, version: version, fileManager) else { continue }
                    let modified = (try? fileManager.attributesOfItem(atPath: app.path)[.modificationDate] as? Date) ?? .distantPast
                    found.append((staged, modified))
                }
            }
        }
        return found.max { $0.1 < $1.1 }?.0
    }

    /// Folders inside `folder`, never a link to one.
    private static func realFolders(in folder: URL, _ fileManager: FileManager) -> [URL] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.sorted().compactMap { name in
            let url = folder.appendingPathComponent(name, isDirectory: true)
            guard let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
                  type == .typeDirectory else { return nil }
            return url
        }
    }

    private static func shippedBundle(_ app: URL, bundleIdentifier: String, version: String, _ fileManager: FileManager) -> StagedBundle? {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        guard let data = fileManager.contents(atPath: contents.appendingPathComponent("Info.plist").path),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleVersion"] as? String == version,
              ShippedBuild.isShipped(infoDictionary: info),
              let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        let executable = contents.appendingPathComponent("MacOS", isDirectory: true).appendingPathComponent(name, isDirectory: false)
        guard let type = try? fileManager.attributesOfItem(atPath: executable.path)[.type] as? FileAttributeType,
              type == .typeRegular else { return nil }
        return StagedBundle(bundle: app, executable: executable)
    }
}
