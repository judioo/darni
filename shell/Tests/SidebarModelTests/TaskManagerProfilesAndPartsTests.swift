import XCTest
@testable import SidebarModel

/// The owner's questions of 12-16 (docs/research/2026-12-18-extension-processes-and-dock-tile.md):
/// one extension row per extension and profile, a space container named as
/// such, what an extension's process runs in words that are not wrong, and
/// what Darni's own row adds up, the Task Manager's own cost included.
final class TaskManagerProfilesAndPartsTests: XCTestCase {
    private typealias Process = TaskManagerProcess

    private static let claude = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
    private static let onePassword = "gejiddohjgogedgjnonbofjigllpkmbf"

    private func extensionProcess(_ pid: Int32, profile: UInt64, id: String, name: String, memory: UInt64,
                                  tabs: [UInt64] = []) -> Process {
        Process(pid: pid, kind: .renderer, profileID: profile, isExtension: true, tabIDs: tabs, memoryFootprint: memory << 20,
                details: .init(extensionID: id, extensionName: name))
    }

    private func stacks(_ processes: [Process], directory: TaskManagerDirectory,
                        usage: [Int32: TaskManagerUsage] = [:]) -> [TaskManagerStack] {
        TaskManagerRows.stacks(TaskManagerRows.groups(processes: processes, usage: usage, directory: directory), directory: directory)
    }

    // MARK: Extensions, one row per profile

    /// The owner's case: Claude in their profile ("Akilu", engine profile 10)
    /// and in a space's container (engine profile 20, owned by Akilu).
    private let ownerDirectory = TaskManagerDirectory(
        profiles: [10: "Akilu", 20: "Akilu"],
        extensions: [claude: "Claude", onePassword: "1Password"],
        containers: [20: "Shopping"]
    )

    private var ownerProcesses: [Process] {
        [
            Process(pid: 100, kind: .browser, memoryFootprint: 500 << 20),
            extensionProcess(500, profile: 10, id: Self.claude, name: "Claude", memory: 70),
            extensionProcess(510, profile: 20, id: Self.claude, name: "Claude", memory: 60),
            extensionProcess(520, profile: 10, id: Self.onePassword, name: "1Password", memory: 40),
            extensionProcess(530, profile: 20, id: Self.onePassword, name: "1Password", memory: 30),
        ]
    }

    func testAnExtensionInTheProfileAndInAContainerIsTwoRowsAndTheContainerIsNamed() {
        let extensions = stacks(ownerProcesses, directory: ownerDirectory).filter { $0.kind == .browserExtension }
        XCTAssertEqual(extensions.map(\.title), [
            "Extension: Claude", "Extension: Claude (Container: Shopping)",
            "Extension: 1Password", "Extension: 1Password (Container: Shopping)",
        ])
        XCTAssertEqual(extensions.map(\.profile), ["Akilu", "Container: Shopping", "Akilu", "Container: Shopping"],
                       "the container's own row names the container, not the profile that owns it")
        XCTAssertEqual(extensions.map(\.pids), [[500], [510], [520], [530]])
        XCTAssertEqual(extensions.map(\.memoryFootprint), [70 << 20, 60 << 20, 40 << 20, 30 << 20], "each row is its own process")
        XCTAssertEqual(extensions.map(\.isEstimate), [false, false, false, false], "no ≈: nothing is added up any more")
        XCTAssertEqual(Set(extensions.map(\.id)).count, 4)
        XCTAssertEqual(extensions.map(\.historyKey), extensions.map(\.id), "each keeps a history of its own")

        let rows = TaskManagerRows.rows(stacks(ownerProcesses, directory: ownerDirectory), filter: .extensions)
        XCTAssertEqual(rows.map(\.disclosure), [.none, .none, .none, .none], "one process each: nothing to open")
        XCTAssertEqual(rows.map { $0.text(for: .profile) }, ["Akilu", "Container: Shopping", "Akilu", "Container: Shopping"])
        XCTAssertEqual(rows.map { $0.text(for: .memoryFootprint) }, ["70.0 MB", "60.0 MB", "40.0 MB", "30.0 MB"])
    }

