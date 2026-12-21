import Foundation
import Security

/// Stub for the fail-first commit.
enum RunningCode {
    static func code(of pid: pid_t) -> SecCode? { nil }
    static func check(_ code: SecCode, requirement: SecRequirement?) -> OSStatus { errSecUnimplemented }
    static func check(pid: pid_t, requirement: SecRequirement?) -> OSStatus { errSecUnimplemented }
}
