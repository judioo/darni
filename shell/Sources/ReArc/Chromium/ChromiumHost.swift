#if REARC_CHROMIUM
import AppKit
import Foundation
import QuartzCore
import SidebarModel
import SwiftUI

/// Chromium-path process lifecycle (engine/docs/C-ABI.md "Linking and startup"):
/// configure before NSApplication exists, block in ReArcEngineRun on main,
/// build shell windows in `ready`, and exit with Run's result after shutdown.
enum ChromiumHost {
    /// Returns only when Chromium is unavailable (caller falls back to WebKit).
    @MainActor
    static func launch(_ options: EngineLaunchOptions) {
        LaunchTimeline.main = ProcessInfo.processInfo.systemUptime
        guard let reason = unavailableReason() else {
            // Before the engine reads them (RC-0.1.0-544/602 N-03, the environment half).
            for name in ChromiumLaunchArguments.environmentToClear(isRelease: ShippedBuild.isRelease(infoDictionary: Bundle.main.infoDictionary)) {
                unsetenv(name)
            }
            let keychain = ChromiumLaunchArguments.keychainMode(
                infoDictionary: Bundle.main.infoDictionary,
                isDebugBuild: ChromiumLaunchArguments.isDebugBuild
            )
            switch keychain {
            case .system:
                break
            case .devMock:
                ChromiumLog.info(
                    "DEVELOPMENT BUNDLE: \(ChromiumLaunchArguments.mockKeychainSwitch) is on; cookies and Safe Storage "
                        + "data are NOT protected by the macOS Keychain. Never ship this bundle."
                )
            case .devMockRefused:
                ChromiumLog.info(
                    "\(ChromiumLaunchArguments.devMockKeychainInfoKey) ignored: release builds always use the macOS Keychain"
                )
            case .verifyRefused:
                // ReArcMain refuses this bundle before it gets here; never the real Keychain, never the mock.
                StandardError.write("ReArc: \(VerifyCopyData.verificationModeRefusal)\n")
                exit(64)
            case .verifyMock:
                ChromiumLog.info(
                    "VERIFY COPY (\(BundleIdentity.verifyIdentifier)): \(ChromiumLaunchArguments.mockKeychainSwitch) is on, so the "
                        + "person's Safe Storage item is never read; cookies here are NOT protected by the macOS Keychain. Never ship this bundle."
                )
            }
            let arguments = ChromiumLaunchArguments.engineArguments(
                CommandLine.arguments,
                defaultUserDataDir: {
                    defaultUserDataDir(selfTest: options.selfTest || options.launchProbePath != nil || options.bench != nil).path
                },
                keychain: keychain
            )
            let runtime = ChromiumRuntime.shared
            // A release bundle being verified checked its throwaway profile when it parsed
            // the options; the profile is checked again just before the engine opens it, so
            // a folder filled in between is refused too (RC-0.1.0-602 F-03).
            if options.selfTest || options.launchProbePath != nil, ShippedBuild.isRelease(infoDictionary: Bundle.main.infoDictionary) {
                let refusal = ChromiumLaunchArguments.userDataDir(in: arguments).map { dir in ReleaseVerificationDataDir.refusal(dir).map { "\(dir): \($0)" } }
                    ?? "no --user-data-dir"
                if let refusal {
                    StandardError.write("ReArc: verification refused for \(refusal)\nSELFTEST FAIL: verification refused\n")
                    exit(64)
                }
            }
            // On a locked screen no window can become key and the run would fail partway; it
            // refuses to start and says why (SelfTestScreenGate).
            if options.selfTest, let refusal = SelfTestScreenGate.currentRefusal() {
                StandardError.write("ReArc: \(refusal)\n")
                print(refusal)
                fflush(stdout)
                exit(SelfTestScreenGate.refusedStatus)
            }
            if options.selfTest {
                let test = ChromiumSelfTest(runtime: runtime)
                runtime.onReady = { test.start() }
                if let dir = ChromiumLaunchArguments.userDataDir(in: arguments) {
                    ChromiumLaunchArguments.prepareSelfTestUserDataDir(URL(fileURLWithPath: dir, isDirectory: true))
                }
                // The cold launch for blocking is one restored tab and nothing else: no fixture
                // extensions and no client certificates, as a person's launch has none.
                let cold = SelfTestBlockingFixture.isColdLaunch(CommandLine.arguments)
                let extensions = cold ? [] : SelfTestExtensionFixture.write()
                // ABI 1.41's test-only certificate store needs the mock keychain; the real Keychain is never listed.
                var mutualTLS: [String] = []
                if cold {
                    test.mutualTLSNote = "the cold launch for blocking lists no client identities"
                } else if keychain == .devMock {
                    let (fixture, note) = SelfTestMutualTLS.start()
                    mutualTLS = fixture?.switches ?? []
                    test.mutualTLSNote = note
                } else if keychain == .verifyMock {
                    // The store is a debug engine's, and its fixture comes with a development bundle.
                    test.mutualTLSNote = "a verify copy lists no client identities (the test store belongs to development bundles)"
                } else {
                    test.mutualTLSNote = "the real-Keychain run lists no client identities"
                }
                let code = runtime.run(arguments: ChromiumLaunchArguments.selfTestArguments(arguments, extensionDirs: extensions.map(\.path))
                                           + mutualTLS,
                                       keychain: keychain, testSwitches: true)
                exit(test.exitCode(runResult: code))
            }
            if let bench = options.bench {
                // No self-test foreground switches: pages throttle as they do for users.
                // Only loopback names resolve, as in the self-test (the fixture server is 127.0.0.1).
                ChromiumBench.prepareLaunch()
                let runner = ChromiumBench(runtime: runtime, options: bench)
                if runtime.supportsEarlyWindow { runner.prepareLaunchChild() }
                runtime.onEarlyWindow = { runner.presentEarlyWindow() }
                runtime.onReady = { runner.start() }
                if let dir = ChromiumLaunchArguments.userDataDir(in: arguments) {
                    ChromiumLaunchArguments.prepareSelfTestUserDataDir(URL(fileURLWithPath: dir, isDirectory: true))
                }
                let code = runtime.run(arguments: ChromiumLaunchArguments.benchArguments(arguments), keychain: keychain,
                                       testSwitches: true)
                exit(runner.exitCode(runResult: code))
            }
            if let path = options.launchProbePath {
                let probe = ChromiumLaunchProbe(runtime: runtime, options: options, resultPath: path)
                runtime.onReady = { probe.start() }
                exit(probe.exitCode(runResult: runtime.run(arguments: arguments, keychain: keychain)))
            }
            // Links wait for the engine: the early window's model would open them in WebKit.
            ExternalLinkRouter.shared.hold()
            let shell = ChromiumShell(runtime: runtime)
            // Overlap JSON I/O/decoding with ChromeMain. Neither path waits on
            // the main queue: whichever finishes last starts the cached shell.
            let startup = ChromiumShellStartup(runtime: runtime, shell: shell)
            startup.prepare()
            runtime.onEarlyWindow = { startup.earlyWindow() }
            runtime.onReady = { startup.engineReady() }
            exit(runtime.run(arguments: arguments, keychain: keychain))
        }
        ReArcMain.unavailableChromium(options, reason: reason)
    }

