#if REARC_CHROMIUM
import AppKit
import Sparkle
import SidebarModel
import SwiftUI

/// Sparkle 2, with ReArc's sidebar notice in front of it
/// (docs/FEATURE-SPECS/UPDATE-NOTICE.md §4). Sparkle's own updater does
/// everything that keeps an update safe: the signed feed, the archive's
/// EdDSA signature, the installer and the relaunch. Only the user interface
/// is split: `UpdateNoticeUserDriver` sends a scheduled find, and Restart and
/// Update's own session, to the notice, and everything else (Check for
/// Updates…, "You're up to date", the permission prompt) to Sparkle's
/// standard driver unchanged.
@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate, NSMenuItemValidation, UpdateNoticeDriving {
    static let shared = AppUpdater()
    let isEnabled: Bool
    private(set) var updater: SPUUpdater?
    private var driver: UpdateNoticeUserDriver?
    private let center = UpdateNoticeCenter.shared
    private weak var menuItem: NSMenuItem?
    private var automaticObservation: NSKeyValueObservation?
    private var vetoObserver: NSObjectProtocol?
    /// About ReArc's probe is running: what it finds is the notice's news.
    private var probing = false
    /// The scheduled check About's probe postponed, and the timer that runs it then.
    private var scheduledCheckDue: Date?
    private var postponedCheck: Timer?

    private override init() {
        // Only a release bundle with the product's identifier: a verify copy (com.rearc.browser.verify)
        // has no updater and asks no feed (`BundleIdentity.startsUpdater`, security's ruling Q4).
        // A preview of the notice never starts Sparkle (`UpdateNoticePreview`).
        isEnabled = BundleIdentity.startsUpdater(infoDictionary: Bundle.main.infoDictionary, bundleIdentifier: Bundle.main.bundleIdentifier)
            && !UpdateNoticeCenter.shared.isPreviewing
        super.init()
        guard isEnabled else { return }
        let driver = UpdateNoticeUserDriver(center: center, standard: SPUStandardUserDriver(hostBundle: .main, delegate: self))
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        driver.updater = updater
        do {
            try updater.start()
        } catch {
            UpdateLog.error("Sparkle did not start", error)
            return
        }
        self.updater = updater
        self.driver = driver
        center.driver = self
        UpdatePrewarmer.shared.log = { UpdateLog.note($0) }
        automaticObservation = updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, change in
            MainActor.assumeIsolated {
                guard let value = change.newValue else { return }
                self?.center.automaticUpdatesChanged(value)
            }
        }
        // A page's beforeunload, or a refused shutdown, kept ReArc open after Sparkle asked it to quit;
        // a quit that stalls ends the process instead (`ChromiumQuit`), and Sparkle installs.
        vetoObserver = NotificationCenter.default.addObserver(forName: ChromiumRuntime.shutdownVetoedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.driver?.quitWasRefused() }
        }
        observeMenuState()
    }

    // MARK: Menu

    func makeMenuItem() -> NSMenuItem? {
        guard updater != nil else { return nil }
        let item = NSMenuItem(title: center.notice.menuState.title, action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        item.target = self
        menuItem = item
        refreshMenu()
        return item
    }

    /// Check for Updates… / Update Available…: Sparkle's standard window,
    /// "You're up to date" included. With the notice holding an update,
    /// Sparkle asks the driver to bring it forward, which hands it to that window.
    @objc func checkForUpdates(_ sender: Any?) {
        updater?.checkForUpdates()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(checkForUpdates(_:)) || updater?.canCheckForUpdates == true
    }

    private func observeMenuState() {
        withObservationTracking { _ = center.notice.menuState } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshMenu()
                self?.observeMenuState()
            }
        }
    }

    private func refreshMenu() {
        let state = center.notice.menuState
        menuItem?.title = state.title
        menuItem?.badge = state.badgeCount == 0 ? nil : .updates(count: state.badgeCount)
    }

    // MARK: UpdateNoticeDriving

    func installFromNotice() {
        driver?.installFromNotice()
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updater?.automaticallyDownloadsUpdates ?? false }
        set { if updater?.automaticallyDownloadsUpdates != newValue { updater?.automaticallyDownloadsUpdates = newValue } }
    }

    /// Sparkle's probe (`checkForUpdateInformation`): the feed only, with the
    /// same request and User-Agent as a scheduled check; no window, no
    /// download, no install, not a check the person made. Sparkle 2.10.1
    /// counts it as the last check and moves the next scheduled one a full
    /// interval on, so the check that was due runs at its time anyway
    /// (`restoreScheduledCheck`).
    func checkForUpdateInformation() -> Bool {
        guard let updater, !updater.sessionInProgress else { return false }
        if updater.automaticallyChecksForUpdates, let last = updater.lastUpdateCheckDate {
            let due = last.addingTimeInterval(updater.updateCheckInterval)
            scheduledCheckDue = min(scheduledCheckDue ?? due, due)
        }
        probing = true
        UpdateLog.note("About: checking the feed")
        updater.checkForUpdateInformation()
        return true
    }

    var lastUpdateCheckDate: Date? { updater?.lastUpdateCheckDate }

    private func restoreScheduledCheck() {
        postponedCheck?.invalidate()
        guard let due = scheduledCheckDue else { return }
        let timer = Timer(fire: max(due, Date().addingTimeInterval(1)), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let updater = self.updater else { return }
                self.scheduledCheckDue = nil
                self.postponedCheck = nil
                // Busy: that session's end schedules the next check itself.
                guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress else { return }
                UpdateLog.note("running the scheduled check About's probe postponed")
                updater.checkForUpdatesInBackground()
            }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        postponedCheck = timer
    }

    // MARK: SPUUpdaterDelegate

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdatePreferences.allowedChannels(in: .standard)
    }

    /// Automatic Updates downloaded an update to install at quit. ReArc
    /// takes the immediate install, so Restart and Update needs no second
    /// download or check; Sparkle still installs at quit as before. Taking
    /// it stops further cycles until the relaunch.
    @objc(updater:willInstallUpdateOnQuit:immediateInstallationBlock:)
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard let driver else { return false }
        // Staged and verified: Sparkle asks this only after its installer's first stage, which
        // follows the archive's EdDSA check and the extracted app's code-signature check.
        UpdatePrewarmer.shared.prepare(version: item.versionString)
        driver.holdImmediateInstall(for: item, immediateInstallHandler)
        return true
    }

    /// A delta checks the bundle it patches against the build it was made
    /// from, so Settings › Icon's custom icon is off ReArc.app while Sparkle
    /// extracts; it goes back once that is done, or the update fails.
    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        AppBundleIcon.shared.removeForUpdate()
    }

    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        AppBundleIcon.shared.apply(.load(from: .standard))
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        AppBundleIcon.shared.apply(.load(from: .standard))
    }

    @objc(updater:userDidMakeChoice:forUpdate:state:)
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem,
                 state: SPUUserUpdateState) {
        if choice == .skip { center.send(.skipped) }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        center.send(.notFound)
    }

    /// Every check calls it; only the probe's find is not already the user driver's.
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard probing, !item.isInformationOnlyUpdate else { return }
        center.send(.found(Self.availableUpdate(item), downloaded: false))
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if updateCheck == .updateInformation, probing {
            probing = false
            restoreScheduledCheck()
        } else if updateCheck != .updateInformation {
            // A real check: Sparkle has scheduled the next one from it.
            postponedCheck?.invalidate()
            postponedCheck = nil
            scheduledCheckDue = nil
        }
        let result: UpdateInformationCheck.Result
        if let error = error as NSError? {
            let quiet = error.domain == UpdateNoticeFailure.sparkleErrorDomain
                && [UpdateNoticeFailure.noUpdateCode, UpdateNoticeFailure.canceledCode].contains(error.code)
            result = !quiet ? .failed : error.code == UpdateNoticeFailure.noUpdateCode ? .notFound : .found
            if !quiet, updateCheck == .updateInformation { UpdateLog.error("About's check failed", error) }
        } else {
            result = .found
        }
        center.updateInformationFinished(result)
    }

    // MARK: SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// The standard driver sees a scheduled update only when the driver hands
    /// one over (Update Available… while the notice holds it), or an
    /// information-only item, which stays on the menu's badge.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool) -> Bool {
        MainActor.assumeIsolated { driver?.isHandingOver == true }
    }

    /// Required with gentle reminders; the notice and the menu follow `UpdateNoticeCenter`.
    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {}

    // MARK: Feed items

    /// The notice's view of an item: its build and level from the signed
    /// feed's flags. The display version is logged escaped, never drawn.
    static func availableUpdate(_ item: SUAppcastItem) -> AvailableUpdate {
        let flags = UpdateFeedFlags(isCritical: item.isCriticalUpdate, properties: item.propertiesDictionary)
        if flags.requirement == .unrecognized {
            UpdateLog.note("item \(UpdateNoticeLog.escaped(item.versionString)) has a \(UpdateFeedMarker.requiredBelowKey) that is not a build number; ignored")
        }
        let host = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(UpdateBuild.init)
        let update = AvailableUpdate(version: item.displayVersionString, build: UpdateBuild(item.versionString),
                                     urgency: flags.urgency(forHostBuild: host))
        UpdateLog.note("found \(UpdateNoticeLog.escaped(item.displayVersionString)) (\(UpdateNoticeLog.escaped(item.versionString))), \(update.urgency)")
        return update
    }
}

