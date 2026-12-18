import Foundation

// The Task Manager window (Window › Task Manager), after Chrome's: every
// engine process with the tasks it runs, its memory, CPU and network use.
// The engine lists processes (`ReArcEngineGetProcesses`); the shell knows
// what the tabs, profiles and extensions in them are called. Everything
// here is the arithmetic between the two, so it can be tested with made-up
// process lists.

/// One engine process, as one reading of the engine's list has it.
public struct TaskManagerProcess: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case browser, renderer, gpu, utility, other
    }

    /// What an engine with `task_manager` (ABI 1.65) adds to the list.
    public struct Details: Equatable, Sendable {
        /// The tabs whose page (primary main frame) runs here.
        public var mainFrameTabIDs: [UInt64]
        /// The tabs that only have a frame of another site of their page
        /// here. A tab in `tabIDs` and in neither list has a page kept for
        /// Back here, or one loading ahead: nothing the person sees.
        public var subframeTabIDs: [UInt64]
        /// The site of those frames.
        public var site: String
        /// An extension process: which extension.
        public var extensionID: String
        public var extensionName: String
        /// Chromium's warmed-up renderer that no page uses yet.
        public var isSpare: Bool
        /// The process's name as Chromium shows it ("Network Service").
        public var title: String
        /// Bytes received and sent for this process since the engine started.
        public var networkBytes: UInt64

        public init(
            mainFrameTabIDs: [UInt64] = [], subframeTabIDs: [UInt64] = [], site: String = "", extensionID: String = "",
            extensionName: String = "", isSpare: Bool = false, title: String = "", networkBytes: UInt64 = 0
        ) {
            self.mainFrameTabIDs = mainFrameTabIDs
            self.subframeTabIDs = subframeTabIDs
            self.site = site
            self.extensionID = extensionID
            self.extensionName = extensionName
            self.isSpare = isSpare
            self.title = title
            self.networkBytes = networkBytes
        }

        /// The engine's `details_json` (`ReArcEngineGetProcessDetails`): an
        /// object keyed by pid. 64-bit numbers come as strings; a key the
        /// shell does not know is ignored, a missing one keeps its default.
        public static func byProcess(json: String) -> [Int32: Details] {
            guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]] else {
                return [:]
            }
            var result: [Int32: Details] = [:]
            for (key, entry) in object {
                guard let pid = Int32(key) else { continue }
                var details = Details()
                details.mainFrameTabIDs = (entry["main_frame_tabs"] as? [String] ?? []).compactMap { UInt64($0) }
                details.subframeTabIDs = (entry["subframe_tabs"] as? [String] ?? []).compactMap { UInt64($0) }
                details.site = entry["site"] as? String ?? ""
                details.extensionID = entry["extension_id"] as? String ?? ""
                details.extensionName = entry["extension_name"] as? String ?? ""
                details.isSpare = entry["spare"] as? Bool ?? false
                details.title = entry["title"] as? String ?? ""
                details.networkBytes = (entry["network_bytes"] as? String).flatMap { UInt64($0) } ?? 0
                result[pid] = details
            }
            return result
        }
    }

    public var pid: Int32
    public var kind: Kind
    /// A utility's service name; empty for the others.
    public var name: String
    /// The engine's profile ID of a renderer, 0 for none.
    public var profileID: UInt64
    public var isExtension: Bool
    /// Engine tab IDs with a frame in this process.
    public var tabIDs: [UInt64]
    /// `phys_footprint`, Activity Monitor's Memory column.
    public var memoryFootprint: UInt64
    /// User and system CPU time since the process started.
    public var cpuMicros: Int64
    /// nil from an engine without `task_manager`.
    public var details: Details?

    public init(
        pid: Int32, kind: Kind, name: String = "", profileID: UInt64 = 0, isExtension: Bool = false,
        tabIDs: [UInt64] = [], memoryFootprint: UInt64 = 0, cpuMicros: Int64 = 0, details: Details? = nil
    ) {
        self.pid = pid
        self.kind = kind
        self.name = name
        self.profileID = profileID
        self.isExtension = isExtension
        self.tabIDs = tabIDs
        self.memoryFootprint = memoryFootprint
        self.cpuMicros = cpuMicros
        self.details = details
    }
}

/// What holds a live page's engine, as the Task Manager lists the page
/// (`TaskManagerDirectory.Tab.live`). A page held by none of these is a leftover.
public enum TaskManagerPageHolder: Equatable, Sendable {
    /// A tab of a space, with tab sleep's State and Idle.
    case sidebarTab(TaskManagerTabSleep)
    /// A blank page Darni keeps ready ("Peek", "Little Darni").
    case spare(String)
    /// A page in another role the person uses (In use).
    case page(TaskManagerPage)
}

/// A process a closed tab left running: the engine lists no tab for it any
/// more, and the history remembers whose it was (`TaskManagerHistory.closedTabProcesses`).
/// A renderer outlives its tab while a service worker or a shared worker of
/// the site runs in it, or while the page's last work (an unload handler, a
/// request sent as the page went) finishes.
public struct TaskManagerClosedTab: Equatable, Sendable {
    /// The closed tab's history key: its processes make one stack, filed under it.
    public var key: String
    /// The tab's title at its last reading.
    public var name: String
    /// The process's CPU total at the reading before the close: a smaller
    /// total now is another process that got the pid.
    public var cpuMicros: Int64

