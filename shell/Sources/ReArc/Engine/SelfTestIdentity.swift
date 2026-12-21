import CoreGraphics
import Foundation
import SidebarModel

/// What macOS already allows a self-test run, read without asking.
///
/// macOS keeps privacy grants (TCC) by bundle identifier and code identity, so a verify copy
/// (`BundleIdentity.verifyIdentifier`) has none of the person's Darni's. A step that needs one
/// must never put a new prompt on the person's screen: it runs only when the grant is already
/// there (a run started from a terminal has the terminal's), and is skipped with its reason
/// otherwise (security/PRE-verify-bundle-identifier.md, 5). Only the preflight calls are used
/// here; neither shows a prompt, unlike `CGRequestScreenCaptureAccess` or posting an event.
struct SelfTestPermissions: Equatable {
    /// Screen Recording: the step that reads the live video from the screen.
    var screenRecording: Bool
    /// Accessibility (posting input through the window server): the steps that click and drag.
    var postsInput: Bool
    /// Why the permission step grants no notifications (nil: it does, in the person's own run).
    /// A notifications grant reaches the engine only in the person's own run
    /// (`EnginePermissionReply`, security N1), and the engine then asks macOS.
    var notificationsSkipReason: String? = nil

    /// "verify copy" or "not the person's run", or nil in the person's own run.
    static func notificationsSkipReason(bundleIdentifier: String?, personsRun: Bool) -> String? {
        if personsRun { return nil }
        return BundleIdentity.isVerifyCopy(bundleIdentifier: bundleIdentifier) ? "verify copy" : "not the person's run"
    }

    /// The screen is read only when the person running the self-test asked for it and the grant
    /// is there (`SelfTestScreenCapture`, which calls the preflight only after the opt-in).
    static func current(screenRecording: () -> Bool = { SelfTestScreenCapture.currentSkipReason() == nil },
                        postsInput: () -> Bool = { CGPreflightPostEventAccess() }) -> SelfTestPermissions {
        SelfTestPermissions(screenRecording: screenRecording(), postsInput: postsInput(),
                            notificationsSkipReason: notificationsSkipReason(bundleIdentifier: Bundle.main.bundleIdentifier,
                                                                             personsRun: PersonalResource.systemNotifications.isPersons))
    }

    /// The steps this run skips, each with the grant it lacks.
    var skippedSteps: [String] {
        var skipped: [String] = []
        if !screenRecording { skipped.append("the screen read of the live video (not asked for with \(SelfTestScreenCapture.optInKey)=1, or no Screen Recording grant)") }
        if !postsInput { skipped.append("clicks and drags through the window server (no Accessibility grant)") }
        if let reason = notificationsSkipReason {
            skipped.append("the notifications grant in the permission prompts step (skipped: \(reason); no notifications grant "
                + "reaches the engine, so macOS is never asked for notification authorization)")
        }
        return skipped
    }
}

/// The self-test's first log lines: which copy runs, which keychain it reads, whether it has an
/// updater, and which steps it skips rather than ask macOS for a permission. An RC record quotes
/// them, so a reader knows what ran on a verify copy and what did not.
enum SelfTestIdentity {
    /// `updaterStarted`: this process made a Sparkle updater (`AppUpdater.shared.updater`).
    static func lines(bundleIdentifier: String?, keychain: ChromiumLaunchArguments.KeychainMode, safeStorageItem: String,
                      updaterStarted: Bool, permissions: SelfTestPermissions) -> [String] {
        [bundleLine(bundleIdentifier), keychainLine(keychain, safeStorageItem: safeStorageItem),
         updaterLine(bundleIdentifier, started: updaterStarted), permissionsLine(permissions)]
    }

    /// Why the run must stop before any step: a copy that is not the product's has an updater.
    /// It would ask the update feed, and an update would replace the copy with the product.
    static func updaterProblem(bundleIdentifier: String?, started: Bool) -> String? {
        guard started, bundleIdentifier != BundleIdentity.productIdentifier else { return nil }
        return "this copy (\(bundleIdentifier ?? "no bundle")) started the updater: only a bundle with the identifier "
            + "\(BundleIdentity.productIdentifier) may (BundleIdentity.startsUpdater)"
    }

    static func updaterLine(_ bundleIdentifier: String?, started: Bool) -> String {
        if started { return "updater: started (Sparkle; this copy asks the update feed)" }
        if BundleIdentity.isVerifyCopy(bundleIdentifier: bundleIdentifier) {
            return "updater: none (verify copy: Sparkle is not started and the update feed is never asked)"
        }
        return "updater: none"
    }

    static func bundleLine(_ bundleIdentifier: String?) -> String {
        let identifier = bundleIdentifier ?? "none (no bundle)"
        if BundleIdentity.isVerifyCopy(bundleIdentifier: bundleIdentifier) {
            return "bundle: \(identifier) (verify copy: its own defaults domain, caches, saved state and data folder, never "
                + "\(BundleIdentity.ownerDefaultsDomain)'s; no iCloud, no passkey group; it never is and never becomes the default browser)"
        }
        if bundleIdentifier == BundleIdentity.productIdentifier {
            return "bundle: \(identifier) (the product's identifier: this copy shares the defaults domain, caches and Safe Storage "
                + "item of the Darni installed for this account)"
        }
        return "bundle: \(identifier)"
    }

    static func keychainLine(_ keychain: ChromiumLaunchArguments.KeychainMode, safeStorageItem: String) -> String {
        switch keychain {
        case .system:
            return "keychain: macOS Keychain ('\(safeStorageItem)')"
        case .devMock:
            return "keychain: MOCK (--use-mock-keychain, development bundle; cookies not Keychain-encrypted)"
        case .devMockRefused:
            return "keychain: macOS Keychain (mock keychain refused in a release build)"
        case .verifyRefused:
            return "keychain: none (the verify identifier without release verification mode: this bundle is refused at launch)"
        case .verifyMock:
            return "keychain: MOCK (--use-mock-keychain, verify copy; '\(safeStorageItem)' is never read. The real Keychain path is "
                + "not tested here: the update check on a fresh account and the keychain gate on the shipped bundle cover it)"
        }
    }

    static func permissionsLine(_ permissions: SelfTestPermissions) -> String {
        let skipped = permissions.skippedSteps
        let head = "TCC steps skipped: " + (skipped.isEmpty ? "none" : skipped.joined(separator: "; "))
        guard permissions.notificationsSkipReason != nil else {
            return head + ". Notifications are granted in the permission step, and the engine may ask macOS for notification "
                + "authorization (the person's own run); location is dismissed in Darni's own prompt, and nothing sends an Apple Event"
        }
        return head + ". No step asks macOS for a permission: a fixture on 127.0.0.1 asks for location in Darni's own prompt, which "
            + "is dismissed, notifications are never granted, and nothing sends an Apple Event"
    }
}