    func testTheContainersExtensionProcessesSayTheContainerToo() {
        let stack = stacks(ownerProcesses, directory: ownerDirectory).first { $0.pids == [510] }
        XCTAssertEqual(stack?.members.map(\.profile), ["Container: Shopping"])
        let rows = TaskManagerRows.rows(stacks(ownerProcesses, directory: ownerDirectory), filter: .all, search: "Shopping")
        XCTAssertEqual(rows.map(\.title), ["Extension: Claude (Container: Shopping)", "Extension: 1Password (Container: Shopping)"],
                       "the search finds a container's extensions by its name")
    }

    func testTheSameExtensionInTwoProfilesIsTwoRows() {
        let directory = TaskManagerDirectory(profiles: [10: "Akilu", 11: "Work"], extensions: [Self.claude: "Claude"])
        let extensions = stacks([
            extensionProcess(500, profile: 10, id: Self.claude, name: "Claude", memory: 70),
            extensionProcess(501, profile: 11, id: Self.claude, name: "Claude", memory: 50),
        ], directory: directory).filter { $0.kind == .browserExtension }
        XCTAssertEqual(extensions.map(\.title), ["Extension: Claude", "Extension: Claude"])
        XCTAssertEqual(extensions.map(\.profile), ["Akilu", "Work"])
        XCTAssertEqual(extensions.map(\.pids), [[500], [501]])
        XCTAssertEqual(Set(extensions.map(\.id)).count, 2, "two stacks, not one")
    }

    func testAnExtensionsGroupKnowsItsEngineProfile() {
        let groups = TaskManagerRows.groups(processes: ownerProcesses, directory: ownerDirectory)
        XCTAssertEqual(groups.map(\.profileID), [0, 10, 20, 10, 20])
        XCTAssertEqual(groups.map(\.profile), ["", "Akilu", "Container: Shopping", "Akilu", "Container: Shopping"])
    }

    // MARK: What an extension's process runs

    func testAnExtensionsProcessSaysWhatItRunsAsFarAsTheEngineReports() {
        var directory = ownerDirectory
        directory.tabs = [
            7: .live(title: "Claude", holder: .page(.extensionPage), extensionID: Self.claude),
            8: .live(title: "1Password settings", holder: .sidebarTab(.init(state: .active)), extensionID: Self.onePassword),
        ]
        let processes = [
            extensionProcess(500, profile: 10, id: Self.claude, name: "Claude", memory: 70, tabs: [7]),
            extensionProcess(510, profile: 20, id: Self.claude, name: "Claude", memory: 60),
            extensionProcess(520, profile: 10, id: Self.onePassword, name: "1Password", memory: 40, tabs: [8]),
        ]
        let groups = TaskManagerRows.groups(processes: processes, directory: directory)
        XCTAssertEqual(groups.map { $0.tasks.map(\.extensionPages) }, [
            [["popup or side panel"]], [[]], [["tab “1Password settings”"]],
        ])

        XCTAssertEqual(TaskManagerHelp.extensionProcess(pages: []),
                       "The extension's own process: its service worker or an offscreen document. "
                           + "The engine doesn't report which of them is running now")
        XCTAssertEqual(TaskManagerHelp.extensionProcess(pages: ["popup or side panel"]),
                       "The extension's own process: its open popup or side panel, and its service worker or an offscreen "
                           + "document if one is running (the engine doesn't report which)")
        XCTAssertEqual(TaskManagerHelp.extensionProcess(pages: ["popup or side panel", "tab “Options”"]),
                       "The extension's own process: its open popup or side panel and tab “Options”, and its service worker or an "
                           + "offscreen document if one is running (the engine doesn't report which)")
        XCTAssertFalse(TaskManagerHelp.extensionProcess(pages: []).contains("background page"),
                       "no Manifest V2 background page runs on this engine")
    }

    func testAPrivateTabShowingAnExtensionIsNotNamedByItsTitle() {
        var directory = ownerDirectory
        directory.tabs = [9: .live(title: "Secret", holder: .page(.privateWindow), isPrivate: true, extensionID: Self.claude)]
        let groups = TaskManagerRows.groups(
            processes: [extensionProcess(500, profile: 10, id: Self.claude, name: "Claude", memory: 70, tabs: [9])], directory: directory
        )
        XCTAssertEqual(groups[0].tasks[0].extensionPages, ["a private tab"])
    }

    // MARK: What Darni's row adds up

