import Foundation
import SidebarModel

/// `--rearc-selftest-private-return-loop=N`: a self-test run repeats one step N times, "Return
/// in a new private window's address field: the page has the keyboard", each time in a new
/// private window, and counts every time instead of stopping at the first that fails.
///
/// That step failed once in RC 2024's self-test and once in RC 2299's, in about ten runs
/// (`docs/releases/next/private-return-focus.md`). One pass of a step that fails one time in
/// five says little; security asked for a loop of it in one run with no failure
/// (`security/RC-2026.1206.2299.md`). `release.sh --private-return-loop N` passes the flag.
/// Without it the step runs once, as in every run.
enum SelfTestPrivateReturnLoop {
    static let flagPrefix = "--rearc-selftest-private-return-loop="
    /// The most times one run repeats the step.
    static let limit = 100
    /// What one more time may add to a run: a new window, the load, the key, the close, and
    /// the 6 s a time that fails waits for the page to take the keyboard.
    static let secondsPerRun = 8.0

    enum Request: Equatable {
        /// The step runs this many times: 1 without the flag.
        case times(Int)
        /// The flag's value is no number from 1 to `limit`: the run says so and fails.
        case unreadable(String)
    }

    /// Only a self-test run reads the flag. Given twice, the last one counts.
    static func request(_ arguments: [String]) -> Request {
        guard arguments.contains(ShellDataLocation.selfTestFlag),
              let flag = arguments.last(where: { $0.hasPrefix(flagPrefix) }) else { return .times(1) }
        let value = String(flag.dropFirst(flagPrefix.count))
        guard let count = Int(value), (1 ... limit).contains(count), String(count) == value else { return .unreadable(value) }
        return .times(count)
    }

    /// What the loop adds to the self-test's own time limit (`ChromiumSelfTest.watchdogSeconds`)
    /// and to release.sh's, which stays above it.
    static func extraSeconds(_ arguments: [String]) -> Double {
        guard case .times(let count) = request(arguments) else { return 0 }
        return Double(count - 1) * secondsPerRun
    }
}
