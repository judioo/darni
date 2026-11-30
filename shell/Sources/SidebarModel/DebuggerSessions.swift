import Foundation

// DB-01 (security, 2026-11-30): an extension that uses chrome.debugger can read
// and drive a tab, and Chrome shows "<extension> started debugging this
// browser" with Cancel. Darni's tabs are in no Chromium browser window, so that
// warning showed nowhere. The engine now says when a session starts and ends
// (ABI `debugger_sessions`); this is what the shell keeps of it, in memory
// only, and what it says. Keyed on chrome.debugger, whoever calls it.

/// One extension's debugger session on one target.
public struct DebuggerSession: Identifiable, Equatable, Sendable {
    /// The engine's session ID: Stop names it.
    public let id: UInt64
    /// The shell tab the target belongs to; nil for a target with no tab
    /// (another extension's worker, a browser-wide target).
    public var tabID: UUID?
    public var extensionID: String
    public var extensionName: String
    public var startedAt: Date

    public init(id: UInt64, tabID: UUID?, extensionID: String, extensionName: String, startedAt: Date = Date()) {
        self.id = id
        self.tabID = tabID
        self.extensionID = extensionID
        self.extensionName = extensionName
        self.startedAt = startedAt
    }
}

/// The open sessions. Shown from attach to detach, with no time limit; never
/// saved and never synced.
public struct DebuggerSessions: Equatable, Sendable {
    public private(set) var byID: [UInt64: DebuggerSession] = [:]

    public init() {}

    public var isEmpty: Bool { byID.isEmpty }

    /// An attach. A repeated ID replaces the old record.
    public mutating func attached(_ session: DebuggerSession) {
        byID[session.id] = session
    }

    /// A detach, for any reason (the extension's, the tab closing, a crash, Stop).
    @discardableResult
    public mutating func detached(_ id: UInt64) -> DebuggerSession? {
        byID.removeValue(forKey: id)
    }

    /// The tab closed: its sessions end with it (the engine also says so).
    public mutating func tabClosed(_ tabID: UUID) {
        byID = byID.filter { $0.value.tabID != tabID }
    }

    /// Oldest first.
    public func sessions(onTab tabID: UUID) -> [DebuggerSession] {
        byID.values.filter { $0.tabID == tabID }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    public func isDebugged(_ tabID: UUID) -> Bool {
        byID.values.contains { $0.tabID == tabID }
    }

    /// Every tab with a session.
    public var debuggedTabIDs: Set<UUID> { Set(byID.values.compactMap(\.tabID)) }

    /// Sessions on targets with no tab: said at the app level.
    public var withoutTab: [DebuggerSession] {
        byID.values.filter { $0.tabID == nil }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }
}

/// What the page strip, the row mark and the app-level notice say.
public enum DebuggerSessionText {
    /// Each extension once, in the order it started. Two extensions with the
    /// same name are told apart by the start of their IDs.
    public static func names(_ sessions: [DebuggerSession]) -> [String] {
        var seen = Set<String>()
        let distinct = sessions.filter { seen.insert($0.extensionID).inserted }
        let counts = Dictionary(grouping: distinct, by: \.extensionName).mapValues(\.count)
        return distinct.map { session in
            let name = session.extensionName.isEmpty ? "An extension" : session.extensionName
            return (counts[session.extensionName] ?? 0) > 1 ? "\(name) (\(session.extensionID.prefix(6)))" : name
        }
    }

    /// The strip over the page: "Claude is controlling this tab".
    public static func strip(_ sessions: [DebuggerSession]) -> String? {
        let names = names(sessions)
        switch names.count {
        case 0: return nil
        case 1: return "\(names[0]) is controlling this tab"
        case 2: return "\(names[0]) and \(names[1]) are controlling this tab"
        default: return "\(names[0]) and \(names.count - 1) other extensions are controlling this tab"
        }
    }

    /// The row mark's tooltip.
    public static func rowHelp(_ sessions: [DebuggerSession]) -> String? {
        strip(sessions).map { "\($0). Open the tab to stop it." }
    }

    /// The notice for sessions with no tab.
    public static func appNotice(_ sessions: [DebuggerSession]) -> String? {
        let names = names(sessions)
        guard !names.isEmpty else { return nil }
        return names.count == 1 ? "\(names[0]) is using the debugger outside your tabs"
            : "\(names.count) extensions are using the debugger outside your tabs"
    }

    public static let stopLabel = "Stop"
    /// The space icon's tooltip when a tab in that space is controlled.
    public static let spaceHelp = "An extension is controlling a tab in this space"
}