/// Sparkle's user driver, split between the sidebar notice and Sparkle's
/// standard driver (`UpdateSessionRouting`). The standard driver is a
/// complete one, so every call the notice does not take reaches it as if
/// it were Sparkle's only driver.
@MainActor
final class UpdateNoticeUserDriver: NSObject, SPUUserDriver {
    private let center: UpdateNoticeCenter
    private let standard: SPUStandardUserDriver
    weak var updater: SPUUpdater?
    private var routing = UpdateSessionRouting()
    /// Sparkle's question the notice holds: Restart and Update replies Install.
    private var pendingFound: (item: SUAppcastItem, state: SPUUserUpdateState, reply: (SPUUserUpdateChoice) -> Void)?
    private var pendingReady: ((SPUUserUpdateChoice) -> Void)?
    /// Automatic Updates' downloaded update: install and relaunch at once.
    private var immediateInstall: (() -> Void)?
    /// Asks the app to quit again after a page kept it open.
    private var retryTermination: (() -> Void)?
    /// Restart and Update while Sparkle was busy with another session.
    private var installWhenPossible = false
    /// The build of the update Sparkle last found: the one Ready to Install has staged.
    private var stagedVersion: String?
    private(set) var isHandingOver = false

    init(center: UpdateNoticeCenter, standard: SPUStandardUserDriver) {
        self.center = center
        self.standard = standard
    }