    public init(key: String, name: String, cpuMicros: Int64 = 0) {
        self.key = key
        self.name = name
        self.cpuMicros = cpuMicros
    }

    /// "Closed tab: Mail, still running".
    public var title: String { title(container: nil) }

    /// The same for a tab of a container, named as the container's chip names
    /// it ("Closed tab: Mail (Container: Shopping), still running"), so the
    /// same site closed in two containers, or in one and in its profile, is
    /// not taken for the other. The Profile column has the profile, as for an open tab.
    public func title(container: String?) -> String {
        let place = container.flatMap { $0.isEmpty ? nil : " (\(TaskManagerRows.containerLabel($0)))" } ?? ""
        return name.isEmpty ? "Closed tab\(place), still running" : "Closed tab: \(name)\(place), still running"
    }

    /// The stack of a closed tab's processes.
    public static func stackID(key: String) -> String { "closed/\(key)" }
}

/// What the shell calls the things the engine lists by ID.
public struct TaskManagerDirectory: Equatable, Sendable {
    public struct Tab: Equatable, Sendable {
        public var title: String
        /// A page of a private window.
        public var isPrivate: Bool
        /// The extension whose page this tab shows (a popup, a side panel, an options page).
        public var extensionID: String?
        /// The State and Idle cells: tab sleep's for a tab of the sidebar's,
        /// In use for a page in another role (`page`). nil only for a spare
        /// page and a leftover, which are listed in Darni's own stack.
        public var sleep: TaskManagerTabSleep?
        /// The shell's tab this page is (its `TaskManagerUnloadedTab.id`), so
        /// a tab listed with a page is not also listed as unloaded.
        public var sidebarID: String?
        /// The page's committed address without its fragment, for the history:
        /// a new one starts the growth rule's window again (`TaskManagerHistory`).
        public var pageURL: String?
        /// The page is loading (a reload or a navigation): the growth rule's window starts again.
        public var isLoading: Bool
        /// A blank page Darni keeps ready so a Peek or a Little Darni window
        /// opens at once ("Peek", "Little Darni"): never navigated, no tab of
        /// the person's. Its process is listed in Darni's own stack as
        /// "Spare page: Peek", not as a tab.
        public var spare: String?
        /// A page the person uses that is not a tab of a space (a Peek, a
        /// Little Darni window...): its row says what it is ("Peek: Wikipedia")
        /// and its State is In use.
        public var page: TaskManagerPage?
        /// A page nothing of Darni's holds any more: no tab, Peek, window,
        /// tool or spare. Not a page of the person's: its process is listed
        /// in Darni's own stack as "Leftover page: <title>", never as a tab with no State.
        public var isLeftover: Bool

        public init(
            title: String, isPrivate: Bool = false, extensionID: String? = nil, sleep: TaskManagerTabSleep? = nil,
            sidebarID: String? = nil, pageURL: String? = nil, isLoading: Bool = false, spare: String? = nil,
            page: TaskManagerPage? = nil, isLeftover: Bool = false
        ) {
            self.title = title
            self.isPrivate = isPrivate
            self.extensionID = extensionID
            self.sleep = sleep
            self.sidebarID = sidebarID
            self.pageURL = pageURL
            self.isLoading = isLoading
            self.spare = spare
            self.page = page
            self.isLeftover = isLeftover
        }

        /// A spare page Darni keeps ready (`spare`).
        public static func spare(_ name: String) -> Tab { Tab(title: name, spare: name) }

        /// A live page, by what holds its engine (`TaskManagerPageHolder`; nil:
        /// nothing does, a leftover). A sidebar tab has tab sleep's State; a
        /// page in another role is In use; a spare and a leftover are Darni's
        /// own. Every page the Tabs filter lists has a State.
        public static func live(
            title: String, holder: TaskManagerPageHolder?, isPrivate: Bool = false, extensionID: String? = nil,
            sidebarID: String? = nil, pageURL: String? = nil, isLoading: Bool = false
        ) -> Tab {
            switch holder {
            case .spare(let name)?:
                return .spare(name)
            case .sidebarTab(let sleep)?:
                return Tab(title: title, isPrivate: isPrivate, extensionID: extensionID, sleep: sleep, sidebarID: sidebarID,
                           pageURL: pageURL, isLoading: isLoading)
            case .page(let page)?:
                return Tab(title: title, isPrivate: isPrivate, extensionID: extensionID, sleep: TaskManagerTabSleep(state: .inUse(page)),
                           sidebarID: sidebarID, pageURL: pageURL, isLoading: isLoading, page: page)
            case nil:
                return Tab(title: title, isPrivate: isPrivate, extensionID: extensionID, sidebarID: sidebarID, pageURL: pageURL,
                           isLoading: isLoading, isLeftover: true)
            }
        }

        /// The row's title before the page's own: "Tab", "Private tab", "Peek".
        public var label: String { page?.label ?? (isPrivate ? "Private tab" : "Tab") }

        /// Unloaded: Chromium's discard keeps the tab's main frame, emptied,
        /// in its renderer, so the engine still lists the tab in that
        /// process. Nothing of the page is in memory: no task of the process.
        /// A spare page and a leftover are not pages of the person's either.
        public var hasPage: Bool { sleep?.state != .unloaded && spare == nil && !isLeftover }
    }

