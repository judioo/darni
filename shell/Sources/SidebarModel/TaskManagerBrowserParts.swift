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
        []
    }
}

/// What the Task Manager's own refresh costs: the main thread's CPU time for
/// each reading (naming the tabs, building the rows, drawing the window), as
/// a percent of one core over the last few seconds. It is part of the app's
/// own figure, and shown as such.
public struct TaskManagerOwnCost: Equatable, Sendable {
    /// The span the percent is over.
    public static let window: TimeInterval = 10

    public init() {}

    /// `cpuSeconds` of work for the reading taken at `time`; a second call for
    /// the same reading (its drawing, measured later) adds to it.
    public mutating func add(cpuSeconds: Double, at time: TimeInterval) {}

    /// Percent of one core; nil until two readings are in.
    public var percent: Double? { nil }

    public mutating func reset() {}
}

extension TaskManagerHelp {
    /// The CPU column's header tooltip.
    public static let cpuHeader = estimate

    /// The grey words after Darni's row.
    public static let browserNote = "app, GPU and engine services"

    /// An extension's process, as the inspector says it. `pages`: what the
    /// shell has open there (`TaskManagerTask.extensionPages`).
    public static func extensionProcess(pages: [String]) -> String {
        "The extension's background page or service worker"
    }

    /// The tooltip of Darni's figure cells; nil for another stack.
    public static func browserCell(_ stack: TaskManagerStack) -> String? {
        nil
    }

    /// The inspector's line for the window's own cost; nil before it is known.
    public static func ownCost(_ percent: Double?) -> String? {
        nil
    }
}
