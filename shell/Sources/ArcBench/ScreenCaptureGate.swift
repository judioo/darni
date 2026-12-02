import ArcBenchCore
import CoreGraphics
import Foundation

/// The screen was not read: the run did not opt in (`ScreenCaptureOptIn`), or has no access.
struct ScreenNotChecked: Error, CustomStringConvertible {
    let reason: String
    var description: String { "screen not checked: \(reason)" }
}

/// The only way into ScreenCaptureKit in ArcBench: every function that reads the screen calls
/// `require()` first, before any shareable-content list or stream (a source test checks it).
enum ScreenCaptureGate {
    /// This process's answer: nil when it may read the screen.
    static func currentSkipReason() -> String? {
        ScreenCaptureOptIn.skipReason(environment: ProcessInfo.processInfo.environment,
                                      preflight: { CGPreflightScreenCaptureAccess() })
    }

    static func require() throws {
        if let why = currentSkipReason() { throw ScreenNotChecked(reason: why) }
    }
}
