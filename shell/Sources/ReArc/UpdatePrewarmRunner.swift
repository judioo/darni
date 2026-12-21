import Foundation
import Security
import SidebarModel

/// Stub for the fail-first commit.
enum UpdatePrewarmRunner {
    enum Outcome {
        case exited(Int32, seconds: Double)
        case signalled(Int32, seconds: Double)
        case refused(OSStatus)
        case spawnFailed(Int32)
        case timedOut
    }

    static let defaultWorkingDirectory = URL(fileURLWithPath: "/", isDirectory: true)

    static func run(executable: URL, arguments: [String], environment: [String: String],
                    workingDirectory: URL = defaultWorkingDirectory, requirement: SecRequirement,
                    timeout: TimeInterval) -> Outcome {
        .spawnFailed(0)
    }
}

/// Stub for the fail-first commit.
@MainActor
final class UpdatePrewarmer {
    static let shared = UpdatePrewarmer(cap: 15, log: { _ in }, work: { _ in "" })

    private(set) var isRunning = false

    init(cap: TimeInterval, log: @escaping @MainActor (String) -> Void, work: @escaping @Sendable (String) -> String) {}

    func prepare(version: String) {}

    func whenReady(_ body: @escaping () -> Void) {}
}
