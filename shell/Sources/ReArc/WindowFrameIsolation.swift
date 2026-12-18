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
