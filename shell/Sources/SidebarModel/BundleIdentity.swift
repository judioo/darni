import Foundation

/// Which Darni this process is, by its bundle identifier (security/PRE-verify-bundle-identifier.md).
///
/// The product is `com.rearc.browser`: what ships, and the copies of the update steps, which
/// Sparkle finds by that identifier. A copy made only to be checked (`scripts/release.sh --qa`,
/// the copy the self-test and the launch check run on) is `com.rearc.browser.verify`
/// (`scripts/release/verify-bundle.sh`). macOS keys an app's defaults domain, caches, saved
/// state and privacy grants by the identifier, so a verify copy has its own and never writes
/// the person's. Only the app's identifier differs: the engine framework and its helpers keep
/// theirs in both.
public enum BundleIdentity {
    public static let productIdentifier = "com.rearc.browser"
    public static let verifyIdentifier = "com.rearc.browser.verify"

    /// The defaults domain of the person's own Darni, whatever copy is running. A self-test
    /// that watches the person's settings names this domain outright: "the bundle's own
    /// domain" is another one in a verify copy (security/PRE-verify-bundle-identifier.md, 8).
    public static let ownerDefaultsDomain = productIdentifier

    /// This process's bundle is a verify copy.
    public static let isVerifyCopy: Bool = isVerifyCopy(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// The exact identifier, nothing near it: no prefix, no other case.
    public static func isVerifyCopy(bundleIdentifier: String?) -> Bool {
        bundleIdentifier == verifyIdentifier
    }

    /// Whether this copy may start the updater (Sparkle): a release bundle with the product's
    /// identifier, and nothing else (security/RULING-verify-bundle-id-160-port.md, Q4). A
    /// verify copy would ask the update feed at every launch, could show an update window on
    /// the person's screen, and an update it installed would put the build with the product's
    /// identifier in its place. A copy of the update steps keeps the product's identifier
    /// (`scripts/release/real-id-exceptions.txt`, "rename-update") and so keeps its updater.
    public static func startsUpdater(infoDictionary: [String: Any]?, bundleIdentifier: String?) -> Bool {
        ShippedBuild.isRelease(infoDictionary: infoDictionary) && bundleIdentifier == productIdentifier
    }

    /// The folder name for what a copy keeps under `~/Library/Caches` and the like: its own
    /// identifier, so a verify copy never writes the person's. A process with no bundle (a
    /// command line build) has always used the product's.
    public static func folderName(bundleIdentifier: String?) -> String {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return productIdentifier }
        return bundleIdentifier
    }
}