    /// Chromium needs the app bundle layout with the embedded framework loaded.
    static func unavailableReason() -> String? {
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app" else {
            return "the executable is not running from an app bundle"
        }
        guard let frameworks = bundle.privateFrameworksURL,
              FileManager.default.fileExists(
                atPath: frameworks.appendingPathComponent("Chromium Framework.framework").path
              ) else {
            return "the bundle does not embed Chromium Framework.framework"
        }
        // Weak-linked: absent symbols mean the framework or its dylib closure failed to load.
        guard dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ReArcEngineConfigure") != nil else {
            return "Chromium Framework did not load (check the dylib closure next to the .app)"
        }
        return nil
    }

    static func defaultUserDataDir(selfTest: Bool) -> URL {
        let url: URL
        if selfTest {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rearc-selftest-\(ProcessInfo.processInfo.processIdentifier)")
        } else {
            url = ShellDataLocation.root.appendingPathComponent("Chromium", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Main-thread rendezvous: cached state and ABI readiness arrive independently.
/// With early_window (ABI 1.45) the cached window goes up before ready, from
/// inside ReArcEngineRun, where no main-queue turn runs: there the decode is
/// awaited on a semaphore (it takes 10–15 ms warm), never the main queue.
@MainActor
private final class ChromiumShellStartup {
    /// How long the early window waits for the sidebar decode; past it the
    /// window goes up at ready, as before.
    static let earlyWindowWait: TimeInterval = 0.25

    private let runtime: ChromiumRuntime
    private let shell: ChromiumShell
    private let loaded = PreparedStartupSlot()
    /// The model whose window went up early.
    private var earlyModel: BrowserViewModel?
    private var ready = false
    private var started = false

    init(runtime: ChromiumRuntime, shell: ChromiumShell) {
        self.runtime = runtime
        self.shell = shell
    }

    func prepare() {
        let file = SidebarFilePersistence.defaultFileURL
        let loaded = self.loaded
        DispatchQueue.global(qos: .userInitiated).async {
            loaded.fill(PreparedBrowserStartup.load(from: file))
            DispatchQueue.main.async { self.startIfReady() }
        }
    }

    func earlyWindow() {
        guard let prepared = loaded.wait(timeout: Self.earlyWindowWait) else {
            ChromiumLog.info("early window: sidebar not decoded within \(Int(Self.earlyWindowWait * 1000)) ms; the window waits for ready")
            return
        }
        // A first run opens on the sunrise, not on the browser.
        if FirstRunOnboarding.kind(isFirstRun: prepared.sidebar.isFirstRun) != nil { return }
        let model = ChromiumShell.makeModel(runtime: runtime, prepared: prepared)
        earlyModel = model
        shell.presentCachedWindow(model: model)
    }

    func engineReady() {
        ready = true
        startIfReady()
    }

    private func startIfReady() {
        guard ready, !started else { return }
        if let earlyModel {
            started = true
            shell.start(model: earlyModel)
        } else if let prepared = loaded.value {
            started = true
            shell.start(model: ChromiumShell.makeModel(runtime: runtime, prepared: prepared))
        }
    }
}

/// The worker's decode, readable from the main thread with or without a run loop.
private final class PreparedStartupSlot: @unchecked Sendable {
    private let lock = NSLock()
    private let filled = DispatchSemaphore(value: 0)
    private var stored: PreparedBrowserStartup?

    var value: PreparedBrowserStartup? { lock.withLock { stored } }

    func fill(_ prepared: PreparedBrowserStartup) {
        lock.withLock { stored = prepared }
        filled.signal()
    }

    func wait(timeout: TimeInterval) -> PreparedBrowserStartup? {
        if let value { return value }
        _ = filled.wait(timeout: .now() + timeout)
        return value
    }
}

/// The normal Chromium-path UI. There are no SwiftUI scenes on this path, so
/// the shell owns its NSWindows: any number of browser windows sharing one
/// `BrowserViewModel` (as the WebKit path's WindowGroup does), Little Arc
/// and private windows through `BrowserWindowPresenting` (the same
/// `LittleArcWindowView` / `PrivateWindowView` the WebKit scenes show).
/// Closing a window never quits; Quit does.
///
/// Window teardown order (C-ABI.md "Core callbacks and ownership"): every
/// Chromium host in a closing window detaches first, so a tab shown in several
/// windows hands its one live attachment to a surviving window before the
/// engine invalidates the closing one.
final class ChromiumShell: NSObject, BrowserWindowPresenting, NSWindowDelegate {
    private enum WindowRole {
        case browser(SidebarWindowID)
        case littleArc(LittleArcWindow.ID)
        case privateBrowsing(PrivateWindowModel)
        case devTools(Tab.ID)
    }

    private let runtime: ChromiumRuntime
    private var model: BrowserViewModel?
    private var windows: [ObjectIdentifier: (window: NSWindow, role: WindowRole)] = [:]
    /// Settings… (⌘,): ReArc's own window; Chromium's pages sit behind its buttons.
    private var settingsWindow: SettingsWindowController?
    private let menuKeyEquivalents = MenuKeyEquivalents()
    private var airTrafficControlWindow: NSWindow?
    private var aboutWindow: AboutWindowController?
    /// One never-shown window, with no page or user state. Consumed once.
    private var preparedLittleArcWindow: NSWindow?
    /// Set while a quit is in progress; a quit that undoes itself clears it.
    private var termination = ShellTermination()
    private var terminating: Bool { termination.isTerminating }
    /// The windows the quit in progress hid (`QuitWindows`).
    private var quitWindows = QuitWindows<ObjectIdentifier>()
    private var windowsHiddenByQuit: [ObjectIdentifier: NSWindow] = [:]
    /// The cached window is up (`presentCachedWindow`) and `ready` has not run.
    private var awaitingReady = false
    private var onboarding: FirstRunOnboarding?
    private let menuTarget = ChromiumMenuTarget()
    /// The tray's Chromium side; the controller only holds it weakly.
    private var downloadBackend: ChromiumDownloadBackend?
    /// Toolbar actions, popups, extension prompts, windows and tab requests (wave 27).
    private(set) var extensionHost: ChromiumExtensionHost?
    private(set) var debuggerSessions: ChromiumDebuggerSessions?
    private(set) var extensionTabGroups: ChromiumExtensionTabGroups?
    private(set) var devToolsHost: ChromiumDevToolsHost?
    /// The window showing the HTML-fullscreen page, the native state the
    /// shell wants for it (nil: leave it as the user has it), and the
    /// transition in progress.
    private weak var fullscreenWindow: NSWindow?
    private var wantsNativeFullscreen: Bool?
    private var fullscreenTransitioning = false
    private var userLeavingFullscreen = false
    /// The self-test and benches run this shell on a throwaway sidebar and
    /// must neither restore nor save the user's window session.
    private let autosavesFrames: Bool
    /// `start` brings ReArc forward; a background bench turns it off.
    var activatesOnStart = true
    /// Where the browser-window session is kept (nil: not kept).
    private let sessionFileURL: URL?
    private var sessionRecorder: WindowSessionRecorder?
    /// The session read at launch, until its windows are open.
    private var launchSession: WindowSessionSnapshot?
    private var launchSessionLoaded = false
    /// The browser window closed last: a window opened with none left goes there.
    private var lastClosedBrowserWindow: SavedBrowserWindow?
    /// Where a Little Darni window was last left: the next one opens there.
    let littleArcFrames: LittleArcFrameMemory

    /// AppKit's frame autosave name before the window session (read once, to
    /// migrate). A launch on `REARC_DATA_DIR` had its own.
    static var mainWindowFrameName: String { WindowFrameIsolation.name("ReArcChromiumMainWindow") }

    /// `sessionFile` overrides where the window session lives; by default it is
    /// `WindowSessionFile.defaultFileURL`, and nothing when `autosavesFrames` is off.
    init(runtime: ChromiumRuntime, autosavesFrames: Bool = true, sessionFile: URL? = nil) {
        self.runtime = runtime
        self.autosavesFrames = autosavesFrames
        self.sessionFileURL = sessionFile ?? (autosavesFrames ? WindowSessionFile.defaultFileURL : nil)
        // A launch that isn't the person's keeps it in the scratch domain (QD-06).
        self.littleArcFrames = LittleArcFrameMemory(defaults: autosavesFrames ? WindowFrameIsolation.frameDefaults : nil)
    }

    /// Loads the sidebar and names its first profile the owner of the startup
    /// Default directory (ABI 1.13; decided once, then persisted) before any
    /// tab exists. The model defers page/profile creation until the cached
    /// window chrome has committed.
    @MainActor
    static func makeModel(runtime: ChromiumRuntime, prepared: PreparedBrowserStartup? = nil) -> BrowserViewModel {
        let persistence = SidebarFilePersistence()
        let store = prepared.map { persistence.restoreStore(from: $0.sidebar) }
            ?? SidebarFilePersistence.loadStore(persistence: persistence)
        runtime.legacyDefaultOwner = store.profiles.first?.id
        let model = BrowserViewModel(store: store, persistence: persistence, preparedStartup: prepared, deferStartup: true)
        // The app's own model: its startup turns the two old video switches into the one choice, once.
        model.migratesSettingsOnStartup = true
        model.removeUnusedProfileAvatarImages()
        // Profile opens complete asynchronously; each gets this policy before its first tab.
        runtime.downloadDirectory = model.downloads.directory
        PerfSignposts.launchEvent("ModelLoaded")
        return model
    }

    /// early_window (ABI 1.45), from inside `ReArcEngineRun` before `ready`:
    /// orders front the browser window with the cached sidebar and commits it.
    /// No engine call is made, and services wait for `start(model:)` at ready.
    @MainActor
    func presentCachedWindow(model: BrowserViewModel) {
        precondition(self.model == nil)
        adopt(model)
        awaitingReady = true
        openBrowserWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    private func adopt(_ model: BrowserViewModel) {
        NSApp.setActivationPolicy(.regular)
        self.model = model
        // Until `start` gives the model the engine's command-bar services (security MS-13).
        model.searchSuggestionsHeld = true
        model.windowPresenter = self
        if ChromiumLog.traceEnabled {
            // Who moves the selection, for the self-test log.
            model.store.onSelectionChange = { [weak model] old, new in
                guard let store = model?.store else { return }
                func describe(_ id: UUID?) -> String {
                    guard let id else { return "nothing" }
                    if let tab = store.tab(withID: id) { return "'\(tab.title)' \(tab.kind) \(tab.url.absoluteString) \(id.uuidString.prefix(8))" }
                    if let split = store.split(withID: id) { return "split \(split.tabs.map(\.title)) \(id.uuidString.prefix(8))" }
                    return "item \(id.uuidString.prefix(8))"
                }
                let callers = Thread.callStackSymbols.dropFirst(2).prefix(7).map { line in
                    line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first.map(String.init) ?? line
                }
                ChromiumLog.trace("selection \(describe(old)) -> \(describe(new)) from \(callers.joined(separator: " < "))")
            }
        }
        // Before startup's first reading of 1Password's connection.
        model.onePasswordHelperPath = runtime.onePasswordHelperPath
    }

    /// At ready. `model` must come from `makeModel` (or name the Default owner
    /// itself first); after `presentCachedWindow` it must be the same model.
    @MainActor
    func start(model: BrowserViewModel) {
        // A swipe back on a link-opened tab with no history returns to its opener (TabOpeners).
        ChromiumHistorySwipe.openerReturn = .init(
            target: { [weak model] tab in model?.openerToReturnTo(from: tab) },
            perform: { [weak model] tab in model?.returnToOpener(from: tab) ?? false }
        )
        if let early = self.model {
            precondition(early === model)
        } else {
            adopt(model)
        }
        // Here, at ready, and not in `adopt`: the cached window adopts the model before
        // the engine has reported its capabilities, so there the check was always false
        // and Settings › Profiles had no search engine pop-up on an ordinary launch.
        if runtime.capabilities.searchEngines {
            model.searchEngineSettings = ChromiumSearchEngineSettings(source: runtime)
        }
        model.presentAirTrafficControl = { [weak self] in self?.presentAirTrafficControl() }
        if runtime.capabilities.perfMetrics {
            // Window › Task Manager lists the engine's processes; before ABI 1.44 it shows ReArc alone.
            model.taskManager.source = ChromiumTaskManagerSource(runtime: runtime, model: model)
            // The history's 60 s reading while the window is closed (Settings › Advanced; on by default).
            model.taskManager.engineDidAttach()
        }
        // The five-minute check closes pages nothing of Darni's holds any more (owner, 12-18:
        // "Leftover page" rows kept about 3 GB). The engine's own tools and the extensions'
        // pages are theirs, never leftovers (docs/releases/next/leftover-pages.md).
        model.livePages = { [runtime, weak model] in
            runtime.openPagesOutsideToolsAndExtensions(model?.extensions.backend as? ChromiumExtensionHost)
        }
        // Built-in ad and tracker blocking, when the engine has its calls (CONTENT-BLOCKING.md §5).
        ChromiumContentBlockingEngine.attach(to: model, runtime: runtime)
        ChromiumWebsiteDarkModeEngine.attach(to: model, runtime: runtime)
        // Settings › Profiles › Passkeys on This Mac, in a launch that may reach real ones.
        ChromiumLocalPasskeyEngine.attach(to: model, runtime: runtime)
        ChromiumHostSites.attach(runtime: runtime)
        // With the engine's suffix list at hand: a file's script boost scoped to a public suffix goes off.
        model.switchOffFileScriptBoostsScopedToASuffix()
        // And every tab's boost plan is made again with it (a plan refused before the names came).
        model.siteNamesArrived()
        model.presentSettings = { [weak self] pane in MainActor.assumeIsolated { self?.presentSettings(pane) } }
        model.onShortcutOverridesChanged = { [weak self, weak model] in
            guard let self, let model, let menu = NSApp.mainMenu else { return }
            self.menuKeyEquivalents.apply(model.shortcutOverrides, to: menu)
        }
        model.appIcon.apply()
        model.profileKeepsDataOnDelete = { [runtime] id in runtime.keepsDataOnDelete(id) }
        model.onProfileDeleted = { [weak self, runtime] id, littleArcs in
            // EngineHost already dropped the profile's engines. Its private windows and
            // Little ReArc windows close first (their off-the-record children must go
            // before the parent); the store already forgot the Little ReArcs (S-07).
            self?.closePrivateWindows(parent: id)
            littleArcs.forEach { self?.dismissLittleArcWindow($0) }
            runtime.scheduleDataRemoval(for: id)
            runtime.closeProfile(.persistent(id), force: true) { status, cancelled in
                ChromiumLog.info("deleted profile \(id): engine close \(status.rearcName) cancelled=\(cancelled)")
            }
        }
        model.onPrivateSessionEnded = { [runtime] last in
            guard let engine = last.engine as? ChromiumEngine else { return }
            // The session's last window keeps its engines (every tab's, with its lease and
            // contexts) alive until the off-the-record profile close has completed: the
            // completion holds the window.
            runtime.closeProfile(engine.profileKey, force: true) { status, cancelled in
                ChromiumLog.info("private session ended: \(engine.profileKey) closed \(status.rearcName) "
                    + "cancelled=\(cancelled) (window \(last.id))")
            }
        }
        runtime.onAdoptedTab = { [weak self] event in
            self?.adopt(event) ?? false
        }
        runtime.onEngineClosedTab = { [weak self, weak model] engine, close in
            // The shell's own closes are settled by whoever asked for them.
            guard close.isTheModelsToSettle else { return }
            // After the engine's own callback has unwound: the last tab closes its window and
            // with it the session's profile, which the engine refuses from inside an event.
            // Meanwhile the engine's tab stays closed, whatever its view or a queued load asks.
            DispatchQueue.main.async {
                guard let self, !self.terminating else { return }
                model?.pageClosed(engine, close)
            }
        }
        if runtime.capabilities.downloads {
            let backend = ChromiumDownloadBackend(runtime: runtime, controller: model.downloads)
            backend.install()
            downloadBackend = backend
            // Keep and Discard are native from ABI 1.24; older engines review on chrome://downloads.
            if !runtime.capabilities.dangerousDownloads {
                model.downloads.canReviewDangerous = runtime.capabilities.webUIDailyPages
                model.downloads.reviewDangerousPage = { [weak model] in model?.openBrowserPage(.downloads) }
            }
        }
        model.commandBarServices = ChromiumCommandBarServices(runtime: runtime)
        model.searchSuggestionsHeld = false
        let extensionHost = ChromiumExtensionHost(runtime: runtime, model: model)
        extensionHost.install()
        self.extensionHost = extensionHost
        // Darni.sdef's commands (Allow other apps to control Darni; off until the person turns it on).
        let scripting = ScriptingController(model: model)
        model.scripting = scripting
        model.pinnedNativeHosts = runtime.pinnedNativeHosts
        // DB-01: the engine's debugger sessions mark the tabs they control.
        let debuggerSessions = ChromiumDebuggerSessions(model: model, runtime: runtime)
        debuggerSessions.install()
        self.debuggerSessions = debuggerSessions
        // tab/116: extensions' tab groups shown as Darni tab groups.
        let extensionTabGroups = ChromiumExtensionTabGroups(model: model, runtime: runtime)
        extensionTabGroups.install()
        self.extensionTabGroups = extensionTabGroups
        ScriptingController.current = scripting
        let devToolsHost = ChromiumDevToolsHost(runtime: runtime, model: model)
        devToolsHost.install()
        self.devToolsHost = devToolsHost
        if runtime.capabilities.autofillSuggestions {
            // "Manage…" in the suggestions: Chromium's settings page for the product, as a tab.
            runtime.onAutofillSettings = { [weak model] url, _ in model?.openPageInNewTab(url, title: "Settings") }
        }
        if runtime.capabilities.passwordLeakDetection {
            // The self-test sets its own choice first (off: no sign-in reaches Google's leak service).
            if runtime.leakDetectionPreference.explicitChoice == nil { runtime.leakDetectionPreference = .load(from: .standard) }
            runtime.openPersistentEngineProfiles.forEach(runtime.applyLeakDetectionPreference(profile:))
        }
        if runtime.capabilities.pictureInPicture {
            runtime.onPictureInPictureBackToTab = { [weak self, weak model] engine in
                MainActor.assumeIsolated {
                    model?.revealTab(showing: engine)
                    let window = engine.leaseHolder?.window ?? self?.browserWindows.first
                    window?.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
        // Settings' "Warn if passwords are exposed in a data breach" (audit F-09).
        runtime.onCredentialLeak = { [weak model] origin in
            let site = BrowserViewModel.displaySite(origin)
            model?.showToast("A password you used on \(site) appeared in a data breach. Change it now.",
                             systemImage: "exclamationmark.shield.fill", duration: 12)
        }
        if runtime.capabilities.htmlFullscreen {
            runtime.onFullscreenEvent = { [weak self] event in
                MainActor.assumeIsolated { self?.handleFullscreen(event) }
            }
        }
        if runtime.capabilities.keyEquivalentEvents {
            // A key the page did not take runs the menu's shortcut (ShortcutRouter).
            model.shortcutRouter.awaitsPageVerdicts = true
            runtime.onKeyEquivalent = { [weak self, weak model] event in
                let devTools = self.map { $0.runtime.devToolsFrontends.contains(event.tabID) || $0.runtime.devToolsToolboxes.contains(event.tabID) } ?? false
                model?.shortcutRouter.pageVerdict(
                    keyCode: event.keyCode, modifiers: ShortcutRouter.modifiers(of: event.modifiers), consumed: event.consumed,
                    promptsAgain: !devTools)
            }
        }
        runtime.onTerminateRequested = { [weak self, weak model] in
            // Saved before any window closes, so quitting keeps them all; then
            // the windows go at once and the engine closes the pages behind them.
            if self?.termination.begin() == true {
                MainActor.assumeIsolated {
                    self?.finishWindowSession()
                    self?.hideWindowsForQuit()
                }
            }
            // The Task Manager's 60 s reading stops with the engine.
            MainActor.assumeIsolated { model?.taskManager.engineDidDetach() }
            model?.prepareForQuit()
        }
        runtime.onTerminateCancelled = { [weak self, weak model] in
            // ReArc keeps running: windows open, the session records and the timers run again.
            self?.termination.cancel()
            // Tabs the quit closed before a page said Stay are gone for good: their rows are settled.
            model?.settleClosedPages()
            MainActor.assumeIsolated {
                self?.revealWindowsHiddenByQuit()
                self?.resumeWindowSession()
                if self?.runtime.capabilities.perfMetrics == true { model?.taskManager.engineDidAttach() }
            }
            model?.resumeAfterCancelledQuit()
        }
        runtime.onShutdownAbandoned = { [weak model] in
            // The process ends without the engine's completion; what changed during the wait is kept.
            model?.prepareForQuit()
        }
        let mainMenu = makeMainMenu(model: model)
        menuKeyEquivalents.apply(model.shortcutOverrides, to: mainMenu)
        NSApp.mainMenu = mainMenu
        ApplicationDockMenuHook.install { [weak self, weak model] in
            model?.dockMenu(newWindow: { self?.openBrowserWindow() })
        }
        if awaitingReady {
            // The cached window is up; the services it deferred start now.
            awaitingReady = false
            DispatchQueue.main.async { [weak model] in model?.finishStartup() }
        } else {
            openBrowserWindow()
        }
        // The launch window's saved siblings open behind it once the engine is up.
        DispatchQueue.main.async { [weak self] in self?.restoreOtherSessionWindows() }
        // In this same turn, so the first window is put away before it is ever drawn.
        if let kind = FirstRunOnboarding.forLaunch(model) { runOnboarding(kind) } else { model.reopenImportAfterRelaunchIfAsked() }
        // After the onboarding has started: a resumed first run's queue waits
        // under the sunrise (`holdExtensionFeedback`) instead of installing there.
        model.installPendingExtensions()
        ExternalLinkRouter.shared.attach(model)
        ExternalLinkRouter.shared.release()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        if activatesOnStart { NSApp.activate(ignoringOtherApps: true) }
        DispatchQueue.main.async { [weak self] in self?.prepareLittleArcWindow() }
    }

    /// The sunrise: on a first run, or Help › Watch the Sunrise Again.
    @MainActor
    func runOnboarding(_ kind: FirstRunOnboarding.Kind) {
        guard let model, onboarding == nil, !terminating else { return }
        let onboarding = FirstRunOnboarding(kind: kind, model: model) { [weak self] in self?.browserWindows ?? [] }
        self.onboarding = onboarding
        onboarding.start { [weak self] in self?.onboarding = nil }
    }

    @MainActor
    private func prepareLittleArcWindow() {
        guard model != nil, !terminating, preparedLittleArcWindow == nil else { return }
        preparedLittleArcWindow = makeWindow(
            size: LittleArcWindowView.defaultSize(within: NSScreen.main?.visibleFrame.size), title: "Little Darni",
            content: NSHostingView(rootView: AnyView(Color.clear))
        )
        preparedLittleArcWindow?.isExcludedFromWindowsMenu = true
    }

    /// Dock click / app switch with no windows left: reopen a browser window.
    @MainActor
    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        reopenIfNoWindows()
    }

    @MainActor
    func reopenIfNoWindows() {
        // The onboarding hides the browser windows and shows its own, untracked one;
        // coming back to the app mid-onboarding is not "no windows left".
        guard !terminating, onboarding == nil, !windows.values.contains(where: { $0.window.isVisible }) else { return }
        openBrowserWindow()
    }

    var browserWindows: [NSWindow] {
        windows.values.compactMap { if case .browser = $0.role { return $0.window } else { return nil } }
    }

    var browserWindowCount: Int { browserWindows.count }

    /// The per-window sidebar identity of a browser window.
    func sidebarWindowID(of window: NSWindow) -> SidebarWindowID? {
        if case .browser(let id) = windows[ObjectIdentifier(window)]?.role { return id } else { return nil }
    }

    var windowCount: Int { windows.count }

    // MARK: Windows

    /// A browser window made with no placement of its own (the first one with nothing saved).
    static let defaultBrowserWindowSize = NSSize(width: 1280, height: 820)

    /// A browser window. The first one with none open goes where the saved
    /// session's key window was (or the last closed one); a new one beside
    /// others takes the frame of the browser window it is opened from, stepped
    /// (`BrowserWindowOpening`, `NewWindowPlacement`).
    /// `saved` places it explicitly, with its ReArc space and macOS desktop;
    /// `below` orders it in behind that window instead of making it key.
    @MainActor
    @discardableResult
    func openBrowserWindow(restoring saved: SavedBrowserWindow? = nil, below: NSWindow? = nil) -> NSWindow? {
        guard let model, !terminating else { return nil }
        let first = browserWindowCount == 0
        let saved = saved ?? (first ? firstWindowPlacement() : nil)
        let windowID = SidebarWindowID()
        let spaceID = saved.flatMap { model.store.restoredSpaceID(saved: $0.spaceID, profileID: $0.profileID) }
        // Registered before the view exists, so its first frame shows its own space.
        if let spaceID { model.store.registerWindow(windowID, spaceID: spaceID) }
        // A restored window keeps its sidebar mode; a new one takes the key window's,
        // and its sidebar shown or hidden as that window has it (⌘S is not saved).
        model.openSidebarMode(for: windowID, restoring: saved.map { $0.sidebarMode ?? .full })
        let hosting = NSHostingView(rootView: BrowserView(model: model, windowID: windowID, initialSpaceID: spaceID))
        // The window's limits are fixed: with the default sizing options every
        // SwiftUI update measured the whole tree for its minimum size, the
        // Library's rows included (~40 ms per update at 39,413 downloads).
        hosting.sizingOptions = []
        let window = makeWindow(size: Self.defaultBrowserWindowSize, title: "Darni", content: hosting)
        window.contentMinSize = BrowserView.minimumSize
        // A restored window and the first one are placed as before. Any other new window
        // (File › New Window, the Dock menu, Open Link in New Window) takes the frame of the
        // browser window it is opened from: it was made 1280x820 beside a window of any size.
        let opening = BrowserWindowOpening.resolve(
            hasSavedPlacement: saved != nil, isFirst: first,
            source: NewWindowPlacement.sourceWindow(key: NSApp.keyWindow, ordered: NSApp.orderedWindows, browserWindows: self.browserWindows)
                .map(NewWindowPlacement.source),
            mainScreen: NSScreen.main?.visibleFrame)
        switch opening {
        case .restored:
            // Placed before the first order-in: the early window goes up where it was, with no jump.
            if let saved { window.applySavedPlacement(saved) }
        case .first:
            // A self-test run keeps it clear of Notification Centre's alerts (RC 2103).
            if SelfTestWindowPlacement.isRequested(ProcessInfo.processInfo.arguments),
               let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                window.setFrame(SelfTestWindowPlacement.firstWindowFrame(size: window.frame.size, visible: visible,
                                                                         minimum: BrowserView.minimumSize), display: false)
            } else {
                window.center()
            }
        case .beside(let placement):
            NewWindowPlacement.apply(placement, to: window)
        case .cascade:
            cascade(window, offset: 0)
        }
        track(window, .browser(windowID))
        if let below {
            window.order(.below, relativeTo: below.windowNumber)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        if let saved { window.traceRestoredOrder(saved, below: below) }
        sessionRecorderIfNeeded()?.observe(window)
        if saved?.isFullScreen == true { restoreFullScreen(window) }
        // Opened from a browser window in macOS full screen: full screen too.
        if case .beside(let placement) = opening, placement.entersFullScreen { restoreFullScreen(window) }
        if first {
            PerfSignposts.launchEvent("WindowOrderedFront")
            // Commit the cached chrome before services create any page engines.
            // Either ABI ready has run (named profiles/pages may still be cold),
            // or this is the early window and Chromium is still starting.
            window.displayIfNeeded()
            CATransaction.flush()
            LaunchTimeline.cachedChromeCommitted = ProcessInfo.processInfo.systemUptime
            PerfSignposts.launchEvent("CachedChromeCommitted")
            if awaitingReady {
                // The probe's display link needs the main run loop, which Chromium holds until ready.
                if PresentationProbe.shared.isEnabled, let committed = LaunchTimeline.cachedChromeCommitted {
                    LaunchTimeline.earlyFrameClock.start(after: committed, screen: window.screen ?? NSScreen.main)
                }
            } else {
                DispatchQueue.main.async { [weak model] in model?.finishStartup() }
            }
        }
        return window
    }

    /// A private window (`BrowserViewModel.openPrivateWindow`). A window with a
    /// sidebar of private tabs is a browser window in its own right: the frame
    /// of the window it was opened from (`PrivateWindowPlacement`), the
    /// sidebar under the title bar. A popup a private page opened shows its
    /// one page under a standard title bar, at the popup size. Every tab's
    /// engine is on the session's off-the-record profile.
    func presentPrivateWindow(_ privateWindow: PrivateWindowModel) {
        MainActor.assumeIsolated {
            guard let model, !terminating else { return }
            // Taken here, before the window's view can: the frame is set before the first order-in.
            let placement = privateWindow.takePlacement()
            let window: NSWindow
            if privateWindow.opening == .page {
                let hosting = NSHostingView(rootView: PrivateBrowserWindowView(model: model, window: privateWindow))
                // Fixed limits, as a browser window's: no measuring of the tree for its minimum size.
                hosting.sizingOptions = []
                window = makeWindow(size: NSSize(width: 1280, height: 820), title: "Private Window", content: hosting)
                window.contentMinSize = PrivateBrowserWindowView.minimumSize
            } else {
                window = makeWindow(
                    size: PrivateWindowPlacement.popupSize,
                    title: "Private Window",
                    content: NSHostingView(rootView: PrivateWindowView(model: model, window: privateWindow))
                )
                // PrivateWindowView has its own header below a standard title bar.
                window.styleMask.remove(.fullSizeContentView)
                window.titlebarAppearsTransparent = false
                window.titleVisibility = .visible
            }
            if let placement {
                NewWindowPlacement.apply(placement, to: window)
            } else {
                cascade(window, offset: 30)
            }
            track(window, .privateBrowsing(privateWindow))
            window.makeKeyAndOrderFront(nil)
            if placement?.entersFullScreen == true { restoreFullScreen(window) }
        }
    }

    private func closePrivateWindows(parent: Profile.ID) {
        for entry in windows.values {
            if case .privateBrowsing(let privateWindow) = entry.role, privateWindow.parentProfileID == parent {
                closeWindow(entry.window)
            }
        }
    }

    private func cascade(_ window: NSWindow, offset: CGFloat) {
        if let key = NSApp.keyWindow {
            // The new window's own cascade, not the key window's: cascadeTopLeft
            // moves its receiver, so `key.cascadeTopLeft` shifted the browser
            // window under every new Little Arc.
            let from = NSPoint(x: key.frame.minX + offset, y: key.frame.maxY - offset)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: from))
        } else {
            window.center()
        }
    }

    func presentLittleArcWindow(_ id: LittleArcWindow.ID, inFront: Bool) {
        MainActor.assumeIsolated {
            if let existing = window(forLittleArc: id) {
                showLittleArcWindow(existing, inFront: inFront)
                return
            }
            guard let model, !terminating else { return }
            let window: NSWindow
            if let prepared = preparedLittleArcWindow,
               let host = prepared.contentView as? NSHostingView<AnyView> {
                preparedLittleArcWindow = nil
                host.rootView = AnyView(LittleArcWindowView(model: model, windowID: id).id(id))
                window = prepared
                window.isExcludedFromWindowsMenu = false
            } else {
                window = makeWindow(
                    size: LittleArcWindowView.defaultSize(within: NSScreen.main?.visibleFrame.size), title: "Little Darni",
                    content: NSHostingView(rootView: LittleArcWindowView(model: model, windowID: id))
                )
            }
            placeLittleArcWindow(window)
            track(window, .littleArc(id))
            showLittleArcWindow(window, inFront: inFront)
            DispatchQueue.main.async { [weak self] in self?.prepareLittleArcWindow() }
        }
    }

    /// Where the last Little Darni window was left, stepped off any window
    /// already there; with nothing remembered (or its screen gone), the cascade.
    @MainActor
    private func placeLittleArcWindow(_ window: NSWindow) {
        let occupied = windows.values.compactMap { entry -> NSRect? in
            if case .littleArc = entry.role, entry.window.isVisible { return entry.window.frame } else { return nil }
        }
        if let frame = LittleArcWindowPlacement.frame(remembered: littleArcFrames.frame,
                                                      screens: NSScreen.screens.map(\.visibleFrame), occupied: occupied) {
            window.setFrame(frame, display: false)
        } else {
            cascade(window, offset: 40)
        }
    }

    private func rememberIfLittleArc(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              case .littleArc = windows[ObjectIdentifier(window)]?.role else { return }
        MainActor.assumeIsolated {
            if !window.inLiveResize { littleArcFrames.remember(window) }
        }
    }

    func windowDidMove(_ notification: Notification) { rememberIfLittleArc(notification) }
    func windowDidResize(_ notification: Notification) { rememberIfLittleArc(notification) }
    func windowDidEndLiveResize(_ notification: Notification) { rememberIfLittleArc(notification) }

    /// In front and key, or behind the app's frontmost window without taking
    /// the keyboard (a window an extension made by itself, FX-02).
    @MainActor
    private func showLittleArcWindow(_ window: NSWindow, inFront: Bool) {
        LittleArcWindowOrdering.show(window, inFront: inFront,
                                     behind: LittleArcWindowOrdering.frontWindow(among: NSApp.orderedWindows, except: window))
    }

    @MainActor
    func presentAirTrafficControl() {
        guard let model, !terminating else { return }
        if let window = airTrafficControlWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = AirTrafficControlWindow.make(model: model)
        airTrafficControlWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    /// ReArc › About ReArc. Its links open in a new tab of the frontmost browser window.
    @MainActor
    func presentAbout() {
        guard let model, !terminating else { return }
        if aboutWindow == nil {
            aboutWindow = AboutWindowController(center: .shared) { [weak self] url in
                if BrowserInternalPage.credits.isShown(by: url) {
                    if BrowserInternalPage.credits.isAvailable(engine: model.engineHost.navigationSchemes) {
                        model.openBrowserPage(.credits)
                    } else {
                        model.openInNewTab(URL(string: "https://github.com/judioo/rearc")!)
                    }
                } else {
                    model.openInNewTab(url)
                }
                self?.browserWindows.first(where: \.isVisible)?.makeKeyAndOrderFront(nil)
            }
        }
        aboutWindow?.present()
    }

    @MainActor
    func presentSettings(_ pane: SettingsPane?) {
        guard let model, !terminating else { return }
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(model: model) { [weak self] in self?.settingsCapabilities() ?? SettingsCapabilities() }
        }
        settingsWindow?.show(pane)
    }

    /// The Settings window (the self-test walks it).
    var settingsWindowForTesting: NSWindow? { settingsWindow?.window }

    /// Rows the engine backs: automatic PiP and Chrome's password leak check.
    func settingsCapabilities() -> SettingsCapabilities {
        let runtime = runtime
        return SettingsCapabilities(
            pictureInPicture: runtime.capabilities.pictureInPicture,
            passwordLeakCheck: runtime.capabilities.passwordLeakDetection ? Binding(
                get: { runtime.leakDetectionEnabled },
                set: { runtime.setLeakDetectionForAllProfiles($0) }
            ) : nil,
            safeBrowsingStatus: {
                SafeBrowsingStatus.evaluate(
                    configured: runtime.safeBrowsingAvailable, userDataDir: runtime.userDataDir,
                    engineRunning: runtime.readyAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
            }
        )
    }

    func presentDevToolsWindow(for tabID: Tab.ID) {
        MainActor.assumeIsolated {
            if let existing = window(forDevTools: tabID) {
                existing.makeKeyAndOrderFront(nil)
                return
            }
            guard let model, !terminating else { return }
            let title = model.store.tab(withID: tabID).map { "Developer Tools – \($0.displayTitle)" } ?? "Developer Tools"
            let window = makeWindow(
                size: NSSize(width: 900, height: 620),
                title: title,
                content: NSHostingView(rootView: DevToolsWindowView(model: model, tabID: tabID))
            )
            window.styleMask.remove(.fullSizeContentView)
            window.titlebarAppearsTransparent = false
            window.titleVisibility = .visible
            cascade(window, offset: 30)
            track(window, .devTools(tabID))
            window.makeKeyAndOrderFront(nil)
        }
    }

    func dismissDevToolsWindow(for tabID: Tab.ID) {
        guard let window = window(forDevTools: tabID) else { return }
        // Docking back: the window goes without closing the frontend.
        windows[ObjectIdentifier(window)] = nil
        closeWindow(window)
    }

    func window(forDevTools tabID: Tab.ID) -> NSWindow? {
        windows.values.first { if case .devTools(tabID) = $0.role { return true } else { return false } }?.window
    }

    func dismissLittleArcWindow(_ id: LittleArcWindow.ID) {
        window(forLittleArc: id).map(closeWindow)
    }

    func presentBrowserWindow() {
        MainActor.assumeIsolated { _ = openBrowserWindow() }
    }

    /// ⌘W in a browser window with nothing selected: closed as File › Close Window closes it.
    /// Only when that window is the key one: ⌘W from a panel, a sheet or the sunrise over an
    /// empty browser window (`CloseShortcutTarget` leaves those to "the tab behind") closes nothing.
    func closeBrowserWindow(_ id: SidebarWindowID?) {
        let browsers = browserWindows
        let match = id.flatMap { id in browsers.first { sidebarWindowID(of: $0) == id } }
            ?? browsers.first { $0.isKeyWindow } ?? (browsers.count == 1 ? browsers.first : nil)
        guard let match, EmptyWindowClose.allows(keyWindow: NSApp.keyWindow, browserWindow: match) else { return }
        closeWindow(match)
    }

    func focusBrowserWindow(_ id: SidebarWindowID) {
        let match = windows.values.first { if case .browser(id) = $0.role { return true } else { return false } }
        guard let window = match?.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func window(forLittleArc id: LittleArcWindow.ID) -> NSWindow? {
        windows.values.first { if case .littleArc(id) = $0.role { return true } else { return false } }?.window
    }

    /// The frontmost ordinary window by AppKit's order, which does not wait for the app to
    /// be active or for a new window's view to report in. A sheet or a child window counts
    /// as the window it hangs off (`NSWindow.ownerChain`). Nil while the onboarding is up or
    /// the app is quitting.
    func frontWindow() -> FrontWindow? {
        // The onboarding hides the browser windows and has the screen: none of them is brought forward.
        guard onboarding == nil, !terminating else { return nil }
        return MainActor.assumeIsolated {
            guard let front = LittleArcWindowOrdering.frontWindow(among: NSApp.orderedWindows) else { return .other }
            // The nearest window of the shell's own that the front one is or hangs off.
            switch front.ownerChain.lazy.compactMap({ self.windows[ObjectIdentifier($0)]?.role }).first {
            case .browser(let id): return .browser(id)
            case .littleArc(let id): return .littleArc(id)
            case .privateBrowsing, .devTools, nil: return .other
            }
        }
    }

    /// Programmatic close: detach first, then close (no shouldClose round trip).
    func closeWindow(_ window: NSWindow) {
        ChromiumHostView.dismantleAll(in: window)
        window.close()
    }

    private func makeWindow(size: NSSize, title: String, content: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = title
        window.tabbingMode = .disallowed
        window.contentView = content
        window.delegate = self
        return window
    }

    private func closeShortcutTarget(_ window: NSWindow) -> CloseShortcutTarget {
        CloseShortcutTarget.resolve(keyWindow: window) { [windows] in
            if case .browser = windows[ObjectIdentifier($0)]?.role { true } else { false }
        }
    }

    private func track(_ window: NSWindow, _ role: WindowRole) {
        windows[ObjectIdentifier(window)] = (window, role)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Detach before the close begins, ahead of the engine's own will-close observer.
        ChromiumHostView.dismantleAll(in: sender)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Every window of the shell, one that never showed a page included: no host attaches in it from here.
        runtime.noteWindowClosed(window)
        guard let entry = windows[ObjectIdentifier(window)] else { return }
        if case .littleArc = entry.role, !terminating { MainActor.assumeIsolated { littleArcFrames.remember(window) } }
        if case .browser(let windowID) = entry.role, !terminating {
            MainActor.assumeIsolated {
                lastClosedBrowserWindow = sessionRecorder?.record(window, isKey: false, space: model?.store.focusedSpace(in: windowID),
                                                                  sidebarMode: model?.sidebarMode(in: windowID))
            }
        }
        windows[ObjectIdentifier(window)] = nil
        MainActor.assumeIsolated {
            sessionRecorder?.forget(window)
            if !terminating { sessionRecorder?.changed() }
        }
        ChromiumHostView.dismantleAll(in: window)
        // Quitting keeps Little Arc records for restore, and engine shutdown owns
        // every profile; a user close archives the record or ends the private session.
        guard !terminating else { return }
        if case .privateBrowsing(let privateWindow) = entry.role {
            model?.privateWindowClosed(privateWindow.id)
        }
        if case .devTools(let tabID) = entry.role {
            model?.devToolsWindowClosed(for: tabID)
        }
        DispatchQueue.main.async {
            // Tears down the SwiftUI hierarchy (onDisappear runs, engines drop).
            window.contentView = nil
        }
    }

    // MARK: Window session (docs/WINDOW-RESTORE.md)

    @MainActor
    private func sessionRecorderIfNeeded() -> WindowSessionRecorder? {
        guard let sessionFileURL else { return nil }
        if let sessionRecorder { return sessionRecorder }
        let recorder = WindowSessionRecorder(fileURL: sessionFileURL) { [weak self] in
            MainActor.assumeIsolated {
                // Until the launch's other windows are open, a save would drop them.
                guard let self, self.launchSession == nil else { return nil }
                return self.windowSession()
            }
        }
        sessionRecorder = recorder
        // ⇧⌘S is part of a window's record.
        model?.onSidebarModeChange = { [weak recorder] in recorder?.changed() }
        return recorder
    }

    /// The saved session, read once per launch: the window file, else the
    /// frame AppKit autosaved before it existed.
    @MainActor
    private func loadLaunchSession() -> WindowSessionSnapshot? {
        guard !launchSessionLoaded else { return launchSession }
        launchSessionLoaded = true
        guard let sessionFileURL else { return nil }
        if let saved = WindowSessionFile.load(from: sessionFileURL) {
            launchSession = saved
        } else if sessionFileURL == WindowSessionFile.defaultFileURL,
                  let string = WindowFrameIsolation.frameDefaults.string(forKey: WindowFrameIsolation.frameKey(Self.mainWindowFrameName)),
                  let legacy = SavedBrowserWindow(appKitFrameString: string) {
            launchSession = WindowSessionSnapshot(windows: [legacy])
        }
        if model?.restoresWindows == false { launchSession = launchSession?.launchWindowOnly }
        return launchSession
    }

    /// Where the first window with none open goes: at launch the session's key
    /// window, later the one closed last.
    @MainActor
    private func firstWindowPlacement() -> SavedBrowserWindow? {
        if !launchSessionLoaded { return loadLaunchSession()?.launchWindow }
        return lastClosedBrowserWindow
    }

    /// At ready: the other saved windows, each behind the one before it, so the
    /// launch window stays key and the z-order comes back.
    @MainActor
    private func restoreOtherSessionWindows() {
        guard let session = launchSession, !terminating else { return }
        launchSession = nil
        var above = browserWindows.first
        for saved in session.otherWindows {
            guard let window = openBrowserWindow(restoring: saved, below: above) else { break }
            above = window
        }
    }

    /// Re-enters full screen once the window is up, unless AppKit's restored
    /// state already did.
    @MainActor
    private func restoreFullScreen(_ window: NSWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + NewWindowPlacement.fullScreenDelay) { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window, !self.terminating,
                      self.sessionRecorder?.transitioning.contains(ObjectIdentifier(window)) != true else { return }
                // Visible and not in full screen already: as a new private window's.
                NewWindowPlacement.enterFullScreen(window)
            }
        }
    }

    /// The browser windows now, front to back; the key one is the store's key window.
    @MainActor
    func windowSession() -> WindowSessionSnapshot {
        let order = NSApp.orderedWindows.enumerated().reduce(into: [ObjectIdentifier: Int]()) { $0[ObjectIdentifier($1.element)] = $1.offset }
        let entries = windows.values.compactMap { entry -> (NSWindow, SidebarWindowID)? in
            if case .browser(let id) = entry.role { return (entry.window, id) } else { return nil }
        }.sorted { (order[ObjectIdentifier($0.0)] ?? .max) < (order[ObjectIdentifier($1.0)] ?? .max) }
        let keyID = model?.store.keyWindowID
        let hasKey = entries.contains { $0.1 == keyID }
        let saved = entries.enumerated().compactMap { index, entry in
            sessionRecorder?.record(entry.0, isKey: hasKey ? entry.1 == keyID : index == 0,
                                    space: model?.store.focusedSpace(in: entry.1), sidebarMode: model?.sidebarMode(in: entry.1))
        }
        return WindowSessionSnapshot(windows: saved, lastClosed: lastClosedBrowserWindow)
    }

    /// Writes the session now (quit, and the self-test's save path).
    @MainActor
    func saveWindowSession() {
        sessionRecorderIfNeeded()?.saveNow()
    }

    @MainActor
    private func finishWindowSession() {
        sessionRecorder?.finish()
        sessionRecorder = nil
    }

    /// The quit starts: every window goes, and the Dock icon and the menu bar
    /// with them (an accessory app), as Chrome and Arc do, while the engine
    /// closes its pages. Status items and menus stay.
    @MainActor
    private func hideWindowsForQuit() {
        let visible = NSApp.windows
            .filter { $0.isVisible && $0.level.rawValue < NSWindow.Level.statusBar.rawValue }
            .sorted { $0.orderedIndex < $1.orderedIndex }
        for window in visible { windowsHiddenByQuit[ObjectIdentifier(window)] = window }
        for id in quitWindows.hide(visible.map(ObjectIdentifier.init)) { windowsHiddenByQuit[id]?.orderOut(nil) }
        NSApp.setActivationPolicy(.accessory)
    }

    /// A page asks "Leave site?" during the quit, or the quit undid itself:
    /// ReArc is back, its windows where they were.
    @MainActor
    private func revealWindowsHiddenByQuit() {
        guard let ids = quitWindows.reveal() else { return }
        let shown = ids.compactMap { windowsHiddenByQuit[$0] }
        windowsHiddenByQuit = [:]
        NSApp.setActivationPolicy(.regular)
        shown.forEach { $0.orderFront(nil) }
        shown.last?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    func revealForPagePrompt() {
        MainActor.assumeIsolated { revealWindowsHiddenByQuit() }
    }

    /// After a quit undid itself: a new recorder observes the open browser windows.
    @MainActor
    private func resumeWindowSession() {
        guard let recorder = sessionRecorderIfNeeded() else { return }
        browserWindows.forEach(recorder.observe)
    }

    /// The self-test's restore path: opens every window of the saved session as
    /// a launch would (key window first and key, the rest behind it).
    @MainActor
    @discardableResult
    func restoreWindowSession() -> [NSWindow] {
        launchSessionLoaded = false
        launchSession = nil
        guard let session = loadLaunchSession(), let launch = session.launchWindow,
              let first = openBrowserWindow(restoring: launch) else { return [] }
        var opened = [first]
        for saved in session.otherWindows {
            guard let window = openBrowserWindow(restoring: saved, below: opened.last) else { break }
            opened.append(window)
        }
        launchSession = nil
        return opened
    }

    // MARK: HTML fullscreen (ABI 1.27)

    /// The page's window goes native fullscreen with its chrome hidden, and
    /// comes back as it was when the page leaves (Esc, page, navigation).
    @MainActor
    private func handleFullscreen(_ event: ChromiumFullscreenEvent) {
        guard let model, let engine = runtime.engine(forTab: event.tabID) else { return }
        if event.entered {
            guard let window = engine.leaseHolder?.window ?? NSApp.keyWindow else { return }
            if let previous = fullscreenWindow, previous !== window { return }
            let tabID = engine.role == .tab ? engine.shellID : nil
            let steps = model.pageEnteredFullscreen(
                tabID: tabID,
                engineTabID: event.tabID,
                windowIsFullscreen: window.styleMask.contains(.fullScreen) && wantsNativeFullscreen == nil,
                origin: event.origin,
                window: sidebarWindowID(of: window)
            )
            fullscreenWindow = window
            apply(steps, window: window, engine: engine)
        } else if let window = fullscreenWindow {
            apply(model.pageExitedFullscreen(engineTabID: event.tabID), window: window, engine: engine)
            if wantsNativeFullscreen == nil, model.htmlFullscreen == nil { fullscreenWindow = nil }
        }
    }

    @MainActor
    private func apply(_ steps: [HTMLFullscreenSession.Step], window: NSWindow, engine: ChromiumEngine) {
        for step in steps {
            switch step {
            case .enterNativeFullscreen:
                wantsNativeFullscreen = true
                reconcileNativeFullscreen(window)
            case .exitNativeFullscreen:
                wantsNativeFullscreen = false
                reconcileNativeFullscreen(window)
            case .exitPageFullscreen:
                engine.exitPageFullscreen()
            case .hideChrome, .restoreChrome:
                // BrowserView follows BrowserViewModel.htmlFullscreen.
                break
            }
        }
    }

    /// AppKit ignores a toggle during a fullscreen transition, so the shell
    /// keeps the state it wants and toggles once the window is settled.
    private func reconcileNativeFullscreen(_ window: NSWindow) {
        ChromiumLog.trace("native fullscreen: wants \(wantsNativeFullscreen.map { "\($0)" } ?? "-") "
            + "is \(window.styleMask.contains(.fullScreen)) transitioning \(fullscreenTransitioning)")
        guard !fullscreenTransitioning, let wants = wantsNativeFullscreen else { return }
        if window.styleMask.contains(.fullScreen) != wants {
            fullscreenTransitioning = true
            window.toggleFullScreen(nil)
        } else if !wants {
            // Back where the page found the window.
            wantsNativeFullscreen = nil
            if model?.htmlFullscreen == nil { fullscreenWindow = nil }
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        ChromiumLog.trace("window will enter fullscreen (tracked \((notification.object as? NSWindow) === fullscreenWindow))")
        guard let window = notification.object as? NSWindow, window === fullscreenWindow else { return }
        fullscreenTransitioning = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        ChromiumLog.trace("window will exit fullscreen (tracked \((notification.object as? NSWindow) === fullscreenWindow))")
        guard let window = notification.object as? NSWindow, window === fullscreenWindow else { return }
        // Not the shell's own toggle: the user is leaving (green button, ⌃⌘F).
        if !fullscreenTransitioning, MainActor.assumeIsolated({ model?.htmlFullscreen != nil }) { userLeavingFullscreen = true }
        fullscreenTransitioning = true
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        fullscreenTransitionEnded(notification)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        ChromiumLog.info("window failed to enter fullscreen")
        guard window === fullscreenWindow else { return }
        fullscreenTransitioning = false
        wantsNativeFullscreen = nil
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        fullscreenTransitionEnded(notification)
    }

    private func fullscreenTransitionEnded(_ notification: Notification) {
        ChromiumLog.trace("window fullscreen transition ended: \(notification.name.rawValue) "
            + "(tracked \((notification.object as? NSWindow) === fullscreenWindow))")
        guard let window = notification.object as? NSWindow, window === fullscreenWindow else { return }
        fullscreenTransitioning = false
        MainActor.assumeIsolated {
            if userLeavingFullscreen {
                userLeavingFullscreen = false
                wantsNativeFullscreen = nil
                if let model, let session = model.htmlFullscreen, let engine = runtime.engine(forTab: session.engineTabID) {
                    apply(model.windowExitedFullscreen(), window: window, engine: engine)
                }
                fullscreenWindow = nil
                return
            }
        }
        // A toggle from inside the transition's own notification is dropped.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window === self.fullscreenWindow else { return }
            self.reconcileNativeFullscreen(window)
        }
    }

    /// The window holding the HTML-fullscreen page, if any (self-test).
    var htmlFullscreenWindow: NSWindow? { fullscreenWindow }
    /// No fullscreen transition is running for that window (self-test).
    var isNativeFullscreenSettled: Bool { !fullscreenTransitioning }

    // MARK: Adopted (Chromium-created) tabs

    /// Popups and target=_blank contents stay in the opener's BrowserContext:
    /// a private opener's new tab joins its private window and its popup
    /// becomes another private window, both on the same session; anything
    /// else becomes a today tab in the active space.
    @MainActor
    private func adopt(_ event: ChromiumTabEvent) -> Bool {
        guard let model, !terminating else { return false }
        // A new tab on one of Chromium's AI pages (a WebUI page's link, a popup) is closed,
        // never shown (security NA-01).
        if NavigationURLPolicy.isRefusedAIPage(event.url) {
            ChromiumLog.info("not adopting tab \(event.tabID): it opens an AI page Darni does not open")
            return false
        }
        let key = runtime.profileKey(forEngineProfile: event.profileID)
        if runtime.capabilities.profiles, key == nil, event.profileID != runtime.defaultProfileID {
            // A profile that is closing (or unknown): relabeling the contents would mix storage.
            ChromiumLog.info("not adopting tab \(event.tabID): engine profile \(event.profileID) is not open")
            return false
        }
        if let key, case .offTheRecord(let session, let parent) = key {
            let url = event.url.flatMap(URL.init(string:)) ?? URL(string: "about:blank")!
            let pageID = UUID()
            let engine = ChromiumEngine(
                runtime: runtime,
                adopting: event,
                initialURL: url,
                context: EngineProfileContext(profileID: parent, isEphemeral: true),
                profileKey: key,
                shellID: pageID
            )
            if PrivateTabOpening.opensAsTab(disposition: event.disposition) {
                // target=_blank, window.open() as a tab: a tab of its opener's private window.
                model.openPrivateTabFromPage(session: session, parentProfileID: parent, opener: runtime.engine(forTab: event.openerTabID),
                                             engine: engine, pageID: pageID,
                                             select: PrivateTabOpening.selects(disposition: event.disposition))
            } else {
                // A real popup (window.open() with features): its own window, on the same session.
                model.openPrivateWindow(session: session, parentProfileID: parent, engine: engine, pageID: pageID)
            }
            return true
        }
        return model.adoptChromiumTab(event, profileKey: key)
    }

    // MARK: Menus

    /// The engine installs an empty placeholder menu; the shell owns menu construction.
    @MainActor
    private func makeMainMenu(model: BrowserViewModel) -> NSMenu {
        let main = NSMenu(title: "Darni")
        let target = menuTarget

        let app = NSMenu(title: "Darni")
        // Arc's order: About, then Settings.
        app.addItem(target.item("About Darni", "") { [weak self] in self?.presentAbout() })
        if let updates = AppUpdater.shared.makeMenuItem() { app.addItem(updates) }
        app.addItem(.separator())
        // ReArc's own window; the Chromium settings pages Darni has no screen for yet
        // open from its buttons and from here (docs/STOCK-SETTINGS-ROUTES.md).
        app.addItem(target.item("Settings…", ",") { model.showSettings() })
        if runtime.capabilities.navigationExtended {
            // From a private window these open in a browser window, which comes forward.
            target.add(ShellMenus.enginePages(model), to: app)
            app.addItem(.separator())
        }
        app.addItem(target.item("Set Darni as Default Browser…", "") { model.setAsDefaultBrowser() })
        target.add(ShellMenus.finishSetup(model), to: app)
        // Picture in Picture, password leak checks, external links and the
        // Little Arc hotkey moved to Settings (wave 35).
        target.add(ShellMenus.airTrafficControl(model), to: app)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Darni", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        // NSApp.terminate is routed to terminate_requested -> ReArcEngineShutdown.
        // Only ⌘Q asks (Warn before quitting); the Dock's Quit and logout do not.
        app.addItem(target.item("Quit Darni", "q") { [weak self] in
            let open = self?.browserWindows.filter(\.isVisible).count ?? 0
            if MainActor.assumeIsolated({ model.confirmQuit(browserWindows: open) }) { NSApp.terminate(nil) }
        })
        main.addSubmenu(app, title: "Darni")

        let file = NSMenu(title: "File")
        // New Tab, Open Command Bar and Close Tab are the key window's: off under a question of Darni's.
        let inKeyWindow = { ShellMenus.keyWindowTakesCommands(model) }
        file.addItem(target.item("New Tab", "t", isEnabled: inKeyWindow) { model.newTab() })
        file.addItem(target.item("New Window", "n") { [weak self] in self?.openBrowserWindow() })
        // Arc's Blank Window (⌃⌘N): a ReArc window always shows a space, so it is a new window.
        file.addItem(target.item("New Blank Window", "n", [.command, .control]) { [weak self] in self?.openBrowserWindow() })
        file.addItem(target.item("New Little Darni Window", "n", [.command, .option]) { model.openBlankLittleArc() })
        if runtime.capabilities.profileOffTheRecord {
            file.addItem(target.item("New Private Window", "n", [.command, .shift]) {
                model.openPrivateWindow()
            })
        }
        target.add(ShellMenus.reopenClosedTab(model), to: file)
        file.addItem(target.item("Open Command Bar", "l", isEnabled: inKeyWindow) { model.focusLocation() })
        target.add(ShellMenus.peek(model), to: file)
        file.addItem(.separator())
        target.add(ShellMenus.documents(model), to: file)
        file.addItem(.separator())
        target.add(ShellMenus.closeWindow(model) { [weak self] in
            if let window = NSApp.keyWindow { self?.closeWindow(window) }
        }, to: file)
        file.addItem(.separator())
        target.add(ShellMenus.importing(model, chromiumImporter: runtime.capabilities.navigationExtended), to: file)
        // snapshot_viewport and snapshot_full_page are ABI 1.0 features.
        file.addItem(.separator())
        target.add(ShellMenus.capture(model), to: file)
        if runtime.capabilities.printing {
            file.addItem(.separator())
            target.add(ShellMenus.printing(model), to: file)
        }
        main.addSubmenu(file, title: "File")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        // Chrome's selector, which RenderWidgetHostViewCocoa answers (Arc: ⇧⌘V).
        edit.addItem(withTitle: "Paste and Match Style", action: Selector(("pasteAndMatchStyle:")), keyEquivalent: "V")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        target.add(ShellMenus.copyLink(model), to: edit)
        if runtime.capabilities.findInPage {
            edit.addItem(.separator())
            target.add(ShellMenus.find(model), to: edit)
        }
        edit.addItem(.separator())
        let spelling = NSMenu(title: "Spelling and Grammar")
        spelling.addItem(withTitle: "Show Spelling and Grammar", action: #selector(NSText.showGuessPanel(_:)), keyEquivalent: ":")
        spelling.addItem(withTitle: "Check Document Now", action: #selector(NSText.checkSpelling(_:)), keyEquivalent: ";")
        edit.addSubmenu(spelling, title: "Spelling and Grammar")
        main.addSubmenu(edit, title: "Edit")

        let view = NSMenu(title: "View")
        // Arc's title flips with the sidebar; ReArc's mini sidebar sits beside it.
        // Both follow the window that has the keyboard, a private window included.
        target.add(ShellMenus.sidebar(model), to: view)
        view.addItem(.separator())
        target.add(ShellMenus.viewPageAndSplit(model), to: view)
        if runtime.capabilities.downloads {
            view.addItem(.separator())
            target.add(ShellMenus.downloads(model), to: view)
        }
        view.addItem(.separator())
        target.add(ShellMenus.library(model), to: view)
        if runtime.capabilities.pictureInPicture {
            view.addItem(.separator())
            target.add(ShellMenus.pictureInPicture(model), to: view)
        }
        if runtime.capabilities.pageZoom {
            view.addItem(.separator())
            target.add(ShellMenus.zoom(model), to: view)
        }
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        if runtime.capabilities.navigationExtended {
            view.addItem(.separator())
            target.add(ShellMenus.viewSource(model), to: view)
        }
        if runtime.capabilities.devTools {
            let developer = NSMenu(title: "Developer")
            target.add(ShellMenus.developer(model), to: developer)
            view.addSubmenu(developer, title: "Developer")
        }
        if runtime.capabilities.webUIDailyPages {
            view.addItem(.separator())
            target.add(ShellMenus.browserPages(model), to: view)
            if runtime.capabilities.extensionToolbar {
                target.add(ShellMenus.chromeWebStore(model), to: view)
            }
        }
        main.addSubmenu(view, title: "View")

        let tabs = NSMenu(title: "Tabs")
        let close = target.item("Close Tab", "w", isEnabled: inKeyWindow) { [weak self] in
            // A private window: its selected tab, and with one tab left the window. It is
            // "another key window" below, where ⌘W closed it with every tab it had.
            if let privateWindow = model.keyPrivateWindow {
                let target = PrivateWindowClose.resolve(privateWindow)
                CloseLog.info(PrivateWindowClose.decision(target, in: privateWindow))
                switch target {
                case .tab(let id): model.closePrivateTab(id, in: privateWindow)
                case .window: if let host = privateWindow.hostWindow { self?.closeWindow(host) }
                }
                return
            }
            // Any other key window (About, Settings, Import, DevTools, a private
            // or Little Arc window): Cmd+W closes it, never a tab behind it.
            if let self, let window = NSApp.keyWindow, self.closeShortcutTarget(window) == .keyWindow {
                CloseLog.info("⌘W: the key window is not a browser window; it closes")
                // Windows with pages detach them first.
                return self.windows[ObjectIdentifier(window)] != nil ? self.closeWindow(window) : window.performClose(nil)
            }
            CloseLog.info("⌘W: a browser window's selection closes")
            model.closeSelectedTab()
        }
        // Named for what it does to the selected tab ("Archive Tab" in Today).
        target.setLiveTitle(of: close) { [weak self] in
            if let self, let window = NSApp.keyWindow, self.closeShortcutTarget(window) == .keyWindow {
                // A private or Little Arc window has one page.
                switch self.windows[ObjectIdentifier(window)]?.role {
                case .littleArc?, .privateBrowsing?: return "Close Tab"
                default: return "Close Window"
                }
            }
            return model.closeTabMenuTitle
        }
        tabs.addItem(close)
        tabs.addItem(.separator())
        target.add(ShellMenus.tabNavigation(model), to: tabs)
        target.add(ShellMenus.tabSwitcher(model), to: tabs)
        tabs.addItem(.separator())
        target.add(ShellMenus.tabPositions(model), to: tabs)
        tabs.addItem(.separator())
        target.add(ShellMenus.sidebarItems(model), to: tabs)
        main.addSubmenu(tabs, title: "Tabs")

        let spaces = NSMenu(title: "Spaces")
        target.add(ShellMenus.spaces(model), to: spaces)
        main.addSubmenu(spaces, title: "Spaces")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        target.add(ShellMenus.taskManager(model), to: windowMenu)
        windowMenu.addItem(.separator())
        target.add(ShellMenus.littleArcs(model), to: windowMenu)
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addSubmenu(windowMenu, title: "Window")
        NSApp.windowsMenu = windowMenu

        let help = NSMenu(title: "Help")
        help.addItem(target.item("Watch the Sunrise Again", "") { [weak self] in
            MainActor.assumeIsolated { self?.runOnboarding(.replay) }
        })
        main.addSubmenu(help, title: "Help")
        NSApp.helpMenu = help
        return main
    }
}

final class ChromiumMenuTarget: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private var actions: [Int: () -> Void] = [:]
    /// Checkmark state, read each time the menu opens.
    private var checks: [Int: () -> Bool] = [:]
    /// Live titles (`ShellMenuItem.liveTitle`); nil hides the item.
    private var titles: [Int: () -> String?] = [:]
    /// Whether an item can act now (`ShellMenuItem.isEnabled`), read each time the menu opens or its key is pressed.
    private var enabled: [Int: () -> Bool] = [:]

    func checkItem(_ title: String, isOn: @escaping () -> Bool, action: @escaping () -> Void) -> NSMenuItem {
        let item = item(title, "", [], action: action)
        checks[item.tag] = isOn
        return item
    }

    /// A title read each time the menu opens; it never hides the item.
    func setLiveTitle(of item: NSMenuItem, _ title: @escaping () -> String) {
        titles[item.tag] = title
        item.title = title()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let isOn = checks[menuItem.tag] { menuItem.state = isOn() ? .on : .off }
        let canAct = enabled[menuItem.tag]?() ?? true
        if let title = titles[menuItem.tag] {
            let current = title()
            menuItem.isHidden = current == nil
            if let current { menuItem.title = current }
            return current != nil && canAct
        }
        return canAct
    }

    /// Hidden items need refreshing too: setup can be deferred after the
    /// menu was built, and completed while its Import window is open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where titles[item.tag] != nil {
            _ = validateMenuItem(item)
        }
    }

    func item(
        _ title: String,
        _ key: String,
        _ modifiers: NSEvent.ModifierFlags = .command,
        action: @escaping () -> Void
    ) -> NSMenuItem {
        let equivalent = ShellMenuItem.appKitKeyEquivalent(key, modifiers)
        let item = NSMenuItem(title: title, action: #selector(runAction(_:)), keyEquivalent: equivalent.key)
        item.keyEquivalentModifierMask = equivalent.mask
        item.target = self
        item.tag = actions.count + 1
        actions[item.tag] = action
        return item
    }

    /// An item that can act only while `isEnabled` says so, as a shared one's `ShellMenuItem.isEnabled`.
    func item(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command,
              isEnabled: @escaping () -> Bool, action: @escaping () -> Void) -> NSMenuItem {
        let item = item(title, key, modifiers, action: action)
        enabled[item.tag] = isEnabled
        return item
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        // Asked again here: whatever sent the action, an item that is off does nothing.
        guard enabled[sender.tag]?() ?? true else { return }
        actions[sender.tag]?()
    }

    /// Appends shared menu groups (`ShellMenus`) with separators between them.
    func add(_ groups: [[ShellMenuItem]], to menu: NSMenu) {
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for entry in group {
                let menuItem = item(entry.title, entry.menuKeyEquivalent, entry.modifiers, action: entry.action)
                // Arc's alternates (⌘← Back, F12): hidden, their keys still work.
                menuItem.isHidden = entry.isAlternate
                menuItem.allowsKeyEquivalentWhenHidden = entry.isAlternate
                if let isEnabled = entry.isEnabled { enabled[menuItem.tag] = isEnabled }
                if let live = entry.liveTitle {
                    menu.delegate = self
                    titles[menuItem.tag] = live
                    menuItem.title = live() ?? entry.title
                    menuItem.isHidden = live() == nil
                    // A space made later still has ⌃n before the menu next opens;
                    // validation disables an item with nothing behind it.
                    menuItem.allowsKeyEquivalentWhenHidden = true
                }
                menu.addItem(menuItem)
            }
        }
    }
}

private extension NSMenu {
    func addSubmenu(_ submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

extension BrowserViewModel {
    /// Chromium-created contents (popup, target=_blank) from a persistent
    /// profile become a today tab in a space of that profile: the opener's
    /// space, else the active one, else the profile's first (a Little ReArc
    /// in another container opens into that container). Popups open as tabs,
    /// never as native windows. Declined when the profile has no space, so the
    /// tab's badge and storage never disagree (security RC-0.1.0-564 S-01).
    func adoptChromiumTab(_ event: ChromiumTabEvent, profileKey: ChromiumProfileKey?) -> Bool {
        let blank = URL(string: "about:blank")!
        let url = event.url.flatMap(URL.init(string:)).flatMap { $0.absoluteString.isEmpty ? nil : $0 } ?? blank
        // ⌥⌘-click: Chromium makes a background tab (as for ⌘-click); the keys
        // held at that click send it to Little Arc instead, in the opener's profile.
        if event.disposition == 1 || event.disposition == 2, takeLittleArcClick() {
            return adoptChromiumLittleArc(event, profileKey: profileKey, url: url)
        }
        let openerEngine = ChromiumRuntime.shared.engine(forTab: event.openerTabID)
        // A Little Darni's page made it (target=_blank, window.open, a popup): the window
        // expands into the browser window and the new page opens there, selected (owner 12-15).
        if let little = littleArcWindowOpening(opener: openerEngine, namesOpener: event.openerTabID != 0, profileKey: profileKey),
           let expansion = expandLittleArc(little, forNewPage: { space, opener in
               adoptChromiumContents(event, profileKey: profileKey, url: url, in: space, opener: opener)
           }) {
            ChromiumLog.info("tab \(event.tabID) from Little Darni \(little.uuidString.prefix(8)) (disposition \(event.disposition)): "
                + "the window expanded, new tab \(expansion.newTab != nil)")
            return expansion.newTab != nil
        }
        // The tab whose page opened this one by script, when the engine names it.
        let opener = engineHost.tabID(showing: openerEngine)
        var space: Space.ID?
        if case .persistent(let owner) = profileKey {
            guard let target = store.space(forNewTabIn: owner, preferring: opener.flatMap(store.spaceContaining(tabID:))) else {
                ChromiumLog.info("not adopting tab \(event.tabID): its profile has no space")
                return false
            }
            space = target
        }
        // A target=_blank link is noopener, so the engine names no opener for it; it came
        // from the page on screen, the tab selected when the new one arrives.
        let shownTab = store.selectedEaselRef == nil ? store.selectedTab : nil
        guard let tab = adoptChromiumContents(event, profileKey: profileKey, url: url, in: space, opener: opener) else { return false }
        let profileID = profileID(for: tab)
        // Back with nothing behind it returns to the tab whose link opened this one.
        let linkSource = event.disposition == 1 ? shownTab.flatMap { shown in
            self.profileID(for: shown) == profileID ? shown.id : nil
        } : nil
        if let opener = opener ?? linkSource {
            tabOpeners.record(tab.id, openedBy: opener)
        }
        // Background-tab disposition stays unselected; the rest take focus in the sidebar,
        // in their own space (as link opens do), which comes on screen unless pages and
        // extensions have been passing the window between them (`ExtensionFocusGate`).
        if event.disposition != 2 { selectPageOpenedTab(tab.id, in: space) }
        return true
    }

    /// A Today tab of `space` for the contents the engine made. Its row goes where new tabs
    /// open, by `opener`, and never into a tab group: the event does not say whether a page or
    /// an extension made the contents. Nil, and no tab, when the tab's profile is not the
    /// contents' (their storage and the tab's badge would disagree).
    func adoptChromiumContents(_ event: ChromiumTabEvent, profileKey: ChromiumProfileKey?, url: URL,
                               in space: Space.ID?, opener: Tab.ID?) -> Tab? {
        let tab = addPageOpenedTab(title: event.title.flatMap { $0.isEmpty ? nil : $0 } ?? "New Tab", url: url, in: space, opener: opener)
        let profileID = profileID(for: tab)
        if case .persistent(let owner) = profileKey, owner != profileID {
            assertionFailure("adopted tab labelled \(profileID), engine profile \(owner)")
            store.closeTab(tab.id)
            return nil
        }
        // The contents already live in the opener's BrowserContext; keep it.
        let engine = ChromiumEngine(
            runtime: ChromiumRuntime.shared,
            adopting: event,
            initialURL: url,
            context: EngineProfileContext(profileID: profileID),
            profileKey: profileKey ?? .persistent(profileID),
            shellID: tab.id
        )
        engine.onNavigationCommit = { [weak self] url, title in
            self?.handleTabNavigationCommit(tabID: tab.id, url: url, title: title)
        }
        engineHost.adopt(engine, for: tab, profileID: profileID)
        observeFavicon(of: engine, tabID: tab.id)
        return tab
    }

    /// The profile a Little Arc for contents of `profileKey` takes.
    func littleArcProfile(for profileKey: ChromiumProfileKey?) -> Profile.ID {
        if case .persistent(let owner) = profileKey { return owner }
        return store.activeProfileID
    }

    /// The contents keep their BrowserContext, so the Little Arc takes the opener's profile.
    /// `extensionID`: an extension made the window (`windows.create`), so it comes to the
    /// front only when the user started it (`presentExtensionLittleArc`).
    func adoptChromiumLittleArc(_ event: ChromiumTabEvent, profileKey: ChromiumProfileKey?, url: URL,
                                madeByExtension extensionID: String? = nil) -> Bool {
        let profileID = littleArcProfile(for: profileKey)
        let record = store.createLittleArcWindow(url: url, title: event.title.flatMap { $0.isEmpty ? nil : $0 }, profileID: profileID)
        let engine = ChromiumEngine(
            runtime: ChromiumRuntime.shared,
            adopting: event,
            initialURL: url,
            context: EngineProfileContext(profileID: profileID),
            profileKey: profileKey ?? .persistent(profileID),
            shellID: record.id,
            role: .littleArc
        )
        engineHost.adoptLittleArc(engine, id: record.id, profileID: profileID)
        if let extensionID {
            if case .stay(let refusal) = presentExtensionLittleArc(record, by: extensionID) {
                ChromiumLog.info("extension \(extensionID) window \(record.id.uuidString.prefix(8)) opened behind: \(refusal.rawValue)")
            }
        } else {
            requestLittleArcWindow(record.id)
        }
        loadLittleArcIfNeeded(record.id)
        littleArcAdoptions += 1
        return true
    }
}
#endif
