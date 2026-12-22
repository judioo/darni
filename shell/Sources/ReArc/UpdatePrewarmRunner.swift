import Foundation
import Security
import SidebarModel

/// Runs one program the way a prewarm needs it (docs/releases/next/update-prewarm.md):
/// started suspended, checked while suspended, then let go or killed.
///
/// - The running process's signature must meet `requirement` (this app's own designated
///   requirement: our Team ID and bundle ID). The check is of the process the kernel
///   started, not of a file that could change after a look, so nothing else ever runs.
/// - It gets only `environment`, standard input, output and error on /dev/null (every other
///   descriptor of ours is closed by POSIX_SPAWN_CLOEXEC_DEFAULT: no profile file, socket or
///   pipe), and `workingDirectory`.
/// - It is killed after `timeout`, or as soon as `stop` is requested (the install's cap).
enum UpdatePrewarmRunner {
    enum Outcome: Equatable {
        case exited(Int32, seconds: Double)
        case signalled(Int32, seconds: Double)
        /// Its signature did not meet the requirement: killed before it ran.
        case refused(OSStatus)
        case spawnFailed(Int32)
        case timedOut
        /// Asked to stop (the install's cap was reached): killed.
        case stopped
        /// `waitpid` failed (errno): its end was not seen. Killed in case it still runs.
        case waitFailed(Int32)
    }

    /// One non-blocking wait for `pid`: what `waitpid(WNOHANG)` returned (the pid once it has
    /// ended, 0 while it runs, -1 on failure) and, on failure, its errno, given explicitly.
    typealias Wait = (pid_t, UnsafeMutablePointer<Int32>) -> (reaped: pid_t, error: Int32)

    static let systemWait: Wait = { pid, status in
        let reaped = waitpid(pid, status, WNOHANG)
        return (reaped, reaped == -1 ? errno : 0)
    }

    /// A request, from any thread, to end a run now.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var requested = false
        func request() { lock.withLock { requested = true } }
        var isRequested: Bool { lock.withLock { requested } }
    }

    enum Reaped: Equatable {
        case ended(Int32)
        case deadline
        case stopped
        case failed(Int32)
    }

    /// Empty, and only root's to write.
    static let defaultWorkingDirectory = URL(fileURLWithPath: "/var/empty", isDirectory: true)

    static func run(executable: URL, arguments: [String], environment: [String: String],
                    workingDirectory: URL = defaultWorkingDirectory, requirement: SecRequirement,
                    timeout: TimeInterval, stop: Stop = Stop(), wait: Wait = systemWait) -> Outcome {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)

        var argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        var envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        let start = Date()
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable.path, &actions, &attributes, &argv, &envp)
        guard spawned == 0 else { return .spawnFailed(spawned) }

        // Suspended: not one instruction of it has run. A process we have not reaped keeps its pid.
        let check = RunningCode.check(pid: pid, requirement: requirement)
        guard check == errSecSuccess else {
            killAndReap(pid, wait: wait)
            return .refused(check)
        }
        kill(pid, SIGCONT)
        switch reap(pid, until: start.addingTimeInterval(timeout), stop: stop, wait: wait) {
        case .ended(let status):
            let seconds = Date().timeIntervalSince(start)
            let signal = status & 0x7f
            return signal == 0 ? .exited((status >> 8) & 0xff, seconds: seconds) : .signalled(signal, seconds: seconds)
        case .deadline:
            killAndReap(pid, wait: wait)
            return .timedOut
        case .stopped:
            killAndReap(pid, wait: wait)
            return .stopped
        case .failed(let error):
            killAndReap(pid, wait: wait)
            return .waitFailed(error)
        }
    }

    /// How long a killed program's reap may take: a SIGKILLed process ends at once, so this
    /// only bounds a wait that keeps failing (EINTR), never a real one.
    static let killReapLimit: TimeInterval = 2

    /// SIGKILL, then reap it (bounded), so no zombie is left until Darni quits.
    private static func killAndReap(_ pid: pid_t, wait: Wait) {
        kill(pid, SIGKILL)
        _ = reap(pid, until: Date().addingTimeInterval(killReapLimit), stop: nil, wait: wait)
    }

    /// Waits for `pid` to end: its wait status, or `deadline` passed, or `stop` requested,
    /// or `wait` failed (its errno). EINTR is tried again on the next pass. Every pass, EINTR
    /// included, looks at `stop` and `deadline` and then pauses 20 ms, so neither limit can be
    /// outrun and the loop never spins.
    static func reap(_ pid: pid_t, until deadline: Date, stop: Stop?, wait: Wait = systemWait) -> Reaped {
        var status: Int32 = 0
        while true {
            let (reaped, error) = wait(pid, &status)
            if reaped == pid { return .ended(status) }
            if reaped == -1 && error != EINTR { return .failed(error) }
            if stop?.isRequested == true { return .stopped }
            if Date() >= deadline { return .deadline }
            usleep(20_000)
        }
    }

    /// This app's own designated requirement: the staged copy must be signed as we are.
    static func ownRequirement() -> SecRequirement? {
        var me: SecCode?
        var staticMe: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopyDesignatedRequirement(staticMe, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }
}