    /// By engine tab ID. A tab the shell has no page for is left out.
    public var tabs: [UInt64: Tab]
    /// Profile names by engine profile ID.
    public var profiles: [UInt64: String]
    /// Extension names by extension ID.
    public var extensions: [String: String]
    /// Tabs of the sidebar with no page in memory. Each shows as a row of
    /// its own, unless a tab in `tabs` with a page is the same sidebar tab.
    public var unloadedTabs: [TaskManagerUnloadedTab]
    /// Tab sleep's settings, for the State column's help. nil: no tab sleeps (no engine).
    public var sleepSettings: TaskManagerSleepSettings?
    /// The processes closed tabs had at their last reading, by pid. One still
    /// running with no page of the shell's is listed as that closed tab's,
    /// not in Darni's own stack.
    public var closedTabs: [Int32: TaskManagerClosedTab]
    /// Container names by engine profile ID, for the engine profiles that are
    /// a container's (`SidebarStore.containerLabel`): a closed tab's process
    /// of one says which (`TaskManagerClosedTab.title(container:)`).
    public var containers: [UInt64: String]

    public init(
        tabs: [UInt64: Tab] = [:], profiles: [UInt64: String] = [:], extensions: [String: String] = [:],
        unloadedTabs: [TaskManagerUnloadedTab] = [], sleepSettings: TaskManagerSleepSettings? = nil,
        closedTabs: [Int32: TaskManagerClosedTab] = [:], containers: [UInt64: String] = [:]
    ) {
        self.containers = containers
        self.tabs = tabs
        self.profiles = profiles
        self.extensions = extensions
        self.unloadedTabs = unloadedTabs
        self.sleepSettings = sleepSettings
        self.closedTabs = closedTabs
    }
}

/// What a process used between two readings. nil: not known (the first
/// reading, a process that just started, an engine that does not count it).
public struct TaskManagerUsage: Equatable, Sendable {
    /// Percent of one core, so a busy process on several cores passes 100.
    public var cpuPercent: Double?
    public var networkBytesPerSecond: Double?

    public init(cpuPercent: Double? = nil, networkBytesPerSecond: Double? = nil) {
        self.cpuPercent = cpuPercent
        self.networkBytesPerSecond = networkBytesPerSecond
    }
}

/// Turns the engine's running totals into rates over the refresh interval.
public struct TaskManagerSampler: Equatable, Sendable {
    private struct Reading: Equatable, Sendable {
        var cpuMicros: Int64
        var networkBytes: UInt64?
    }

    private var previous: [Int32: Reading] = [:]
    private var previousTime: TimeInterval?

    public init() {}

    /// Forgets the last reading: the next one has nothing to compare with.
    public mutating func reset() {
        previous = [:]
        previousTime = nil
    }

    /// `time` is a clock that never goes back, in seconds. A total that
    /// went down belongs to a new process with a reused pid: no rate.
    public mutating func usage(of processes: [TaskManagerProcess], at time: TimeInterval) -> [Int32: TaskManagerUsage] {
        let elapsed = previousTime.map { time - $0 } ?? 0
        var result: [Int32: TaskManagerUsage] = [:]
        var readings: [Int32: Reading] = [:]
        for process in processes {
            let reading = Reading(cpuMicros: process.cpuMicros, networkBytes: process.details?.networkBytes)
            readings[process.pid] = reading
            guard elapsed > 0, let before = previous[process.pid], reading.cpuMicros >= before.cpuMicros else {
                result[process.pid] = TaskManagerUsage()
                continue
            }
            var usage = TaskManagerUsage(cpuPercent: Double(reading.cpuMicros - before.cpuMicros) / (elapsed * 1_000_000) * 100)
            if let now = reading.networkBytes, let then = before.networkBytes, now >= then {
                usage.networkBytesPerSecond = Double(now - then) / elapsed
            }
            result[process.pid] = usage
        }
        previous = readings
        previousTime = time
        return result
    }
}

/// One line of the table: a tab, a frame, an extension or the process itself.
public struct TaskManagerTask: Equatable, Identifiable, Sendable {
    public enum Icon: Equatable, Sendable {
        /// ReArc's own icon.
        case browser
        /// The page's site icon, by engine tab ID.
        case tab(UInt64)
        /// The extension's icon; nil when the shell cannot tell which extension.
        case browserExtension(String?)
        /// The engine's own helpers.
        case system
        /// A frame of a tab's page, under the tab's row.
        case frame
        /// A tab of the sidebar with no page in memory, by its sidebar ID.
        case sidebarTab(String)
        /// The folded "Not loaded" group.
        case notLoadedGroup
        /// What a closed tab left running (`TaskManagerClosedTab`).
        case closedTab
    }

    /// What the task is, for the filter and for its tab's stack.
    public enum Kind: Equatable, Sendable {
        /// Darni's own process.
        case browser
        /// The engine's helpers: the GPU process, utilities, a renderer with no page of the shell's.
        case helper
        /// A tab's page (its main frame).
        case tab
        /// A frame of another site in a tab's page.
        case subframe
        case browserExtension
        /// A process a closed tab left running (`TaskManagerClosedTab`).
        case closedTab
    }

