import AppKit
import Dispatch
import SidebarModel

/// Tab sleep when the Mac runs low on memory, and when it wakes.
///
/// macOS says when memory runs low (`DispatchSource.makeMemoryPressureSource`,
/// warning and critical). Tab sleep then does at once what its clock would
/// do hours later: the loaded tabs past the ten shown last
/// (`TabUnloadPolicy.pressureKeepRecent`) are asked to freeze, and the ones
/// shown longest ago are unloaded, a few at each step two seconds apart,
/// until macOS says pressure eased or the level's limit is reached
/// (`TabUnloadPolicy.pressureLimits`). Critical goes further. Every hold of
/// the clock's checks applies (on screen, sound, a call, a share, a device, a
/// site allowed to notify, a download, a question, unsaved changes, Keep),
/// and so does the person's Never for either. What slept stays asleep when
/// pressure eases, and wakes when it is shown. While memory stays low, the
/// five-minute check starts another pass.
///
/// Chromium reacts to memory pressure itself too (its own monitor purges
/// caches in every process); this adds the tabs, which only Darni knows.
///
/// Timers don't run while the Mac sleeps, so a tab due during the night
/// would wait for the next five-minute check: at wake
/// (`NSWorkspace.didWakeNotification`) the checks run at once.
extension BrowserViewModel {
    /// macOS said memory is at `level` (the watch, or a test). A rise starts a
    /// pass, or makes the running one go further from its next step; normal
    /// ends it. A fall from critical to a warning starts nothing: pressure is
    /// easing, and the five-minute check decides.
    func memoryPressureChanged(to level: MemoryPressureLevel, now: Date = Date()) {
        let previous = memoryPressureLevel
        memoryPressureLevel = level
        guard level != .normal else {
            if memoryPressurePass != nil { endMemoryPressurePass(.eased) }
            return
        }
        if var pass = memoryPressurePass {
            guard level > pass.level else { return }
            pass.level = level
            memoryPressurePass = pass
            tabSleepLog.write(TabFreezeJournal.memoryPressureRose(to: level))
            return
        }
        guard level > previous else { return }
        startMemoryPressurePass(level, now: now)
    }

    /// The five-minute check: memory is still low and no pass runs (the last
    /// one reached its limit or found nothing): another pass, with a new limit.
    func continueMemoryPressureIfStillLow(now: Date = Date()) {
        guard memoryPressurePass == nil, memoryPressureLevel > .normal else { return }
        startMemoryPressurePass(memoryPressureLevel, now: now)
    }

    private func startMemoryPressurePass(_ level: MemoryPressureLevel, now: Date) {
        memoryPressurePass = MemoryPressurePass(level: level)
        tabSleepLog.write(TabFreezeJournal.memoryPressureStarted(level))
        runMemoryPressureStep(now: now)
    }