/// When the prewarm runs and what waits for it. Sparkle reports a staged and verified
/// update (Automatic Updates' install-on-quit, or Ready to Install); `prepare` runs the
/// staged copy once per build on a background queue. Restart and Update waits for a
/// prewarm still running (`whenReady`). At `cap` the prewarm is stopped (its program killed)
/// and the install goes once the run has ended, so Sparkle never swaps in a bundle whose
/// program still runs; a run that does not end then holds it no longer than `grace` more.
@MainActor
final class UpdatePrewarmer {
    static let shared = UpdatePrewarmer(cap: 15, log: { _ in }, work: { UpdatePrewarmer.prewarmStagedCopy(version: $0, stop: $1) })

    private let cap: TimeInterval
    private let grace: TimeInterval
    private var stop: UpdatePrewarmRunner.Stop?
    /// Where its lines go (AppUpdater sends them to the updater's log).
    var log: @MainActor (String) -> Void
    private let work: @Sendable (String, UpdatePrewarmRunner.Stop) -> String
    private var prepared: Set<String> = []
    private var waiting: [() -> Void] = []
    private(set) var isRunning = false

    init(cap: TimeInterval, grace: TimeInterval = 2, log: @escaping @MainActor (String) -> Void,
         work: @escaping @Sendable (String, UpdatePrewarmRunner.Stop) -> String) {
        self.cap = cap
        self.grace = grace
        self.log = log
        self.work = work
    }

    func prepare(version: String) {
        guard !isRunning, !prepared.contains(version) else { return }
        prepared.insert(version)
        isRunning = true
        let stop = UpdatePrewarmRunner.Stop()
        self.stop = stop
        let work = self.work
        DispatchQueue.global(qos: .utility).async {
            let line = work(version, stop)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finished(line) }
            }
        }
    }

    func whenReady(_ body: @escaping () -> Void) {
        guard isRunning else { return body() }
        waiting.append(body)
        DispatchQueue.main.asyncAfter(deadline: .now() + cap) {
            MainActor.assumeIsolated { self.capReached() }
        }
    }

    /// Stop the run; the install goes when it has ended (`finished`), or after `grace` at most.
    private func capReached() {
        guard isRunning, !waiting.isEmpty, let stop else { return }
        if !stop.isRequested {
            stop.request()
            log("prewarm: stopped at the install's \(String(format: "%g", cap)) s limit")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + grace) {
            MainActor.assumeIsolated { self.releaseWaiting() }
        }
    }

    private func finished(_ line: String) {
        isRunning = false
        stop = nil
        log(line)
        releaseWaiting()
    }

    /// Each waiting install goes once.
    private func releaseWaiting() {
        let waiting = self.waiting
        self.waiting = []
        waiting.forEach { $0() }
    }

    /// The real work: find Sparkle's staged copy of `version` and run it once.
    nonisolated static func prewarmStagedCopy(version: String, stop: UpdatePrewarmRunner.Stop) -> String {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let identifier = Bundle.main.bundleIdentifier else { return "prewarm: no caches folder or bundle ID" }
        let root = UpdatePrewarm.installationRoot(cachesDirectory: caches, bundleIdentifier: identifier)
        guard let staged = UpdatePrewarm.stagedBundle(installationRoot: root, bundleIdentifier: identifier, version: version) else {
            return "prewarm: no staged copy of that build"
        }
        guard let requirement = UpdatePrewarmRunner.ownRequirement() else { return "prewarm: this app has no designated requirement" }
        switch UpdatePrewarmRunner.run(executable: staged.executable, arguments: UpdatePrewarm.arguments,
                                       environment: UpdatePrewarm.environment, requirement: requirement, timeout: 30, stop: stop) {
        case .exited(let status, let seconds):
            return String(format: "prewarm: the staged copy ran and exited %d in %.2f s", status, seconds)
        case .signalled(let signal, let seconds):
            return String(format: "prewarm: the staged copy ended by signal %d in %.2f s", signal, seconds)
        case .refused(let status):
            return "prewarm: refused, the staged copy is not signed as this app (\(status))"
        case .spawnFailed(let error):
            return "prewarm: could not start the staged copy (errno \(error))"
        case .timedOut:
            return "prewarm: the staged copy did not exit in 30 s and was killed"
        case .stopped:
            return "prewarm: the staged copy was killed at the install's limit"
        case .waitFailed(let error):
            return "prewarm: the staged copy's end was not seen (waitpid errno \(error)); killed"
        }
    }
}
