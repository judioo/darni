import Foundation

/// Whether ArcBench may read the screen (ScreenCaptureKit): the probe's frame-timed key presses
/// and its app-only recordings, and the bench runner's window capture. A capture can raise
/// macOS's "bypass the system private window picker" prompt on the owner's screen even when the
/// responsible process holds Screen Recording: the Darni self-test raised it under Rex Server on
/// 12-02 (15:11:13) with the preflight saying yes, and no API tells without asking whether a
/// capture will. So ArcBench reads the screen only when the person running it opts in for that
/// run (security, 12-02): `ARCBENCH_SCREEN_CAPTURE=1`. Unattended runs (the weekly performance
/// run) never set it; without it nothing is captured, no shareable-content list is read, and the
/// result says the screen was not checked.
public enum ScreenCaptureOptIn {
    public static let optInKey = "ARCBENCH_SCREEN_CAPTURE"

    /// Why ArcBench must not read the screen, or nil when it may. `preflight` is
    /// `CGPreflightScreenCaptureAccess` (which never asks); it is not called without the opt-in.
    public static func skipReason(environment: [String: String], preflight: () -> Bool) -> String? {
        guard environment[optInKey] == "1" else { return "screen capture not opted in (\(optInKey)=1)" }
        guard preflight() else { return "no Screen Recording access" }
        return nil
    }
}
