import Foundation

// What Darni's own row adds up (owner, 12-16: the Darni row read ≈ 98.9 %
// CPU): the app process, the GPU process, the engine's services and the
// renderers no tab holds, each a part with its own figures. Also what the
// Task Manager's own refresh costs, measured and shown, not hidden.

/// One part of Darni's own stack (`TaskManagerStack.browserParts`).
public struct TaskManagerBrowserPart: Equatable, Sendable {
    public enum Kind: CaseIterable, Equatable, Sendable {
        /// Darni's own process: the Swift shell, AppKit and Chromium's UI thread.
        case app
        case gpu
        case network
        case storage
        /// Audio, video capture and decoding.
        case media
        /// The engine's other utilities.
        case services
        /// Renderers no tab of the person's holds: spare pages, Chromium's spare, a leftover.
        case pages

        public var title: String {
            switch self {
            case .app: return "\(Brand.name) app"
            case .gpu: return "Graphics (GPU process)"
            case .network: return "Network service"
            case .storage: return "Storage service"
            case .media: return "Audio and video services"
            case .services: return "Other engine services"
            case .pages: return "Pages no tab holds"
            }
        }

        /// The part's grey line in the inspector.
        public var explanation: String {
            switch self {
            case .app: return "\(Brand.name) itself: windows, the sidebar, this window, and the engine's own UI work."
            case .gpu: return "Draws every tab's pages and plays their video, the tab on screen too."
            case .network: return "Every tab's requests and downloads."
            case .storage: return "Every site's saved data: databases, caches and cookies on disk."
            case .media: return "Sound and video for every tab: playing, capture and decoding."
            case .services: return "Other helpers the engine shares between tabs."
            case .pages: return "Renderers no tab of yours holds: pages kept ready for Peek or Little \(Brand.name), "
                + "the engine's spare, one kept after an unload, or a leftover page."
            }
        }
    }

    public var kind: Kind
    /// The processes' own rows ("GPU Process", "Utility: Audio Service").
    public var processes: [String]
    public var pids: [Int32]
    public var memoryFootprint: UInt64
    /// Percent of one core; nil when no process of the part has a figure yet.
    public var cpuPercent: Double?

    public init(kind: Kind, processes: [String], pids: [Int32], memoryFootprint: UInt64, cpuPercent: Double?) {
        self.kind = kind
        self.processes = processes
        self.pids = pids
        self.memoryFootprint = memoryFootprint
        self.cpuPercent = cpuPercent
    }

    public var title: String { kind.title }
}

extension TaskManagerStack {
    /// Darni's own stack in parts, in `Kind`'s order, each part with a process; empty for any other stack.
    public var browserParts: [TaskManagerBrowserPart] {
        guard kind == .browser else { return [] }
        var byKind: [TaskManagerBrowserPart.Kind: [Member]] = [:]
        for member in members { byKind[TaskManagerBrowserPart.Kind.of(member), default: []].append(member) }
        return TaskManagerBrowserPart.Kind.allCases.compactMap { kind -> TaskManagerBrowserPart? in
            guard let members = byKind[kind] else { return nil }
            // Darni's own processes are its alone: each counts whole (its share is 1).
            let cpu = members.compactMap { member in member.usage.cpuPercent.map { $0 * member.share } }
            return TaskManagerBrowserPart(
                kind: kind, processes: members.map(\.task.title), pids: members.map(\.pid),
                memoryFootprint: UInt64(members.reduce(0.0) { $0 + Double($1.memoryFootprint) * $1.share }.rounded()),
                cpuPercent: cpu.isEmpty ? nil : cpu.reduce(0, +)
            )
        }
    }
}

extension TaskManagerBrowserPart.Kind {
    /// Which part a process of Darni's own stack is. A utility by its row's
    /// name (`TaskManagerRows.utilityName`, or the engine's title for it).
    static func of(_ member: TaskManagerStack.Member) -> Self {
        switch member.processKind {
        case .browser: return .app
        case .gpu: return .gpu
        case .renderer: return .pages
        case .other: return .services
        case .utility:
            let name = member.task.title.lowercased()
            if name.contains("network") { return .network }
            if name.contains("storage") { return .storage }
            if ["audio", "video", "media", "capture", "cdm"].contains(where: name.contains) { return .media }
            return .services
        }
    }
}