    /// The same from one reading to the next.
    public var id: String
    public var title: String
    public var icon: Icon
    public var kind: Kind
    /// The site of a page's or a frame's process ("https://mail.google.com/"); empty when not known.
    public var site: String
    /// An extension's process: its pages the shell has open there (`TaskManagerHelp.extensionProcess`).
    public var extensionPages: [String] = []
    /// A renderer whose page nothing of Darni's holds ("Leftover page: …"), which the
    /// leftover check closes (`TaskManagerDirectory.Tab.isLeftover`, `LeftoverPageSweep`).
    public var isLeftoverPage = false

    public init(id: String, title: String, icon: Icon, kind: Kind = .helper, site: String = "") {
        self.id = id
        self.title = title
        self.icon = icon
        self.kind = kind
        self.site = site
    }

    /// The engine tab of a "Tab:" or "Subframe:" task.
    public var engineTabID: UInt64? {
        if case .tab(let id) = icon { return id }
        return nil
    }
}

/// One process and the tasks that share it.
public struct TaskManagerGroup: Equatable, Sendable {
    public var pid: Int32
    public var kind: TaskManagerProcess.Kind
    /// At least one.
    public var tasks: [TaskManagerTask]
    public var profile: String
    public var memoryFootprint: UInt64
    public var usage: TaskManagerUsage
    /// The tabs that stop working when this process ends, by title.
    public var tabTitles: [String]
    /// CPU time since the process started (the engine's running total).
    public var cpuMicros: Int64 = 0
    /// Every engine tab with a frame here, the shell's or not (`TaskManagerProcess.tabIDs`).
    public var tabIDs: [UInt64] = []
    /// The engine's profile of a renderer, 0 for none (`TaskManagerProcess.profileID`):
    /// an extension's stack is one per extension and engine profile.
    public var profileID: UInt64 = 0

    /// Everything but ReArc itself can be ended.
    public var isKillable: Bool { kind != .browser && pid > 0 }
}

public enum TaskManagerColumn: String, CaseIterable, Codable, Sendable {
    case task, state, idle, profile, memoryFootprint, memoryHistory, cpu, cpuHistory, network, processID

    public var title: String {
        switch self {
        case .task: return "Task"
        case .state: return "State"
        case .idle: return "Idle"
        case .profile: return "Profile"
        case .memoryFootprint: return "Memory footprint"
        case .memoryHistory: return "Memory 10 min"
        case .cpu: return "CPU"
        case .cpuHistory: return "CPU 10 min"
        case .network: return "Network"
        case .processID: return "Process ID"
        }
    }

    /// The task's name always shows.
    public var canHide: Bool { self != .task }

    /// A number: drawn on the right, and sorted from the largest first.
    public var isFigure: Bool {
        switch self {
        case .task, .state, .profile, .memoryHistory, .cpuHistory: return false
        case .idle, .memoryFootprint, .cpu, .network, .processID: return true
        }
    }

    /// A sparkline of the stack's last 10 minutes (`TaskManagerHistory`), not text: not sorted.
    public var isSparkline: Bool { self == .memoryHistory || self == .cpuHistory }

    /// The columns of the first Task Manager, before a saved choice listed the columns it knew.
    static let firstColumns: [TaskManagerColumn] = [.task, .profile, .memoryFootprint, .cpu, .network, .processID]
}

/// The columns the header's menu has switched on. Kept across launches.
public struct TaskManagerColumns: Equatable, Sendable {
    public private(set) var visible: Set<TaskManagerColumn>

    public init(visible: Set<TaskManagerColumn> = Set(TaskManagerColumn.allCases)) {
        self.visible = visible.union([.task])
    }

    /// In the table's order.
    public var ordered: [TaskManagerColumn] { TaskManagerColumn.allCases.filter(visible.contains) }

    public func isVisible(_ column: TaskManagerColumn) -> Bool { visible.contains(column) }

    public mutating func toggle(_ column: TaskManagerColumn) {
        guard column.canHide else { return }
        if visible.contains(column) { visible.remove(column) } else { visible.insert(column) }
    }

    static let defaultsKey = "ReArcTaskManagerColumns"
    /// The columns the build that saved the choice knew: a column added since shows.
    static let knownKey = "ReArcTaskManagerColumnsKnown"

    /// Names this build does not know are ignored; nothing saved shows every
    /// column; a column newer than the saved choice shows.
    public static func load(from defaults: UserDefaults) -> TaskManagerColumns {
        guard let names = defaults.stringArray(forKey: defaultsKey) else { return TaskManagerColumns() }
        let known = defaults.stringArray(forKey: knownKey).map { Set($0.compactMap(TaskManagerColumn.init(rawValue:))) }
            ?? Set(TaskManagerColumn.firstColumns)
        let added = Set(TaskManagerColumn.allCases).subtracting(known)
        return TaskManagerColumns(visible: Set(names.compactMap(TaskManagerColumn.init(rawValue:))).union(added))
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(ordered.map(\.rawValue), forKey: Self.defaultsKey)
        defaults.set(TaskManagerColumn.allCases.map(\.rawValue), forKey: Self.knownKey)
    }
}

public struct TaskManagerSort: Equatable, Sendable {
    public var column: TaskManagerColumn
    public var ascending: Bool

    public init(column: TaskManagerColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }
}

/// From process lists to process groups. `TaskManagerStacks.swift` puts
/// the groups' tasks under their tabs and makes the rows on screen.
public enum TaskManagerRows {
    /// The title of a renderer that holds a page nothing of Darni's holds any
    /// more (`TaskManagerDirectory.Tab.isLeftover`, `LeftoverPageSweep`).
    public static let leftoverPagePrefix = "Leftover page: "

