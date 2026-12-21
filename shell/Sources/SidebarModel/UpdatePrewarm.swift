import Foundation

/// Preparing a downloaded update before restart (docs/releases/next/update-prewarm.md).
/// Stub for the fail-first commit.
public enum UpdatePrewarm {
    public static let flag = "--darni-update-prewarm"
    public static let arguments: [String] = []
    public static let environment: [String: String] = [:]

    public static func isPrewarmRun(_ arguments: [String]) -> Bool { false }

    public static func exitIfPrewarmRun(_ arguments: [String] = CommandLine.arguments) {}

    public static func installationRoot(cachesDirectory: URL, bundleIdentifier: String) -> URL { cachesDirectory }

    public struct StagedBundle: Equatable {
        public let bundle: URL
        public let executable: URL
    }

    public static func stagedBundle(installationRoot: URL, bundleIdentifier: String, version: String,
                                    fileManager: FileManager = .default) -> StagedBundle? { nil }
}