    private var darniProcesses: [Process] {
        [
            Process(pid: 100, kind: .browser, memoryFootprint: 500 << 20),
            Process(pid: 200, kind: .gpu, memoryFootprint: 150 << 20),
            Process(pid: 250, kind: .utility, name: "network.mojom.NetworkService", memoryFootprint: 20 << 20,
                    details: .init(title: "Network Service")),
            Process(pid: 260, kind: .utility, name: "storage.mojom.StorageService", memoryFootprint: 15 << 20),
            Process(pid: 270, kind: .utility, name: "audio.mojom.AudioService", memoryFootprint: 10 << 20),
            Process(pid: 275, kind: .utility, name: "video_capture.mojom.VideoCaptureService", memoryFootprint: 8 << 20),
            Process(pid: 280, kind: .utility, name: "data_decoder.mojom.DataDecoderService", memoryFootprint: 5 << 20),
            Process(pid: 290, kind: .other, name: "", memoryFootprint: 4 << 20),
            Process(pid: 330, kind: .renderer, profileID: 10, memoryFootprint: 30 << 20, details: .init(isSpare: true)),
            Process(pid: 400, kind: .renderer, profileID: 10, tabIDs: [1], memoryFootprint: 200 << 20),
        ]
    }

    private let darniUsage: [Int32: TaskManagerUsage] = [
        100: .init(cpuPercent: 17.3), 200: .init(cpuPercent: 61), 250: .init(cpuPercent: 0.5), 260: .init(cpuPercent: 0.2),
        270: .init(cpuPercent: 3), 275: .init(cpuPercent: 1), 280: .init(), 290: .init(cpuPercent: 0), 330: .init(cpuPercent: 0.1),
        400: .init(cpuPercent: 2.4),
    ]

    private var darniDirectory: TaskManagerDirectory {
        TaskManagerDirectory(tabs: [1: .init(title: "Live stream")], profiles: [10: "Akilu"])
    }

    private func darni() -> TaskManagerStack {
        stacks(darniProcesses, directory: darniDirectory, usage: darniUsage).first { $0.kind == .browser }!
    }

    func testDarnisRowIsTheAppTheGPUTheEnginesServicesAndThePagesNoTabHolds() {
        let parts = darni().browserParts
        XCTAssertEqual(parts.map(\.kind), [.app, .gpu, .network, .storage, .media, .services, .pages])
        XCTAssertEqual(parts.map(\.title), [
            "Darni app", "Graphics (GPU process)", "Network service", "Storage service", "Audio and video services",
            "Other engine services", "Pages no tab holds",
        ])
        XCTAssertEqual(parts.map(\.pids), [[100], [200], [250], [260], [270, 275], [280, 290], [330]])
        guard parts.count == 7 else { return }
        XCTAssertEqual(parts[4].processes, ["Utility: Audio Service", "Utility: Video Capture Service"])
        XCTAssertEqual(parts[6].processes, ["Spare renderer"])
        XCTAssertEqual(parts.map(\.memoryFootprint), [500 << 20, 150 << 20, 20 << 20, 15 << 20, 18 << 20, 9 << 20, 30 << 20])
        XCTAssertEqual(parts[4].cpuPercent!, 4, accuracy: 0.0001)
        XCTAssertEqual(parts[5].cpuPercent!, 0, accuracy: 0.0001, "a part with one known figure has a figure")
        // The parts add up to the row, and the tab's own renderer is in none of them.
        XCTAssertEqual(parts.reduce(0) { $0 + $1.memoryFootprint }, darni().memoryFootprint)
        XCTAssertEqual(parts.compactMap(\.cpuPercent).reduce(0, +), darni().usage.cpuPercent!, accuracy: 0.0001)
        XCTAssertFalse(parts.contains { $0.pids.contains(400) })
    }

    func testOnlyThePartsWithAProcessAreListedAndOtherStacksHaveNone() {
        let parts = stacks([Process(pid: 100, kind: .browser), Process(pid: 200, kind: .gpu)], directory: TaskManagerDirectory())[0].browserParts
        XCTAssertEqual(parts.map(\.kind), [.app, .gpu])
        XCTAssertEqual(parts.map(\.cpuPercent), [nil, nil], "no figure before the second reading")
        let tab = stacks(darniProcesses, directory: darniDirectory, usage: darniUsage).first { $0.kind == .tab }!
        XCTAssertEqual(tab.browserParts, [])
    }

