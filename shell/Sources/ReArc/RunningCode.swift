import Foundation
import Security

/// The code a running process runs, as the Security framework vouches for it. The one place
/// that looks it up, for the update prewarm (`UpdatePrewarmRunner`) and the self-test's
/// owner-data watch (`SelfTestOwnerDataWatch.runningCDHash`).
///
/// The rule, both steps with DEFAULT flags (`[]`):
/// 1. `SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid], [], …)` finds the process's code.
/// 2. `SecCodeCheckValidity(code, [], requirement)` checks it.
///
/// The check holds only when the kernel marks the process valid, and the CDHash the kernel holds
/// for it is that of the code on disk the framework found (and, when given, it meets
/// `requirement`). For a running process it takes milliseconds and does not hash the bundle's
/// sealed resources or Info.plist (checked 2026-12-20). So it proves the code the kernel runs, not
/// the files beside it. The flags that would skip parts of it (`kSecCSBasicValidateOnly`,
/// `DoNotValidateExecutable`, `DoNotValidateResources`) are refused for a running process
/// (`errSecCSInvalidFlags`, -67070). Never pass any. Nothing is opened for writing and the process
/// is not signalled.
enum RunningCode {
    /// The running process's code; nil when there is no such process or the system does not say.
    static func code(of pid: pid_t) -> SecCode? {
        lookup(pid).1
    }

    /// `errSecSuccess` when `code` is valid and meets `requirement` (validity only when nil).
    static func check(_ code: SecCode, requirement: SecRequirement?) -> OSStatus {
        SecCodeCheckValidity(code, [], requirement)
    }

    /// One lookup and its check: `errSecSuccess`, or the status of the step that failed.
    static func check(pid: pid_t, requirement: SecRequirement?) -> OSStatus {
        let (status, code) = lookup(pid)
        guard status == errSecSuccess else { return status }
        guard let code else { return errSecCSStaticCodeNotFound }
        return check(code, requirement: requirement)
    }

    private static func lookup(_ pid: pid_t) -> (OSStatus, SecCode?) {
        var code: SecCode?
        let status = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary, [], &code)
        return (status, status == errSecSuccess ? code : nil)
    }
}
