import AppKit
import SidebarModel

/// Window frames and positions saved in the person's preferences (com.rearc.browser) are kept
/// apart for launches that aren't the person's own: a launch on another data folder, the release
/// self-test, the launch probe and the bench. Those save under names ending in ".isolated",
/// so they never move or resize the person's windows (12-01: the 159 RC self-test wrote the
/// Settings and Task Manager frames into the person's domain). `ReArcMain` decides once,
/// before any window exists. Whose run it is comes from the one rule, `PersonalResource`.
enum WindowFrameIsolation {
    nonisolated(unsafe) private(set) static var isOn = !PersonalResource.windowFrames.isPersons

    /// `notPersons`: the run is not the person's own (`PersonalResource.windowFrames`).
    static func decide(selfTest: Bool, launchProbe: Bool, bench: Bool, notPersons: Bool = !PersonalResource.windowFrames.isPersons) {
        isOn = notPersons || selfTest || launchProbe || bench
    }

    /// `base`, or `base.isolated` for a launch that isn't the person's.
    static func name(_ base: String) -> String {
        isOn ? base + ".isolated" : base
    }

    // MARK: Where the frames are kept (security QD-06)

    /// AppKit's frame autosave writes the app's own domain, which for a real-ID QA or self-test copy
    /// is the person's `com.rearc.browser`: the 12-19 RC self-test added its two ".isolated" frames
    /// there. A launch that isn't the person's keeps its frames in this scratch domain instead.
    static let scratchDomain = "darni-isolated-window-frames"
    nonisolated(unsafe) static let scratchDefaults = UserDefaults(suiteName: scratchDomain)!

    /// The store window frames go to: the app's own defaults for the person's launch, the scratch
    /// domain for any other.
    static var frameDefaults: UserDefaults { isOn ? scratchDefaults : .standard }

    /// The key AppKit uses for a frame saved under `name`.
    static func frameKey(_ name: String) -> String { "NSWindow Frame " + name }

    /// Puts `window` where it was left under `base`; false when nothing was saved. The person's
    /// launch reads AppKit's own autosave, any other launch the scratch domain.
    @MainActor @discardableResult
    static func restoreFrame(of window: NSWindow, base: String) -> Bool {
        let name = name(base)
        guard isOn else { return window.setFrameUsingName(name) }
        guard let saved = scratchDefaults.string(forKey: frameKey(name)), !saved.isEmpty else { return false }
        window.setFrame(from: saved)
        return true
    }

    /// Keeps `window`'s frame under `base` from now on, as AppKit's autosave does (saved now, and
    /// again at every move and resize): through AppKit for the person's launch, in the scratch
    /// domain for any other, so such a launch never writes a frame into the app's own domain.
    @MainActor
    static func autosaveFrame(of window: NSWindow, base: String) {
        let name = name(base)
        guard isOn else {
            window.setFrameAutosaveName(name)
            return
        }
        ScratchFrameAutosave.attach(to: window, key: frameKey(name), defaults: scratchDefaults)
    }
}

/// AppKit's frame autosave, for a launch that isn't the person's: the frame goes to a scratch
/// domain. It lives as long as its window.
@MainActor
private final class ScratchFrameAutosave: NSObject {
    private static var associationKey: UInt8 = 0
    private let key: String
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []

    private init(key: String, defaults: UserDefaults) {
        self.key = key
        self.defaults = defaults
    }

    static func attach(to window: NSWindow, key: String, defaults: UserDefaults) {
        let autosave = ScratchFrameAutosave(key: key, defaults: defaults)
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            autosave.observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak autosave, weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    autosave?.save(window)
                }
            })
        }
        autosave.save(window)
        objc_setAssociatedObject(window, &associationKey, autosave, .OBJC_ASSOCIATION_RETAIN)
    }

    private func save(_ window: NSWindow) {
        defaults.set(window.frameDescriptor, forKey: key)
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

/// The frames AppKit saves for its own windows ("NSWindow Frame <name>", such as the spell
/// checker's substitutions panel), which have no name Darni chooses. A run that isn't the
/// person's takes them as they were at its start and puts back any it changed, added or
/// removed before it ends.
struct AppKitWindowFrames {
    static let prefix = "NSWindow Frame "
    let defaults: UserDefaults
    let before: [String: Any]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        before = Self.frames(in: defaults)
    }

    static func frames(in defaults: UserDefaults) -> [String: Any] {
        defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(prefix) }
    }

    /// Puts back every frame the run changed, added or removed; returns their keys.
    @discardableResult
    func restore() -> [String] {
        let now = Self.frames(in: defaults)
        var restored: [String] = []
        for key in Set(now.keys).union(before.keys).sorted() {
            let old = before[key] as AnyObject?, new = now[key] as AnyObject?
            if let old, let new, old.isEqual(new) { continue }
            if old == nil && new == nil { continue }
            if let value = before[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            restored.append(key)
        }
        return restored
    }
}