    /// What such a process is, for the inspector and the row's help: why it
    /// is there, and that Darni ends it.
    public static let leftoverPageExplanation =
        "A page no tab, Peek or window holds any more. Darni closes it at its next check, within 10 minutes"

    /// One group per process, ReArc first, then the engine's helpers, then
    /// the pages, each kind by process ID. The order holds from one reading
    /// to the next, so rows do not jump about.
    public static func groups(
        processes: [TaskManagerProcess], usage: [Int32: TaskManagerUsage] = [:], directory: TaskManagerDirectory
    ) -> [TaskManagerGroup] {
        processes
            .map { process in
                let (tasks, tabTitles) = tasks(of: process, directory: directory)
                return TaskManagerGroup(
                    pid: process.pid, kind: process.kind, tasks: tasks,
                    profile: directory.profiles[process.profileID] ?? "", memoryFootprint: process.memoryFootprint,
                    usage: usage[process.pid] ?? TaskManagerUsage(), tabTitles: tabTitles, cpuMicros: process.cpuMicros,
                    tabIDs: process.tabIDs, profileID: process.profileID
                )
            }
            .sorted(by: inDefaultOrder)
    }

    /// "Container: Shopping", as the container's chip names it.
    public static func containerLabel(_ name: String) -> String { "Container: \(name)" }

    /// An extension's stack: one per extension and engine profile.
    public static func extensionStackID(extensionID: String?, profileID: UInt64, pid: Int32) -> String {
        "extension/\(profileID)/\(extensionID ?? String(pid))"
    }

    /// A utility's name for its row. An engine without `task_manager` gives
    /// the service's interface ("network.mojom.NetworkService"): its last
    /// part, in words. A name that already has words is kept.
    public static func utilityName(_ name: String) -> String {
        guard !name.isEmpty, !name.contains(" "), let last = name.split(separator: ".").last else { return name }
        var words = ""
        for character in last {
            if character.isUppercase, let previous = words.last, previous.isLowercase || previous.isNumber { words.append(" ") }
            words.append(character)
        }
        return words
    }

    // MARK: Tasks of one process

    private static func tasks(
        of process: TaskManagerProcess, directory: TaskManagerDirectory
    ) -> (tasks: [TaskManagerTask], tabTitles: [String]) {
        let pid = process.pid
        func single(_ title: String, _ icon: TaskManagerTask.Icon, _ kind: TaskManagerTask.Kind = .helper) -> [TaskManagerTask] {
            [TaskManagerTask(id: "\(pid)", title: title, icon: icon, kind: kind)]
        }
        switch process.kind {
        case .browser:
            return (single("Browser", .browser, .browser), [])
        case .gpu:
            return (single("GPU Process", .system), [])
        case .utility:
            let name = process.details.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? utilityName(process.name)
            return (single(name.isEmpty ? "Utility" : "Utility: \(name)", .system), [])
        case .other:
            return (single(process.name.isEmpty ? "Helper" : utilityName(process.name), .system), [])
        case .renderer:
            break
        }

        let known = process.tabIDs.compactMap { id in directory.tabs[id].flatMap { $0.hasPage ? (id: id, tab: $0) : nil } }
        if process.isExtension {
            let id = process.details.map(\.extensionID).flatMap { $0.isEmpty ? nil : $0 }
                ?? known.lazy.compactMap(\.tab.extensionID).first
            let name = process.details.map(\.extensionName).flatMap { $0.isEmpty ? nil : $0 }
                ?? id.flatMap { directory.extensions[$0] }
            var task = TaskManagerTask(id: "\(pid)", title: name.map { "Extension: \($0)" } ?? "Extension",
                                       icon: .browserExtension(id), kind: .browserExtension)
            task.extensionPages = known.map { extensionPage($0.tab) }
            return ([task], [])
        }

        // Without `task_manager` the engine does not say which tabs only have
        // a frame here: every tab with a frame in the process is listed as a tab.
        let mainFrames = process.details.map { Set($0.mainFrameTabIDs) }
        let site = process.details?.site ?? ""
        var tasks: [TaskManagerTask] = []
        var tabTitles: [String] = []
        for (id, tab) in known where mainFrames?.contains(id) ?? true {
            tasks.append(TaskManagerTask(
                id: "\(pid)/tab/\(id)", title: "\(tab.label): \(tab.title)", icon: .tab(id), kind: .tab, site: site
            ))
            tabTitles.append(tab.title)
        }
        if let mainFrames, let details = process.details {
            let subframes = Set(details.subframeTabIDs).subtracting(mainFrames)
            for (id, tab) in known where subframes.contains(id) {
                let prefix = tab.isPrivate ? "Private subframe" : "Subframe"
                tasks.append(TaskManagerTask(
                    id: "\(pid)/frame/\(id)", title: site.isEmpty ? prefix : "\(prefix): \(site)", icon: .tab(id), kind: .subframe, site: site
                ))
            }
        }
        if !tasks.isEmpty { return (tasks, tabTitles) }
        // A closed tab's process, still running: named for the tab, in a stack of its own.
        if let closed = closedTab(of: process, directory: directory) {
            let title = closed.title(container: directory.containers[process.profileID])
            return ([TaskManagerTask(id: "\(pid)/closed", title: title, icon: .closedTab, kind: .closedTab, site: site)], [])
        }
        // No page of the shell's: Chrome lists these with the browser's own processes.
        let helper = helperRenderer(process, directory: directory)
        var helperTasks = single(helper.title, .system)
        for index in helperTasks.indices { helperTasks[index].isLeftoverPage = helper.isLeftoverPage }
        return (helperTasks, [])
    }