    func installFromNotice() {
        if let retry = retryTermination {
            retryTermination = nil
            retry()
        } else if let reply = pendingReady {
            pendingReady = nil
            reply(.install)
        } else if let found = pendingFound {
            pendingFound = nil
            found.reply(.install)
        } else if let immediate = immediateInstall {
            center.send(.installing)
            immediate()
        } else if routing.route == .standard {
            // Sparkle's window has this session: bring it forward instead.
            center.send(.sessionEnded)
            standard.showUpdateInFocus()
        } else if let updater, updater.canCheckForUpdates, !updater.sessionInProgress {
            // Nothing in hand (the session ended, or Try Again): check, or
            // resume a downloaded update, as the notice's own session.
            routing.noticeWillCheck()
            updater.checkForUpdates()
        } else {
            installWhenPossible = true
        }
    }

    func holdImmediateInstall(for item: SUAppcastItem, _ install: @escaping () -> Void) {
        // The relaunch waits for a prewarm still running (at most its cap).
        immediateInstall = { UpdatePrewarmer.shared.whenReady(install) }
        center.send(.found(AppUpdater.availableUpdate(item), downloaded: true))
        if installWhenPossible || center.notice.installRequested {
            installWhenPossible = false
            center.send(.installing)
            immediateInstall?()
        }
    }

    func quitWasRefused() {
        guard retryTermination != nil || center.notice.phase == .installing else { return }
        center.send(.failed(.quitRefused))
    }

    private var isNotice: Bool { routing.current == .notice }

