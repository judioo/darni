import CoreGraphics
import Foundation

/// The release self-test needs a window that can become key: on a locked screen (macOS's
/// `CGSSessionScreenIsLocked` in the current session) none can, and a run used to fail partway
/// with a timeout that looked like a product failure (12-02, run 5 of the 12-03 engine). The
/// launcher asks first and refuses to start, saying why (security, 12-02, low should-fix).
enum SelfTestScreenGate {
    /// The exit status of a refused start (EX_TEMPFAIL: try again when the screen is unlocked).
    static let refusedStatus: Int32 = 75
    /// The line release.sh and the window scripts look for.
    static let refusedLine = "SELFTEST REFUSED: the screen is locked"

    /// Why the self-test must not start with this session, or nil when it may.
    static func refusal(session: [String: Any]?) -> String? {
        guard let session else { return nil }
        if (session["CGSSessionScreenIsLocked"] as? Bool) == true || (session["CGSSessionScreenIsLocked"] as? Int) == 1 {
            return "\(refusedLine) (CGSSessionScreenIsLocked); unlock it and run the self-test again"
        }
        return nil
    }

    /// The current session's answer.
    static func currentRefusal() -> String? {
        refusal(session: CGSessionCopyCurrentDictionary() as? [String: Any])
    }
}