    /// An extension's page the shell has open in its process, for the
    /// inspector's line (`TaskManagerHelp.extensionProcess`): its popup or side
    /// panel (the shell can't tell which), or a tab showing one of its pages.
    /// A private window's page is not named by its title (security TP-01).
    static func extensionPage(_ tab: TaskManagerDirectory.Tab) -> String {
        if tab.isPrivate { return "a private tab" }
        if tab.page == .extensionPage { return "popup or side panel" }
        return "tab “\(tab.title)”"
    }

    /// The closed tab a renderer with no page of the person's worked for
    /// (`TaskManagerDirectory.closedTabs`), when the process is still that
    /// one. Not a process Darni has a name for (a spare page's, an unloaded
    /// tab's, a leftover page's, Chromium's spare), and not another process
    /// that got the pid (its CPU total starts again from nothing).
    static func closedTab(of process: TaskManagerProcess, directory: TaskManagerDirectory) -> TaskManagerClosedTab? {
        guard process.kind == .renderer, !process.isExtension, let closed = directory.closedTabs[process.pid],
              process.cpuMicros >= closed.cpuMicros, process.details?.isSpare != true,
              !process.tabIDs.contains(where: { directory.tabs[$0] != nil }) else { return nil }
        return closed
    }

    /// A renderer with no page of the person's, in Darni's own stack: what it
    /// holds, so a process listed there says why. A blank page Darni keeps
    /// ready for Peek or Little Darni ("Spare page: Peek"); the process an
    /// unloaded tab left behind (Chromium keeps the discarded tab's emptied
    /// frame in its renderer: "Renderer kept after unload: Mail"); a page
    /// nothing of Darni's holds any more ("Leftover page: Mail"); Chromium's
    /// own warmed-up spare; or a renderer the shell has no name for.
    static func helperRendererTitle(_ process: TaskManagerProcess, directory: TaskManagerDirectory) -> String {
        helperRenderer(process, directory: directory).title
    }

    /// `helperRendererTitle`, and whether the renderer holds a leftover page.
    static func helperRenderer(_ process: TaskManagerProcess, directory: TaskManagerDirectory) -> (title: String, isLeftoverPage: Bool) {
        let tabs = process.tabIDs.compactMap { directory.tabs[$0] }
        let spares = tabs.compactMap(\.spare)
        if !spares.isEmpty { return ("Spare page: " + spares.joined(separator: ", "), false) }
        // Darni's stack is not private: a private page is never named by its
        // title here (Copy figures on Darni's card would carry it; security TP-01).
        func name(_ tab: TaskManagerDirectory.Tab) -> String { tab.isPrivate ? "Private tab" : tab.title }
        let unloaded = tabs.filter { $0.sleep?.state == .unloaded }.map(name)
        if !unloaded.isEmpty { return ("Renderer kept after unload: " + unloaded.joined(separator: ", "), false) }
        let leftovers = tabs.filter(\.isLeftover).map(name)
        if !leftovers.isEmpty { return (leftoverPagePrefix + leftovers.joined(separator: ", "), true) }
        return (process.details?.isSpare == true ? "Spare renderer" : "Renderer", false)
    }

    // MARK: Order

    static func rank(_ kind: TaskManagerProcess.Kind) -> Int {
        switch kind {
        case .browser: return 0
        case .gpu: return 1
        case .utility: return 2
        case .other: return 3
        case .renderer: return 4
        }
    }

    private static func inDefaultOrder(_ a: TaskManagerGroup, _ b: TaskManagerGroup) -> Bool {
        (rank(a.kind), a.pid) < (rank(b.kind), b.pid)
    }
}

/// What a row stands for when it is selected. A stack's row (a tab,
/// Darni, an extension, an unloaded tab) stands for itself alone, so a click
/// on it lights that row only, whichever processes it shares with another
/// tab. A process's row under an open stack stands for the process, as in
/// Chrome: every row of that process lights up, never a stack's row.
public enum TaskManagerSelectionKey: Hashable, Sendable {
    case process(Int32)
    case row(String)
}

/// Which rows a click selects.
public enum TaskManagerSelection {
    /// `keys` is what each row on screen stands for (`TaskManagerRow.selectionKeys`).
    /// `proposed` is what the table would select by itself, `current` what is
    /// selected now. `toggles`: a ⌘-click, which adds a row or takes one
    /// away; taking one row of a process away lets the whole process go. A
    /// row is selected when everything it stands for is.
    public static func rows(proposed: IndexSet, current: IndexSet, keys: [[TaskManagerSelectionKey]], toggles: Bool) -> IndexSet {
        func union(_ rows: IndexSet) -> Set<TaskManagerSelectionKey> {
            Set(rows.filter(keys.indices.contains).flatMap { keys[$0] })
        }
        var wanted = union(proposed)
        if toggles { wanted.subtract(union(current.subtracting(proposed))) }
        return selected(keys: keys, by: wanted)
    }

