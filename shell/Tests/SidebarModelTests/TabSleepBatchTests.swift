import XCTest
@testable import SidebarModel

/// The selection menu's Sleep N Tabs and Unload N Tabs: titles, tooltips and the toast.
final class TabSleepBatchTests: XCTestCase {
    private let ids = (0..<4).map { _ in UUID() }

    func testTitlesCountTheTabsTheItemActsOn() {
        XCTAssertEqual(TabBatchPlan(action: .sleep, tabs: Array(ids.prefix(3))).menuTitle, "Sleep 3 Tabs")
        XCTAssertEqual(TabBatchPlan(action: .unload, tabs: Array(ids.prefix(2))).menuTitle, "Unload 2 Tabs")
        XCTAssertEqual(TabBatchPlan(action: .sleep, tabs: [ids[0]], skipped: [.onScreen]).menuTitle, "Sleep Tab")
        XCTAssertEqual(TabBatchPlan(action: .unload, tabs: [ids[0]]).menuTitle, "Unload Tab")
        XCTAssertEqual(TabBatchPlan(action: .sleep, skipped: [.onScreen]).menuTitle, "Sleep Tabs")
        XCTAssertFalse(TabBatchPlan(action: .unload).isEnabled)
    }

    func testVerdictsSortTabsAndLeaveNothingToDoOutOfTheSkips() {
        let plan = TabBatchPlan(action: .sleep, verdicts: [
            (ids[0], .applies), (ids[1], .nothingToDo), (ids[2], .skip(.busy)), (ids[3], .applies),
        ])
        XCTAssertEqual(plan.tabs, [ids[0], ids[3]])
        XCTAssertEqual(plan.skipped, [.busy])
    }

    func testTheSingleSleepChecksMapToTheBatchs() {
        XCTAssertEqual(TabBatchVerdict(sleep: nil), .applies)
        XCTAssertEqual(TabBatchVerdict(sleep: .asleep), .nothingToDo)
        XCTAssertEqual(TabBatchVerdict(sleep: .unloaded), .nothingToDo)
        XCTAssertEqual(TabBatchVerdict(sleep: .notLoaded), .nothingToDo)
        XCTAssertEqual(TabBatchVerdict(sleep: .onScreen), .skip(.onScreen))
        XCTAssertEqual(TabBatchVerdict(sleep: .inUse(.downloading)), .skip(.inUse(.downloading)))
        XCTAssertEqual(TabBatchVerdict(sleep: .engineCannotFreeze), .skip(.cannotFreeze))
        XCTAssertEqual(TabBatchVerdict(sleep: .notNow), .skip(.busy))
    }

    func testTheTooltipTakesTheSharedWordingAndNamesTheSkips() {
        XCTAssertEqual(TabBatchPlan(action: .sleep, tabs: ids).help, TabSleepUnavailable.sleepHelp)
        XCTAssertEqual(TabBatchPlan(action: .unload, tabs: ids).help, TabSleepUnavailable.unloadHelp)
        XCTAssertEqual(TabBatchPlan(action: .sleep, tabs: ids, skipped: [.onScreen]).help,
                       TabSleepUnavailable.sleepHelp + " Skips 1: on screen.")
        XCTAssertEqual(TabBatchPlan(action: .sleep, skipped: [.inUse(.capturing)]).help, "None can sleep now: camera or mic.")
        XCTAssertEqual(TabBatchPlan(action: .unload, skipped: [.loading]).help, "None can unload now: loading.")
        XCTAssertEqual(TabBatchPlan(action: .sleep).help, "Already asleep or not loaded.")
        XCTAssertEqual(TabBatchPlan(action: .unload).help, "Already unloaded or not loaded.")
    }

    func testEveryReasonHasItsPhrase() {
        let phrases: [TabBatchSkip: String] = [
            .onScreen: "on screen", .loading: "loading", .cannotFreeze: "can't freeze", .busy: "busy",
            .inUse(.playingSound): "playing sound", .inUse(.capturing): "camera or mic", .inUse(.shared): "shared",
            .inUse(.downloading): "downloading", .inUse(.waitingForAnswer): "waiting for you",
        ]
        for (skip, phrase) in phrases { XCTAssertEqual(skip.phrase, phrase) }
    }

    func testTheSummaryPutsTheCommonestReasonFirstAndStopsAtTwo() {
        XCTAssertEqual(TabBatchSkip.summary([.onScreen]), "on screen")
        XCTAssertEqual(TabBatchSkip.summary([.onScreen, .busy, .busy]), "busy, on screen")
        XCTAssertEqual(TabBatchSkip.summary([.onScreen, .busy]), "on screen, busy", "ties keep their order")
        XCTAssertEqual(TabBatchSkip.summary([.onScreen, .busy, .loading]), "on screen, busy and more")
        XCTAssertEqual(TabBatchSkip.summary([]), "")
    }

    func testTheToastSaysWhatWasDoneAndHowManyWereSkippedAndWhy() {
        XCTAssertEqual(TabBatchResult(action: .sleep, done: 3, skipped: []).toast, "Put 3 Tabs to Sleep")
        XCTAssertEqual(TabBatchResult(action: .sleep, done: 1, skipped: []).toast, "Put 1 Tab to Sleep")
        XCTAssertEqual(TabBatchResult(action: .sleep, done: 2, skipped: [.onScreen, .inUse(.playingSound)]).toast,
                       "Put 2 Tabs to Sleep · 2 skipped: on screen, playing sound")
        XCTAssertEqual(TabBatchResult(action: .sleep, done: 0, skipped: [.busy]).toast, "No Tabs Put to Sleep · 1 skipped: busy")
        XCTAssertEqual(TabBatchResult(action: .unload, done: 4, skipped: []).toast, "Unloaded 4 Tabs")
        XCTAssertEqual(TabBatchResult(action: .unload, done: 1, skipped: [.loading]).toast, "Unloaded 1 Tab · 1 skipped: loading")
        XCTAssertEqual(TabBatchResult(action: .unload, done: 0, skipped: [.onScreen]).toast, "No Tabs Unloaded · 1 skipped: on screen")
        XCTAssertEqual(TabBatchResult(action: .sleep, done: 1, skipped: []).systemImage, "moon.zzz.fill")
        XCTAssertEqual(TabBatchResult(action: .unload, done: 1, skipped: []).systemImage, "arrow.down.to.line")
    }
}
