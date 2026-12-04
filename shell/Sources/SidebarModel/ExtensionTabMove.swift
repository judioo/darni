import Foundation

// tab/114 (security PRE-debugger-sessions-and-extension-tabs.md §3): an
// extension's tabs.move, answered by the shell. The engine has already refused
// other profiles, containers and off-the-record windows; here the shell keeps
// the person's sidebar theirs.

/// What the shell does with one tabs.move.
public enum ExtensionTabMoveDecision: Equatable, Sendable {
    /// Within its section: before `neighbour`, or at the end (nil).
    case reorder(before: UUID?)
    /// Into another space's Today section, as a Today tab.
    case toSpace(UUID)
    case decline(String)
}

public enum ExtensionTabMove {
    /// The first question of every move request (`tabs.move`, and `windows.create` with a
    /// `tabId`, which both reach the shell as a request of kind 5): is the engine's tab a row an
    /// extension may move at all? A pane of a split is not, wherever its split is: a move to
    /// another window would take it out of its split, and of its group (security, tab/122
    /// addition A). The request then fails as any declined move does, with no new text.
    public static func refusal(forTab tabID: UUID, in store: SidebarStore) -> String? {
        if store.paneSplitID(of: tabID) != nil { return "a pane of a split view" }
        guard case .tab? = store.entry(withID: tabID) else { return "not a sidebar tab" }
        return nil
    }

    /// - `kind`: the tab's kind. Only a Today tab moves, so a move never makes
    ///   a tab pinned, a favorite or part of a split, and never pushes one into
    ///   synced records by itself.
    /// - `inSplitOrGroup`: in a split, a folder or a tab group: those are the
    ///   person's arrangements, not the extension's.
    /// - `isShown`: selected in some window; moving it elsewhere would change
    ///   what is on screen, and a move never selects, shows or focuses.
    /// - `targetSpace`: the space the target window shows (nil: an extension's
    ///   own window, a Little Darni or private window, which a move does not enter).
    /// - `siblings`: the section's tabs in that window, in sidebar order, the tab included.
    public static func decide(tabID: UUID, kind: Tab.Kind, inSplitOrGroup: Bool, isShown: Bool,
                              sourceSpace: UUID?, targetSpace: UUID?, sameProfile: Bool,
                              index: Int, siblings: [UUID]) -> ExtensionTabMoveDecision {
        guard kind == .today, !inSplitOrGroup else { return .decline("only a plain Today tab moves") }
        guard let sourceSpace, let targetSpace else { return .decline("not a space's window") }
        guard sameProfile else { return .decline("another profile") }
        if targetSpace != sourceSpace {
            return isShown ? .decline("the tab is on screen") : .toSpace(targetSpace)
        }
        let others = siblings.filter { $0 != tabID }
        return .reorder(before: index >= 0 && index < others.count ? others[index] : nil)
    }
}

/// A per-extension budget of tab moves (tab/114) or group events (tab/116): 30 in 10 s
/// (security), one toast per burst. A refused one does nothing, then or later. One instance per kind.
public struct ExtensionEventRate: Equatable, Sendable {
    public static let limit = 30
    public static let window: TimeInterval = 10
    private var times: [String: [Date]] = [:]
    private var refusedInBurst: Set<String> = []

    public init() {}

    /// True when the move may go ahead. `firstRefusal` is true once per burst: the toast.
    public mutating func admit(_ extensionID: String, at now: Date) -> (allowed: Bool, firstRefusal: Bool) {
        var recent = (times[extensionID] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        if recent.count >= Self.limit {
            times[extensionID] = recent
            return (false, refusedInBurst.insert(extensionID).inserted)
        }
        recent.append(now)
        times[extensionID] = recent
        refusedInBurst.remove(extensionID)
        return (true, false)
    }
}