    private func endSession() {
        pendingFound = nil
        pendingReady = nil
        retryTermination = nil
        routing.sessionEnded()
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if routing.userInitiatedCheckBegan() == .standard {
            standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
        }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let route = routing.updateFound(userInitiated: state.userInitiated, informationOnly: appcastItem.isInformationOnlyUpdate)
        if !appcastItem.isInformationOnlyUpdate {
            stagedVersion = appcastItem.versionString
            center.send(.found(AppUpdater.availableUpdate(appcastItem), downloaded: state.stage != .notDownloaded))
        }
        switch route {
        case .standard:
            standard.showUpdateFound(with: appcastItem, state: state, reply: reply)
        case .notice:
            if center.notice.installRequested || installWhenPossible {
                installWhenPossible = false
                reply(.install)
            } else {
                pendingFound = (appcastItem, state, reply)
            }
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        if !isNotice { standard.showUpdateReleaseNotes(with: downloadData) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        if !isNotice { standard.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let notice = isNotice
        center.send(.notFound)
        if notice { acknowledgement() } else { standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        UpdateLog.error("update failed", error)
        guard isNotice else {
            standard.showUpdaterError(error, acknowledgement: acknowledgement)
            return
        }
        let chain = UpdateLog.chain(error)
        if chain.first.map({ $0.domain == UpdateNoticeFailure.sparkleErrorDomain && $0.code == UpdateNoticeFailure.canceledCode }) == true {
            center.send(.sessionEnded)
        } else {
            center.send(.failed(UpdateNoticeFailure.classify(chain)))
        }
        endSession()
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if isNotice { center.send(.downloadStarted) } else { standard.showDownloadInitiated(cancellation: cancellation) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        if isNotice { center.send(.downloadExpected(expectedContentLength)) } else { standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if isNotice { center.send(.downloadReceived(length)) } else { standard.showDownloadDidReceiveData(ofLength: length) }
    }

    func showDownloadDidStartExtractingUpdate() {
        if isNotice { center.send(.extractionStarted) } else { standard.showDownloadDidStartExtractingUpdate() }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if isNotice { center.send(.extracted(progress)) } else { standard.showExtractionReceivedProgress(progress) }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // Staged and verified: Sparkle asks this only after its installer's first stage.
        if let stagedVersion { UpdatePrewarmer.shared.prepare(version: stagedVersion) }
        let reply = UpdatePrewarmer.gated(reply)
        guard isNotice else {
            standard.showReady(toInstallAndRelaunch: reply)
            return
        }
        center.send(.readyToInstall)
        if center.notice.installRequested { reply(.install) } else { pendingReady = reply }
    }

    /// Sparkle has asked ReArc to quit (Apple Event quit: the same orderly
    /// shutdown and window-session save as the Dock's Quit, without ⌘Q's
    /// Warn before quitting) and installs once it has.
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        guard isNotice else {
            standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
            return
        }
        retryTermination = applicationTerminated ? nil : retryTerminatingApplication
        center.send(.installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        if isNotice { acknowledgement() } else { standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement) }
    }

    /// Update Available… (or Check for Updates…) while the notice holds the
    /// update: Sparkle's window takes it over, Install, Later and Skip included.
    func showUpdateInFocus() {
        guard let found = pendingFound else {
            standard.showUpdateInFocus()
            return
        }
        pendingFound = nil
        routing.handOverToStandard()
        isHandingOver = true
        standard.showUpdateFound(with: found.item, state: found.state, reply: found.reply)
        standard.showUpdateInFocus()
        isHandingOver = false
    }

    func dismissUpdateInstallation() {
        standard.dismissUpdateInstallation()
        endSession()
        center.send(.sessionEnded)
    }
}

extension UpdatePrewarmer {
    /// Ready to Install's reply: Install waits for a prewarm still running (at most its cap);
    /// Later and Skip go at once. Sparkle calls replies on the main thread.
    static func gated(_ reply: @escaping (SPUUserUpdateChoice) -> Void) -> (SPUUserUpdateChoice) -> Void {
        { choice in
            guard choice == .install else { return reply(choice) }
            MainActor.assumeIsolated { UpdatePrewarmer.shared.whenReady { reply(choice) } }
        }
    }
}

/// The updater's lines in the shell's log. Feed-derived text is escaped
/// (`UpdateNoticeLog.escaped`), Sparkle's error text included.
enum UpdateLog {
    static func note(_ message: String) {
        ChromiumLog.info("update: \(message)")
    }

    static func error(_ what: String, _ error: Error) {
        let chain = self.chain(error).map { "\($0.domain) \($0.code)" }.joined(separator: " ← ")
        ChromiumLog.info("update: \(what): \(chain): \(UpdateNoticeLog.escaped((error as NSError).localizedDescription))")
    }

    static func chain(_ error: Error) -> [(domain: String, code: Int)] {
        var chain: [(domain: String, code: Int)] = []
        var next: NSError? = error as NSError
        while let current = next, chain.count < 8 {
            chain.append((current.domain, current.code))
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return chain
    }
}

private struct UpdateSettingsGroup: View {
    @State private var center = UpdateNoticeCenter.shared
    @AppStorage(UpdatePreferences.betaKey) private var receiveBetaUpdates = false

    var body: some View {
        SettingsGroup {
            // The same setting as the update card's Automatic Updates checkbox.
            SettingsSwitchRow(label: "Automatically download and install updates",
                              isOn: Binding(get: { center.automaticUpdates }, set: { center.setAutomaticUpdates($0) }))
            SettingsSwitchRow(label: "Receive beta updates", isOn: $receiveBetaUpdates)
        }
    }
}

struct UpdateSettingsSection: View {
    var body: some View {
        if AppUpdater.shared.updater != nil { UpdateSettingsGroup() }
    }
}
#endif
