import CoreGraphics
import Foundation
import SidebarModel

/// Whether the self-test may read the screen (ScreenCaptureKit) for its live-video check
/// (`ChromiumSelfTest.onScreenVideo`). A capture without the system's window picker can raise
/// macOS's "bypass the system private window picker" prompt even when the responsible process
/// holds Screen Recording (the preflight said yes): run 5b of the 12-03 engine raised it under
/// Rex Server at 15:11:13 on 12-02. No API tells without asking whether a capture will prompt,
/// so the self-test captures only when the person running it asks for it, never on a screen run
/// (security, 12-02 15:19): `REARC_SELFTEST_SCREEN_CAPTURE=1`, read only in an unshipped bundle.
enum SelfTestScreenCapture {
    static let optInKey = "REARC_SELFTEST_SCREEN_CAPTURE"

    /// Why the self-test must not read the screen, or nil when it may. `preflight` is
    /// `CGPreflightScreenCaptureAccess` (which never asks); it is not called without the opt-in.
    static func skipReason(environment: [String: String], infoDictionary: [String: Any]?, preflight: () -> Bool) -> String? {
        if ShippedBuild.isShipped(infoDictionary: infoDictionary) { return "a shipped bundle never reads the screen" }
        guard environment[optInKey] == "1" else { return "screen capture not opted in (\(optInKey)=1)" }
        guard preflight() else { return "no Screen Recording access" }
        return nil
    }

    /// This process's answer.
    static func currentSkipReason() -> String? {
        skipReason(environment: ProcessInfo.processInfo.environment, infoDictionary: Bundle.main.infoDictionary,
                   preflight: { CGPreflightScreenCaptureAccess() })
    }
}