    func testDarnisRowSaysWhatItAddsUpAndWhichPartIsBusiest() {
        let all = stacks(darniProcesses, directory: darniDirectory, usage: darniUsage)
        let row = TaskManagerRows.rows(all).first { $0.stackID == TaskManagerRows.browserStackID }!
        XCTAssertEqual(row.note, "app, GPU and engine services")
        XCTAssertEqual(row.figureHelp,
                       "Darni's row adds up the app, the GPU process, the engine's services and pages no tab holds: "
                           + "open it to see each. Busiest now: Graphics (GPU process), 61.0 % of one core.")
        let tab = TaskManagerRows.rows(all).first { $0.stackID == "tab/1" }!
        XCTAssertNil(tab.figureHelp, "a tab's row keeps the ≈ tooltip")
        XCTAssertEqual(tab.note, "")

        // Before a CPU figure, it says what it adds up and nothing about the busiest.
        let first = stacks(darniProcesses, directory: darniDirectory)
        XCTAssertEqual(TaskManagerHelp.browserCell(first[0]),
                       "Darni's row adds up the app, the GPU process, the engine's services and pages no tab holds: open it to see each.")
        XCTAssertNil(TaskManagerHelp.browserCell(all.first { $0.kind == .tab }!))
    }

    func testTheCPUHeaderSaysTheScaleAndWhatDarnisRowAddsUp() {
        XCTAssertTrue(TaskManagerHelp.cpuHeader.hasPrefix("Percent of one core: a process busy on several cores passes 100. "))
        XCTAssertTrue(TaskManagerHelp.cpuHeader.contains(TaskManagerHelp.estimate))
        XCTAssertTrue(TaskManagerHelp.cpuHeader.hasSuffix(
            "Darni's row adds up the app, the GPU process, the engine's services and pages no tab holds."))
    }

    // MARK: The Task Manager's own cost

    func testTheOwnCostIsTheMainThreadsTimeOverTheTimeBetweenReadings() {
        var cost = TaskManagerOwnCost()
        XCTAssertNil(cost.percent)
        cost.add(cpuSeconds: 0.004, at: 10)
        XCTAssertNil(cost.percent, "one reading: no span yet")
        cost.add(cpuSeconds: 0.002, at: 10) // the first reading's drawing
        cost.add(cpuSeconds: 0.005, at: 11)
        XCTAssertEqual(cost.percent ?? -1, 0.6, accuracy: 0.0001, "6 ms of work for the reading at 10, over 1 s")
        cost.add(cpuSeconds: 0.001, at: 11)
        cost.add(cpuSeconds: 0.010, at: 12)
        // (6 + 6) ms over 2 s; the newest reading's drawing isn't in yet, so it doesn't count.
        XCTAssertEqual(cost.percent ?? -1, 0.6, accuracy: 0.0001)

        // Only the last 10 seconds count.
        for second in 13 ... 30 { cost.add(cpuSeconds: 0.02, at: TimeInterval(second)) }
        XCTAssertEqual(cost.percent ?? -1, 2, accuracy: 0.0001)

        cost.reset()
        XCTAssertNil(cost.percent)
    }

    func testTheOwnCostIsShownAsPartOfTheApp() {
        XCTAssertNil(TaskManagerHelp.ownCost(nil))
        XCTAssertEqual(TaskManagerHelp.ownCost(1.234),
                       "Of which this window's own refresh: ≈ 1.2 % of one core (naming the processes, building the rows, drawing them). "
                           + "It stops when the window closes.")
    }

    func testCopyFiguresOnDarniListsItsPartsAndTheWindowsOwnCost() {
        let text = TaskManagerFigures.text(stack: darni(), history: TaskManagerHistory(),
                                           timeline: TaskManagerTimeline(now: 0, wallNow: Date()), ownCost: 1.5)
        XCTAssertTrue(text.contains("""
        Adds up:
          Darni app · 17.3 % · 500 MB
            this window's own refresh · ≈ 1.5 %
          Graphics (GPU process) · 61.0 % · 150 MB
          Network service · 0.5 % · 20.0 MB
          Storage service · 0.2 % · 15.0 MB
          Audio and video services · 4.0 % · 18.0 MB
          Other engine services · 0.0 % · 9.0 MB
          Pages no tab holds · 0.1 % · 30.0 MB
        """), text)
        let tab = stacks(darniProcesses, directory: darniDirectory, usage: darniUsage).first { $0.kind == .tab }!
        XCTAssertFalse(TaskManagerFigures.text(stack: tab, history: TaskManagerHistory(),
                                               timeline: TaskManagerTimeline(now: 0, wallNow: Date()), ownCost: 1.5).contains("Adds up"))
    }
}