/// What the Task Manager's own refresh costs: the main thread's CPU time for
/// each reading (parsing the engine's answer, naming the tabs, building the
/// rows, drawing the window), as a percent of one core over the last few
/// seconds. It is part of the app's own figure, and shown as such. The
/// engine's own pass over its processes (tab/063 `FillUsage`, in C++ on the
/// same thread) is not measured from the shell.
public struct TaskManagerOwnCost: Equatable, Sendable {
    /// The span the percent is over.
    public static let window: TimeInterval = 10

    /// Each reading's work, oldest first.
    private var entries: [(time: TimeInterval, cpuSeconds: Double)] = []

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.entries.map(\.time) == b.entries.map(\.time) && a.entries.map(\.cpuSeconds) == b.entries.map(\.cpuSeconds)
    }

    /// `cpuSeconds` of work for the reading taken at `time`; a second call for
    /// the same reading (its drawing, measured later) adds to it.
    public mutating func add(cpuSeconds: Double, at time: TimeInterval) {
        if let index = entries.lastIndex(where: { $0.time == time }) {
            entries[index].cpuSeconds += max(0, cpuSeconds)
        } else {
            entries.append((time, max(0, cpuSeconds)))
            entries.sort { $0.time < $1.time }
        }
        if let newest = entries.last?.time { entries.removeAll { $0.time < newest - Self.window } }
    }

    /// Percent of one core; nil until two readings are in. The work of every
    /// reading but the newest, over the time from the oldest to the newest:
    /// the newest one's drawing is not measured yet.
    public var percent: Double? {
        guard entries.count >= 2, let first = entries.first?.time, let last = entries.last?.time, last > first else { return nil }
        return entries.dropLast().reduce(0) { $0 + $1.cpuSeconds } / (last - first) * 100
    }

    public mutating func reset() { entries = [] }
}

extension TaskManagerHelp {
    /// The CPU column's header tooltip.
    public static let cpuHeader = "Percent of one core: a process busy on several cores passes 100. "
        + estimate + " \(Brand.name)'s row adds up the app, the GPU process, the engine's services and pages no tab holds."

    /// The grey words after Darni's row.
    public static let browserNote = "app, GPU and engine services"

    /// An extension's process, as the inspector says it. `pages`: what the
    /// shell has open there (`TaskManagerTask.extensionPages`).
    /// The engine reports only that a process is an extension's, and which
    /// one (`task_manager`, tab/094): not whether its service worker or an
    /// offscreen document runs in it. Chromium keeps all of one extension's
    /// work in a profile in one process, and this engine runs no Manifest V2
    /// background page. The pages are what the shell itself has open there.
    public static func extensionProcess(pages: [String]) -> String {
        guard !pages.isEmpty else {
            return "The extension's own process: its service worker or an offscreen document. "
                + "The engine doesn't report which of them is running now"
        }
        let listed = pages.count == 1 ? pages[0] : pages.dropLast().joined(separator: ", ") + " and " + pages[pages.count - 1]
        return "The extension's own process: its open \(listed), and its service worker or an offscreen document "
            + "if one is running (the engine doesn't report which)"
    }

    /// The tooltip of Darni's figure cells; nil for another stack.
    public static func browserCell(_ stack: TaskManagerStack) -> String? {
        guard stack.kind == .browser else { return nil }
        let adds = "\(Brand.name)'s row adds up the app, the GPU process, the engine's services and pages no tab holds: open it to see each."
        let busiest = stack.browserParts.filter { ($0.cpuPercent ?? 0) > 0 }.max { ($0.cpuPercent ?? 0) < ($1.cpuPercent ?? 0) }
        guard let busiest, let cpu = busiest.cpuPercent else { return adds }
        return adds + " Busiest now: \(busiest.title), \(TaskManagerFormat.cpu(cpu)) % of one core."
    }

    /// The inspector's line for the window's own cost; nil before it is known.
    public static func ownCost(_ percent: Double?) -> String? {
        guard let percent else { return nil }
        return "Of which this window's own refresh: ≈ \(TaskManagerFormat.cpu(percent)) % of one core (naming the processes, building the rows, drawing them). "
            + "It stops when the window closes."
    }
}
