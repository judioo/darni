import AppKit
import SidebarModel

/// The app that sent an AppleScript command, as macOS's Automation consent
/// names it. `osascript` has no bundle of its own: macOS asks about the app it
/// runs in (a terminal), so that app is the sender here too, for the rate
/// limits, the log and the "Opened by" toast.
struct ScriptSender: Equatable {
    /// The rate limits' key and the log's: a bundle ID when there is one.
    var bundleID: String
    var name: String

    static let unknown = ScriptSender(bundleID: "unknown", name: "An app")

    /// The sender of the Apple Event being handled, from its audit token (ruling 6).
    static func current() -> ScriptSender {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return .unknown }
        var pid: pid_t = 0
        if let data = event.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data,
           data.count == MemoryLayout<audit_token_t>.size {
            var token = audit_token_t()
            _ = withUnsafeMutableBytes(of: &token) { data.copyBytes(to: $0) }
            // audit_token_to_pid (libbsm, not linked here) reads the same slot.
            pid = pid_t(bitPattern: token.val.5)
        } else if let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)) {
            pid = sender.int32Value
        }
        return pid > 0 ? responsible(for: pid) : .unknown
    }

    /// The first process with a bundle ID, from `pid` up through its parents.
    static func responsible(for pid: pid_t) -> ScriptSender {
        var current = pid
        for _ in 0..<16 where current > 1 {
            if let app = NSRunningApplication(processIdentifier: current), let id = app.bundleIdentifier, !id.isEmpty {
                return ScriptSender(bundleID: id, name: app.localizedName ?? id)
            }
            guard let parent = parentProcess(of: current), parent != current else { break }
            current = parent
        }
        return .unknown
    }

    private static func parentProcess(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

/// Darni's local log of other apps' commands (ruling 9): one line per call,
/// never synced or sent, kept to two files of `maxBytes`.
/// A local log of two files of at most 256 KB each (`name`, `name.1`), in Darni's data folder:
/// AppleScript commands (`scripting.log`) and extensions' debugger sessions (`debugger.log`).
enum RotatingLog {
    static let maxBytes = 256 * 1024
    static var scriptingURL: URL { ShellDataLocation.root.appendingPathComponent("scripting.log", isDirectory: false) }
    static var debuggerURL: URL { ShellDataLocation.root.appendingPathComponent("debugger.log", isDirectory: false) }

    /// A line of an extension's debugger session, to this launch's `debugger.log`.
    static func debugger(_ line: String) { append(line, to: debuggerURL) }
    private static let lock = NSLock()

    static func append(_ line: String, to url: URL, at time: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        let text = ISO8601DateFormatter().string(from: time) + " " + line + "\n"
        let manager = FileManager.default
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size + text.utf8.count > maxBytes {
            let previous = url.appendingPathExtension("1")
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: url, to: previous)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        } else {
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url, options: [.atomic])
        }
    }
}

/// Applies the rules of `ScriptingControl` to the running browser for the
/// three commands of Darni.sdef. It never brings Darni to the front or takes
/// the keyboard: it only changes what a browser window shows.
@MainActor
final class ScriptingController {
    /// The controller the dictionary's commands reach (set by the Chromium host).
    static weak var current: ScriptingController?

    private weak var model: BrowserViewModel?
    var defaults: UserDefaults
    var clock: () -> Date = Date.init
    /// Whether a sheet, prompt or dialog waits for the person; tests give their own.
    var questionOpen: (() -> Bool)?
    var writeLog: (String) -> Void
    private(set) var tokens = ScriptSpaceTokens()
    private var limits = ScriptRateLimits()

    init(model: BrowserViewModel, defaults: UserDefaults = .standard, logFile: URL? = RotatingLog.scriptingURL) {
        self.model = model
        self.defaults = defaults
        writeLog = { line in if let logFile { RotatingLog.append(line, to: logFile) } }
    }

    var isAllowed: Bool { ScriptingControlPreference.isOn(in: defaults) }

    // MARK: Commands

    func listSpaces(from sender: ScriptSender) -> Result<[ScriptSpaceRow], ScriptRefusal> {
        guard let model else { return .failure(.switchOff) }
        if let refusal = admit(.listSpaces, from: sender) {
            log(sender, .listSpaces, space: nil, url: nil, .refused(refusal))
            return .failure(refusal)
        }
        let rows = ScriptSpaceListing.rows(in: model.store, tokens: &tokens)
        log(sender, .listSpaces, space: nil, url: nil, .done("\(rows.count) spaces"))
        return .success(rows)
    }

    func focusSpace(_ token: String, from sender: ScriptSender) -> Result<Void, ScriptRefusal> {
        guard let model else { return .failure(.switchOff) }
        let refused = { (refusal: ScriptRefusal) -> Result<Void, ScriptRefusal> in
            self.log(sender, .focusSpace, space: token, url: nil, .refused(refusal))
            return .failure(refusal)
        }
        if let refusal = admit(.focusSpace, from: sender) { return refused(refusal) }
        guard let space = ScriptSpaceListing.space(for: token, in: model.store, tokens: tokens) else { return refused(.unknownSpace) }
        if space.id == model.store.activeSpaceID {
            log(sender, .focusSpace, space: token, url: nil, .done("already on screen"))
            return .success(())
        }
        if let refusal = ScriptFocusRule.mayFocus(lastInput: model.lastPersonInput, questionOpen: isQuestionOpen, now: clock()) {
            return refused(refusal)
        }
        // The window's space changes; Darni stays where it is among the apps.
        model.asProgram { model.selectSpace(space.id) }
        log(sender, .focusSpace, space: token, url: nil, .done("switched"))
        return .success(())
    }

