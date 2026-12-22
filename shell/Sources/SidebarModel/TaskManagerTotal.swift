import Foundation

/// The Task Manager's total memory. Stub: nothing is counted yet.
public struct TaskManagerMemoryTotal: Equatable, Sendable {
    public var all: UInt64
    public var shown: UInt64?

    public init(all: UInt64, shown: UInt64? = nil) {
        self.all = all
        self.shown = shown
    }

    public static func make(
        groups: [TaskManagerGroup], stacks: [TaskManagerStack], filter: TaskManagerFilter, search: String, view: TaskManagerViewMode
    ) -> TaskManagerMemoryTotal {
        TaskManagerMemoryTotal(all: 0)
    }

    public var text: String { "" }
    public var accessibilityLabel: String { "" }
    public var help: String { "" }
}
