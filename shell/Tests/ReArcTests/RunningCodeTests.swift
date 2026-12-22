import Security
import XCTest
@testable import ReArc

/// The code a running process runs (RunningCode.swift), the one place that looks it up for
/// the update prewarm and the self-test's owner-data watch: found by pid, checked with
/// default flags, against a requirement or none.
final class RunningCodeTests: XCTestCase {
    private func requirement(_ text: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
        return try XCTUnwrap(requirement)
    }

    private func sleeper() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        return child
    }

    func testARunningProcessIsFoundAndChecked() throws {
        let child = try sleeper()
        defer { child.terminate(); child.waitUntilExit() }
        let pid = child.processIdentifier
        let code = try XCTUnwrap(RunningCode.code(of: pid))
        XCTAssertEqual(RunningCode.check(code, requirement: nil), errSecSuccess, "valid, no requirement")
        XCTAssertEqual(RunningCode.check(pid: pid, requirement: nil), errSecSuccess)
        XCTAssertEqual(RunningCode.check(pid: pid, requirement: try requirement("anchor apple")), errSecSuccess, "a platform binary")
        XCTAssertEqual(RunningCode.check(pid: pid, requirement: try requirement(#"identifier "com.rearc.browser" and anchor apple generic"#)),
                       errSecCSReqFailed, "not ours")
        var onDisk: SecStaticCode?
        XCTAssertEqual(SecCodeCopyStaticCode(code, [], &onDisk), errSecSuccess)
        var path: CFURL?
        XCTAssertEqual(SecCodeCopyPath(try XCTUnwrap(onDisk), [], &path), errSecSuccess)
        XCTAssertEqual((path as URL?)?.path, "/bin/sleep", "the code found is the process's own")
    }

    func testNoSuchProcess() {
        XCTAssertNil(RunningCode.code(of: 0x3FFF_FFF0))
        XCTAssertNotEqual(RunningCode.check(pid: 0x3FFF_FFF0, requirement: nil), errSecSuccess)
    }

    func testTheCheckUsesDefaultFlags() throws {
        // The rule the type keeps: flags that skip part of the check are refused for a running
        // process, so RunningCode never passes any (seccode memory note, 2026-12-20).
        let child = try sleeper()
        defer { child.terminate(); child.waitUntilExit() }
        let code = try XCTUnwrap(RunningCode.code(of: child.processIdentifier))
        XCTAssertEqual(SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), nil), errSecCSInvalidFlags)
        XCTAssertEqual(RunningCode.check(code, requirement: nil), errSecSuccess)
    }
}