    func openURL(_ text: String, inSpace token: String, from sender: ScriptSender) -> Result<Void, ScriptRefusal> {
        guard let model else { return .failure(.switchOff) }
        var url: URL?
        let refused = { (refusal: ScriptRefusal) -> Result<Void, ScriptRefusal> in
            self.log(sender, .openURL, space: token, url: url, .refused(refusal))
            return .failure(refusal)
        }
        if let refusal = admit(.openURL, from: sender) { return refused(refusal) }
        switch ScriptURLPolicy.validate(text) {
        case .failure(let refusal): return refused(refusal)
        case .success(let valid): url = valid
        }
        guard let url else { return refused(.notWebAddress) }
        guard let space = ScriptSpaceListing.space(for: token, in: model.store, tokens: tokens) else { return refused(.unknownSpace) }
        let store = model.store
        // A new tab every time: never another tab's page (ruling 5).
        let tab = store.addTab(kind: .today, title: url.host ?? url.absoluteString, url: url, in: space.id)
        let selects = ScriptFocusRule.maySelectOpenedTab(lastInput: model.lastPersonInput, questionOpen: isQuestionOpen,
                                                         spaceOnScreen: space.id == store.activeSpaceID, now: clock())
        if selects { model.asProgram { model.selectTab(tab.id) } }
        model.showToast("Opened by \(Self.toastName(sender))", systemImage: "arrow.up.forward.app")
        log(sender, .openURL, space: token, url: url, .done(selects ? "opened, selected" : "opened in the background"))
        return .success(())
    }

    // MARK: Rules

    /// The switch, then the sender's rate limit. Nothing is queued.
    private func admit(_ command: ScriptCommand, from sender: ScriptSender) -> ScriptRefusal? {
        guard isAllowed else { return .switchOff }
        if case .refuse(let firstOfBurst) = limits.ask(command, by: sender.bundleID, at: clock()) {
            if firstOfBurst, command == .openURL {
                model?.showToast("\(Self.toastName(sender)) tried to open many tabs; Darni stopped it", systemImage: "hand.raised")
            }
            return .tooMany
        }
        return nil
    }

    var isQuestionOpen: Bool {
        if let questionOpen { return questionOpen() }
        return model?.holdsQuestionForOtherApps ?? true
    }

    private func log(_ sender: ScriptSender, _ command: ScriptCommand, space: String?, url: URL?, _ outcome: ScriptLogLine.Outcome) {
        writeLog(ScriptLogLine.make(sender: sender.bundleID, command: command, spaceToken: space, url: url, outcome: outcome))
    }

    /// The app's name as a toast shows it: one line, clipped.
    static func toastName(_ sender: ScriptSender) -> String {
        let name = sender.name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        guard !name.isEmpty else { return "An app" }
        return name.count > 32 ? name.prefix(31) + "…" : name
    }
}

extension BrowserViewModel {
    /// Something waits for the person's answer: a page's question on the shown
    /// tab (`PagePromptCenter.holdsQuestion`), one of Darni's own sheets or
    /// cards, the command bar, or any window's sheet or modal panel.
    var holdsQuestionForOtherApps: Bool {
        if isCommandBarPresented || isAirTrafficControlPresented || isExtensionReinstallPresented || isCapturePreviewPresented
            || pendingRename != nil || pendingDeletion != nil || pendingSpaceProfileChange != nil || pendingProfileMove != nil
            || shownTabGroupDeletionQuestion != nil
            || pendingLittleArcOpenIn != nil || pendingProfileRenameID != nil {
            return true
        }
        if let tab = store.selectedTab, shownEngine(for: tab)?.pagePrompts.holdsQuestion == true { return true }
        guard let app = NSApp else { return false }
        return app.modalWindow != nil || app.windows.contains { $0.attachedSheet != nil }
    }
}

// MARK: - The dictionary's commands (Darni.sdef)

/// Each command of Darni.sdef is its own class (ruling 7): Cocoa scripting
/// runs nothing else. A refusal is an AppleScript error with Darni's number
/// and text.
class DarniScriptCommand: NSScriptCommand {
    func refuse(_ refusal: ScriptRefusal) -> Any? {
        scriptErrorNumber = refusal.errorNumber
        scriptErrorString = refusal.message
        return nil
    }

    var controller: ScriptingController? { MainActor.assumeIsolated { ScriptingController.current } }

    var textArgument: String? { directParameter as? String }
}

@objc(DarniListSpacesCommand)
final class DarniListSpacesCommand: DarniScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let controller else { return refuse(.switchOff) }
            switch controller.listSpaces(from: .current()) {
            case .success(let rows): return rows.map { $0.record as NSDictionary } as NSArray
            case .failure(let refusal): return refuse(refusal)
            }
        }
    }
}

@objc(DarniFocusSpaceCommand)
final class DarniFocusSpaceCommand: DarniScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let controller else { return refuse(.switchOff) }
            switch controller.focusSpace(textArgument ?? "", from: .current()) {
            case .success: return nil
            case .failure(let refusal): return refuse(refusal)
            }
        }
    }
}

@objc(DarniOpenURLCommand)
final class DarniOpenURLCommand: DarniScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let controller else { return refuse(.switchOff) }
            let space = evaluatedArguments?["space"] as? String ?? ""
            switch controller.openURL(textArgument ?? "", inSpace: space, from: .current()) {
            case .success: return nil
            case .failure(let refusal): return refuse(refusal)
            }
        }
    }
}

/// The application's only properties in Darni.sdef: `name` and `version`
/// (ruling 7). Nothing else of the application or its delegate is reachable.
extension NSApplication {
    @objc var darniScriptName: String { "Darni" }

    @objc var darniScriptVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
