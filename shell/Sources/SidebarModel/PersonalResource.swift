import Foundation

/// The person's things outside Darni's own data folder that a run may use only when it is the
/// person's own run: ONE rule for "is this the person's own run" (consistency REVIEW-c2519635d-
/// fb43ed80b Should 1, security MERGE-c2519635d..fb43ed80b Should 1, orchestrator 12-19).
/// The clipboard (`AppPasteboard`), window frames in the person's defaults
/// (`WindowFrameIsolation`), iCloud sync (`CloudKitSyncAvailability`, QD-01) and macOS's
/// notification authorization (`EnginePermissionReply`, security N1) all read it.
///
/// A run is the person's only when it is on the person's own data (`ShellDataLocation.place`
/// is `.person`) AND none of these says otherwise:
/// - a test process;
/// - a QA or verify copy, by bundle ID (`com.rearc.browser.verify`, `com.rearc.qa.*`);
/// - an explicit QA marker, `DARNI_QA_COPY=1` in the environment (for a real-ID copy);
/// - a made-up home (`CFFIXED_USER_HOME`): a copy run as if for another person.
/// So `REARC_DATA_DIR` (`.given`), `--user-data-dir`, the self-test, a launch probe and the bench
/// are never the person's. The one deliberate exception is in `exceptions`, named, with its reason.
public enum PersonalResource: String, CaseIterable, Sendable {
    /// The system pasteboard: Copy, Paste and Peek at URL, the engine's own copies included.
    case clipboard
    /// Window frames saved in the person's preferences.
    case windowFrames
    /// iCloud sync with the person's account.
    case iCloudSync
    /// macOS's notification authorization for this app. A site allowed to show notifications
    /// makes the engine ask macOS ("“Darni” Notifications", Allow / Don't Allow) the first time
    /// for an identity; a run that is not the person's never lets such a grant reach the engine
    /// (security N1, the verify copy's on-screen run of 2026-12-21).
    case systemNotifications

    public static let verifyBundleID = BundleIdentity.verifyIdentifier
    public static let qaBundleIDPrefix = "com.rearc.qa."
    public static let previewBundleID = "com.rearc.browser.preview"
    public static let qaMarker = "DARNI_QA_COPY"
    public static let madeUpHome = "CFFIXED_USER_HOME"

    /// The deliberate exceptions: a resource a run that is otherwise not the person's still uses
    /// as theirs, each written once with why.
    public struct Exception: Equatable, Sendable {
        public let resource: PersonalResource
        public let bundleID: String
        public let why: String
    }

    public static let exceptions: [Exception] = [
        Exception(resource: .clipboard, bundleID: previewBundleID,
                  why: "Darni Preview is the owner trying the next build by hand beside their own Darni: "
                      + "Copy and Paste must work with their other apps (memory darni-preview)"),
    ]

    /// Whether a run with these facts uses the person's own `resource`.
    public static func isPersons(_ resource: PersonalResource, place: ShellDataLocation.Place, bundleID: String?,
                                 environment: [String: String], testProcess: Bool) -> Bool {
        if testProcess { return false }
        if environment[qaMarker] == "1" { return false }
        if environment[madeUpHome] != nil { return false }
        let id = bundleID ?? ""
        if BundleIdentity.isVerifyCopy(bundleIdentifier: id) || id.hasPrefix(qaBundleIDPrefix) { return false }
        if exceptions.contains(where: { $0.resource == resource && $0.bundleID == id }) { return true }
        return place == .person
    }

    /// This process's answer.
    public var isPersons: Bool { Self.current[self] ?? false }

    private static let current: [PersonalResource: Bool] = Dictionary(uniqueKeysWithValues: allCases.map {
        ($0, isPersons($0, place: ShellDataLocation.place, bundleID: Bundle.main.bundleIdentifier,
                       environment: ProcessInfo.processInfo.environment, testProcess: ShellFileLog.isTestProcess))
    })
}