    /// The rows a selection lights up.
    public static func selected(keys: [[TaskManagerSelectionKey]], by selection: Set<TaskManagerSelectionKey>) -> IndexSet {
        IndexSet(keys.indices.filter { !keys[$0].isEmpty && selection.isSuperset(of: keys[$0]) })
    }
}

/// The table's cell text, as Chrome on macOS writes it.
public enum TaskManagerFormat {
    /// Chrome's cell for a figure it does not have.
    public static let notAvailable = "–"

    /// "512 B", "84.5 MB", "1.2 GB": 1024 to a unit, one decimal under 100.
    public static func memory(_ bytes: UInt64) -> String {
        amount(Double(bytes), units: ["B", "KB", "MB", "GB", "TB"])
    }

    /// One decimal, "–" when not known.
    public static func cpu(_ percent: Double?) -> String {
        guard let percent else { return notAvailable }
        return String(format: "%.1f", max(0, percent))
    }

    /// "0" when idle, "–" when the engine does not count it.
    public static func network(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return notAvailable }
        guard bytesPerSecond >= 0.5 else { return "0" }
        return amount(bytesPerSecond, units: ["B/s", "KB/s", "MB/s", "GB/s"])
    }

    /// Time since a tab was last on screen: "Now" while it is, then
    /// "< 1 min", "12 min", "3 h 5 min", then days only: "2 d". "–" when not known.
    public static func idle(_ seconds: TimeInterval?, onScreen: Bool = false) -> String {
        if onScreen { return "Now" }
        guard let seconds else { return notAvailable }
        let minutes = Int(max(0, seconds) / 60)
        switch minutes {
        case 0: return "< 1 min"
        case ..<(24 * 60): return underADay(minutes)
        // Past a day, days only: "14 d", not "14 d 7 h".
        default: return "\(minutes / (24 * 60)) d"
        }
    }

    /// Under a day, in the Task Manager's words: "12 min", "3 h", "3 h 5 min".
    /// Idle and the insights' durations both write it.
    static func underADay(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    private static func amount(_ value: Double, units: [String]) -> String {
        var value = value
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let text = unit == 0 || value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return "\(text) \(units[unit])"
    }
}

/// What End task ends for a selection, and what it asks first.
///
/// A stack's row (a tab, an extension) ends the processes that work for it
/// alone, and its own process (the tab's page, the extension's) even when
/// another tab uses that process too. A frame's process another tab also
/// uses is left running: ending the page takes the tab's frames down with
/// it. When the processes it ends hold another tab's page (Chromium put two
/// pages in one process) or another tab's frame, it asks first and names
/// those tabs. Darni's own stack ends nothing.
///
/// A process's row (under an open stack, or in the Browser and Subframes
/// filters) ends that process, as Chrome does; it asks when the process works
/// for more than one tab. Darni itself is never ended.
public struct TaskManagerEndPlan: Equatable, Sendable {
    /// The processes to end, by pid.
    public var pids: [Int32]
    /// nil: nothing to ask.
    public var confirmation: TaskManagerEndConfirmation?

    /// `stacks` as `TaskManagerRows.stacks` makes them (the "Not loaded" group's tabs inside it).
    public init(selection: Set<TaskManagerSelectionKey>, stacks: [TaskManagerStack]) {
        let all = stacks.flatMap { $0.kind == .notLoaded ? $0.folded : [$0] }
        let tabs = all.filter { $0.kind == .tab }
        var killable: Set<Int32> = []
        var darni: Set<Int32> = []
        for stack in all {
            for member in stack.members where member.isKillable { killable.insert(member.pid) }
            if stack.kind == .browser { darni.formUnion(stack.members.map(\.pid)) }
        }
        let chosen = all.filter { selection.contains(.row($0.id)) && !$0.endablePIDs.isEmpty }
        let picked = Set(selection.compactMap { key -> Int32? in
            if case .process(let pid) = key, killable.contains(pid) { return pid }
            return nil
        })
        // A tab's row never takes a process of Darni's own stack.
        let fromRows = Set(chosen.flatMap(\.endablePIDs)).subtracting(darni)
        pids = fromRows.union(picked).sorted()

        /// The tabs a process works for, in the stacks' order: its page's or one of its frames'.
        func users(_ pid: Int32) -> [(name: String, id: String, isPage: Bool)] {
            tabs.compactMap { stack in
                stack.members.first { $0.pid == pid }.map { (stack.name, stack.id, $0.task.kind == .tab) }
            }
        }
        let sharedPicks = picked.sorted().filter { users($0).count > 1 }
        guard !chosen.isEmpty else {
            confirmation = TaskManagerEndConfirmation(sharedProcesses: sharedPicks.map { users($0).map(\.name) })
            return
        }
        let chosenIDs = Set(chosen.map(\.id))
        var stopping: [String] = [], frames: [String] = []
        for pid in fromRows.sorted() + sharedPicks.filter({ !fromRows.contains($0) }) {
            for user in users(pid) where !chosenIDs.contains(user.id) {
                if user.isPage {
                    if !stopping.contains(user.name) { stopping.append(user.name) }
                } else if !frames.contains(user.name) {
                    frames.append(user.name)
                }
            }
        }
        frames.removeAll(where: stopping.contains)
        confirmation = stopping.isEmpty && frames.isEmpty ? nil : TaskManagerEndConfirmation(
            ending: chosen.map(\.name), allTabs: chosen.allSatisfy { $0.kind == .tab }, alsoStopping: stopping, framesIn: frames
        )
    }
}

