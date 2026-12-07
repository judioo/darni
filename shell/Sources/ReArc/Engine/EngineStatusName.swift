import Foundation

/// The engine's status codes by name (`ReArcStatus` in rearc_engine_abi.h), kept in the shell.
///
/// The engine has `ReArcStatusName` for this, but that call CHECKs it is on the main thread, and
/// a failed CHECK ends the whole browser. An error's text is read wherever the error is caught:
/// on 2026-12-07 a failed Capture Full Page was caught on a concurrency thread, its text was
/// asked for there, and Darni 2326 quit. So the shell never asks the engine for a name. This
/// table needs no engine and no thread, and it has an answer for every number. The self-test
/// compares it with the engine's own names, so the two cannot drift apart unseen.
enum EngineStatusName {
    /// Index = code: 0 `REARC_OK` … 18 `REARC_TIMEOUT`.
    static let names = [
        "ok", "tab_not_found", "window_not_found", "profile_not_found", "not_found", "invalid_url",
        "invalid_argument", "invalid_state", "engine_not_ready", "version_mismatch", "unsupported", "busy",
        "already_attached", "stale_attachment", "too_large", "cancelled", "internal", "script_error", "timeout",
    ]

    /// The code's name, or "unknown (<code>)" for a code this shell does not know (a newer
    /// engine's, or no status at all). Safe on any thread.
    static func name(_ status: Int32) -> String {
        names.indices.contains(Int(status)) ? names[Int(status)] : "unknown (\(status))"
    }
}
