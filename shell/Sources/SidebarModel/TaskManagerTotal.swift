import Foundation

/// The Task Manager's total memory (owner, 2026-12-22): one figure for all of
/// Darni, the same in the List, the Heat grid and the Memory map, in the
/// window's bottom bar beside End task. The List's top row, "Darni", is only
/// Darni's own processes, and was read as the whole.
///
/// - `all`: the footprint of every process of Darni's, each counted once
///   however many tabs share it: the app, the GPU process and the engine's
///   services, the tabs' pages and frames, the extensions, what a closed tab
///   left running. An unloaded tab has no process and adds nothing; nor does
///   the memory its unload gave back (the map's dashed tiles).
/// - `shown`: when a filter or a search narrows the view, what the view shows
///   of it, as its rows (the List) or its tiles (the Heat grid, the Memory
///   map) add up: "840 MB of 1.5 GB". nil: the view shows everything.
///
/// Is the sum fair? Each process's figure is its physical footprint
/// (`phys_footprint`), the figure Activity Monitor's Memory column shows, and
/// adding it up over the processes is how Chrome totals its own memory. It is
/// close, not exact: macOS may count memory that processes share (graphics
/// buffers, shared memory between the engine's processes) in one of them or
/// in each, where the rows split a shared process evenly between its tabs.
public struct TaskManagerMemoryTotal: Equatable, Sendable {
    public var all: UInt64
    public var shown: UInt64?

    public init(all: UInt64, shown: UInt64? = nil) {
        self.all = all
        self.shown = shown
    }

    /// `groups`: the reading's processes, one each; `stacks`: the same under
    /// their tabs. What is shown follows the view: the List's Subframes and
    /// Browser list processes, each counted once; its other filters, and the
    /// Heat grid and the Memory map, show stacks, each with its share.
    public static func make(
        groups: [TaskManagerGroup], stacks: [TaskManagerStack], filter: TaskManagerFilter, search: String, view: TaskManagerViewMode
    ) -> TaskManagerMemoryTotal {
        var seen = Set<Int32>()
        let all = groups.reduce(UInt64(0)) { seen.insert($1.pid).inserted ? $0 + $1.memoryFootprint : $0 }
        let narrowed = filter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard narrowed else { return TaskManagerMemoryTotal(all: all) }
        let shown: UInt64
        switch view {
        case .list where filter.isFlat:
            // A frame's process two tabs share is a row under each: once here.
            var pids = Set<Int32>()
            shown = TaskManagerRows.rows(stacks, filter: filter, search: search).reduce(0) { sum, row in
                guard let pid = row.pids.first, pids.insert(pid).inserted else { return sum }
                return sum + (row.memoryFootprint ?? 0)
            }
        case .list:
            shown = TaskManagerRows.rows(stacks, filter: filter, search: search)
                .reduce(0) { $1.level == 0 ? $0 + ($1.memoryFootprint ?? 0) : $0 }
        case .heatGrid, .memoryMap:
            shown = TaskManagerRows.visibleStacks(stacks, filter: filter, search: search).reduce(0) { $0 + ($1.memoryFootprint ?? 0) }
        }
        return TaskManagerMemoryTotal(all: all, shown: shown)
    }

    /// "Total 6.2 GB"; narrowed, "1.9 GB of 6.2 GB".
    public var text: String {
        let total = TaskManagerFormat.memory(all)
        guard let shown else { return "Total \(total)" }
        return "\(TaskManagerFormat.memory(shown)) of \(total)"
    }

    public var accessibilityLabel: String {
        let total = TaskManagerFormat.memory(all)
        guard let shown else { return "Total memory: \(total)" }
        return "Shown: \(TaskManagerFormat.memory(shown)) of \(total) total memory"
    }

    /// The tooltip: what is counted, how, and how close it is.
    public var help: String {
        let counted = "\(Brand.name)'s memory in all: the app, the GPU process, the engine's services, tabs and their frames, "
            + "and extensions. Each process counts once, however many tabs share it. Unloaded tabs use none.\n"
            + "It adds up each process's memory footprint, the figure Activity Monitor shows for it. "
            + "It's close, not exact: memory that processes share may be counted in one of them or in each."
        guard let shown else { return counted }
        return "\(TaskManagerFormat.memory(shown)): what the filter and search show, as this view adds it up.\n" + counted
    }
}