/// End task asks first when it reaches a tab the person did not choose.
public struct TaskManagerEndConfirmation: Equatable, Sendable {
    public var title: String
    public var message: String

    /// Process rows: each ended process's tabs. nil when each works for at
    /// most one tab: ending them stops nothing else.
    public init?(sharedProcesses: [[String]]) {
        let shared = sharedProcesses.filter { $0.count > 1 }
        guard !shared.isEmpty else { return nil }
        var titles: [String] = []
        for title in shared.joined() where !titles.contains(title) { titles.append(title) }
        title = "End the \(shared.count == 1 ? "process" : "processes") behind \(titles.count) tabs?"
        message = "\(Self.names(titles)) share \(shared.count == 1 ? "a process" : "processes"). "
            + "They stop until you reload them, and anything not saved in them is lost."
    }

    /// Stack rows: `ending` is what the person chose (tab titles, or an
    /// extension's row); `alsoStopping` the other tabs whose page runs in a
    /// process it ends; `framesIn` the other tabs with only a frame there.
    public init(ending: [String], allTabs: Bool = true, alsoStopping: [String], framesIn: [String]) {
        let subject = ending.count == 1 ? "“\(ending[0])”" : "\(ending.count) \(allTabs ? "tabs" : "tasks")"
        let sameAs = ending.count == 1 ? subject : "them"
        title = "End task on \(subject)?"
        var lines: [String] = []
        if !alsoStopping.isEmpty {
            let one = alsoStopping.count == 1
            lines.append("\(Self.names(alsoStopping)) \(one ? "runs" : "run") in the same process as \(sameAs), so \(one ? "it stops" : "they stop") too.")
        }
        if !framesIn.isEmpty {
            let one = framesIn.count == 1
            let place = alsoStopping.isEmpty ? "the same process as \(sameAs)" : "that process"
            lines.append("\(one ? "A frame in" : "Frames in") \(Self.names(framesIn)) \(one ? "runs" : "run") in \(place), and \(one ? "goes" : "go") blank.")
        }
        lines.append("What stops stays blank until you reload it, and anything not saved in it is lost.")
        message = lines.joined(separator: " ")
    }

    /// “A”, “A” and “B”, “A”, “B”, “C”, “D” and 2 more.
    static func names(_ titles: [String]) -> String {
        let listed = titles.prefix(listedTabs).map { "“\($0)”" }
        let rest = titles.count - listed.count
        if rest > 0 { return listed.joined(separator: ", ") + " and \(rest) more" }
        if listed.count == 1 { return listed[0] }
        return listed.dropLast().joined(separator: ", ") + " and " + (listed.last ?? "")
    }

    static let listedTabs = 4
}

/// End task on what a closed tab left running, checked again at the moment it
/// runs (security's merge review, 2026-12-03). The row the person chose is up
/// to a second old, and Chromium can put a newly opened tab of the same site
/// in a renderer a service worker keeps alive: ending it then would end that
/// tab, with what the person typed in it. So the process is ended only while
/// a reading taken at that moment still lists it as the closed tab's
/// (`TaskManagerRows.closedTab`).
public enum TaskManagerEndRecheck: Equatable, Sendable {
    /// Still the closed tab's process, with no page of the person's: it may end.
    case closedTab
    /// It ended by itself meanwhile: nothing to end.
    case gone
    /// It now runs open tabs (their titles; a private window's is "a private tab"): it stays.
    case servesOpenTabs([String])
    /// The pid is another process now, or one Darni has a name for (a spare page's, an extension's): it stays.
    case otherProcess

    /// `pid` was a closed tab's process in the reading the person chose from;
    /// `processes` and `directory` are the reading taken now, the directory
    /// with the history's closed tabs (`TaskManagerDirectory.closedTabs`).
    public init(pid: Int32, processes: [TaskManagerProcess], directory: TaskManagerDirectory) {
        guard let process = processes.first(where: { $0.pid == pid }) else {
            self = .gone
            return
        }
        if TaskManagerRows.closedTab(of: process, directory: directory) != nil {
            self = .closedTab
            return
        }
        // The private window's page is named in its own row only (security TP-01).
        let open = process.tabIDs.compactMap { directory.tabs[$0] }.filter(\.hasPage).map { $0.isPrivate ? "" : $0.title }
        self = open.isEmpty ? .otherProcess : .servesOpenTabs(open)
    }

    public var mayEnd: Bool { self == .closedTab }

    /// What the window tells the person when the process was left running;
    /// nil when there is nothing to say. `name` is the closed tab's title.
    public func notice(closedTab name: String) -> String? {
        let process = name.isEmpty ? "the process a closed tab left running" : "the process “\(name)” left running"
        switch self {
        case .closedTab, .gone:
            return nil
        case .servesOpenTabs(let titles):
            let named = titles.filter { !$0.isEmpty }
            let tabs: String
            if named.count < titles.count {
                tabs = titles.count == 1 ? "an open private tab" : "\(titles.count) open tabs"
            } else {
                tabs = "the open \(named.count == 1 ? "tab" : "tabs") \(TaskManagerEndConfirmation.names(named))"
            }
            return "Not ended: \(process) now runs \(tabs). End task on \(titles.count == 1 ? "that tab's" : "those tabs'") row stops it."
        case .otherProcess:
            return "Not ended: \(process) is no longer that tab's."
        }
    }
}