    /// One step of the running pass: the policy's plan with the tabs as they
    /// are now. Freezing goes through the rule's request (`freeze`: Chromium
    /// keeps its own wait and reasons), unloading through the automatic
    /// unload's (`unloadEngine`, asking a page the engine won't discard, and
    /// never dropping one that asks to stay). Then the next step, or the end.
    @discardableResult
    func runMemoryPressureStep(now: Date = Date()) -> TabPressurePlan {
        guard var pass = memoryPressurePass, let limits = TabUnloadPolicy.pressureLimits(pass.level) else { return TabPressurePlan() }
        noteVisibleTabsShown(at: now)
        let plan = TabUnloadPolicy.pressurePlan(
            tabSleepCandidates(now: now), level: pass.level, freeze: tabFreezeThreshold, unload: tabUnloadThreshold, now: now,
            unloadsLeft: min(limits.unloadsPerStep, limits.unloadsPerPass - pass.unloaded)
        )
        for id in plan.freeze {
            guard let freezing = liveEngine(for: id) as? TabFreezing,
                  requestFreeze(id, freezing, byPerson: false, cause: .lowMemory, lowMemory: pass.level) else { continue }
            pass.frozen += 1
        }
        for id in plan.unload {
            guard let tab = store.tab(withID: id), let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab)) else { continue }
            pass.unloaded += 1
            if unloadEngine(engine, tabID: id, askingThePageIfRefused: true, cause: .lowMemory) {
                tabSleepLog.write(TabFreezeJournal.unloadedForLowMemory(id, level: pass.level))
            }
        }
        memoryPressurePass = pass
        if !plan.freeze.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.freezeObservationDelay) { [weak self] in self?.observeTabFreezes() }
        }
        if plan.unload.isEmpty {
            endMemoryPressurePass(.nothingLeft)
        } else if pass.unloaded >= limits.unloadsPerPass {
            endMemoryPressurePass(.limitReached)
        } else {
            let passID = pass.id
            scheduleMemoryPressureStep(TabUnloadPolicy.pressureStepInterval) { [weak self] in
                guard let self, self.memoryPressurePass?.id == passID else { return }
                self.runMemoryPressureStep()
            }
        }
        return plan
    }

    private func endMemoryPressurePass(_ end: MemoryPressurePassEnd) {
        guard let pass = memoryPressurePass else { return }
        memoryPressurePass = nil
        tabSleepLog.write(TabFreezeJournal.memoryPressureEnded(end, frozen: pass.frozen, unloaded: pass.unloaded))
    }

    /// The Mac woke: the checks the five-minute timer would run, now (its
    /// time doesn't pass while the Mac sleeps). The tabs on screen count as
    /// just shown; a tab hidden before the sleep counts the night as unseen.
    @discardableResult
    func systemDidWake(now: Date = Date()) -> (frozen: [Tab.ID], unloaded: [Tab.ID]) {
        let unloaded = runAutoUnload(now: now)
        let frozen = runAutoFreeze(now: now)
        tabSleepLog.write(TabFreezeJournal.wokeFromSleep(frozen: frozen.count, unloaded: unloaded.count))
        return (frozen, unloaded)
    }

    /// From startup until quit (`prepareForQuit`; again after a quit that
    /// didn't happen). Starting it again replaces the watch.
    func startTabSleepSystemWatch(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        stopTabSleepSystemWatch()
        tabSleepSystemWatch = TabSleepSystemWatch(
            center: center,
            onPressure: { [weak self] level in self?.memoryPressureChanged(to: level) },
            onWake: { [weak self] in self?.systemDidWake() }
        )
    }

    func stopTabSleepSystemWatch() {
        tabSleepSystemWatch?.stop()
        tabSleepSystemWatch = nil
    }
}

/// A memory pressure pass under way: its level (raised if pressure rises)
/// and what it did so far, counted against the level's limit.
struct MemoryPressurePass: Equatable {
    let id = UUID()
    var level: MemoryPressureLevel
    var frozen = 0
    /// Tabs the pass asked to unload (a page the engine won't discard is asked first, and may stay).
    var unloaded = 0
}

/// macOS's memory pressure source and wake notification, on the main queue,
/// handed on as tab sleep's events. Stopped, it hands on nothing.
final class TabSleepSystemWatch {
    private let center: NotificationCenter
    private var source: DispatchSourceMemoryPressure?
    private var wakeObserver: NSObjectProtocol?
    private let onPressure: (MemoryPressureLevel) -> Void
    private(set) var isStopped = false

    init(center: NotificationCenter, onPressure: @escaping (MemoryPressureLevel) -> Void, onWake: @escaping () -> Void) {
        self.center = center
        self.onPressure = onPressure
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        self.source = source
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            self?.handlePressure(source.data)
        }
        source.activate()
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in onWake() }
    }

    /// One event of the source (or a test's).
    func handlePressure(_ event: DispatchSource.MemoryPressureEvent) {
        guard !isStopped else { return }
        onPressure(MemoryPressureLevel(event))
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        source?.cancel()
        source = nil
        if let wakeObserver { center.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    deinit { stop() }
}
