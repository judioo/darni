import XCTest
@testable import SidebarModel

/// The area capture's menu beside the capture (Arc's, owner's report of 2026-12-07).
final class CaptureResultMenuTests: XCTestCase {

    func testTheRowsAreArcsInArcsGroups() {
        XCTAssertEqual(CaptureResultAction.groups.map { $0.map(\.title) }, [
            ["Save to Library", "Copy", "Save…", "Send via iMessage…"],
            ["Edit", "Retake"],
            ["New Easel"],
        ])
        XCTAssertEqual(CaptureResultAction.sendToPlaceholder, "Send To…")
        XCTAssertEqual(Set(CaptureResultAction.groups.joined()), Set(CaptureResultAction.allCases), "every action has a row")
    }

    // MARK: Placement

    private let menuWidth = 200.0, menuHeight = 260.0

    private func origin(_ region: CaptureRect, view: (Double, Double) = (1000, 700)) -> (x: Double, y: Double) {
        CaptureResultMenuLayout.origin(region: region, menuWidth: menuWidth, menuHeight: menuHeight, viewWidth: view.0, viewHeight: view.1)
    }

    func testTheMenuSitsToTheLeftOfTheCaptureTopsInLine() {
        let spot = origin(CaptureRect(x: 600, y: 300, width: 300, height: 200))
        XCTAssertEqual(spot.x, 600 - CaptureResultMenuLayout.gap - menuWidth)
        XCTAssertEqual(spot.y, 300)
    }

    func testWithNoRoomOnTheLeftItGoesRightThenBelowThenAbove() {
        let right = origin(CaptureRect(x: 50, y: 100, width: 300, height: 200))
        XCTAssertEqual(right.x, 50 + 300 + CaptureResultMenuLayout.gap)
        XCTAssertEqual(right.y, 100)

        let below = origin(CaptureRect(x: 100, y: 50, width: 820, height: 200))
        XCTAssertEqual(below.x, 100)
        XCTAssertEqual(below.y, 50 + 200 + CaptureResultMenuLayout.gap)

        let above = origin(CaptureRect(x: 100, y: 400, width: 820, height: 290))
        XCTAssertEqual(above.x, 100)
        XCTAssertEqual(above.y, 400 - CaptureResultMenuLayout.gap - menuHeight)

        let inside = origin(CaptureRect(x: 0, y: 0, width: 1000, height: 700))
        XCTAssertEqual(inside.x, CaptureResultMenuLayout.margin)
        XCTAssertEqual(inside.y, CaptureResultMenuLayout.margin, "a capture of the whole page has the menu inside its corner")
    }

    func testTheMenuIsKeptInsideThePage() {
        let low = origin(CaptureRect(x: 600, y: 650, width: 300, height: 40))
        XCTAssertEqual(low.y, 700 - menuHeight - CaptureResultMenuLayout.margin, "a capture near the bottom pulls the menu up")
        let high = origin(CaptureRect(x: 600, y: -40, width: 300, height: 100))
        XCTAssertEqual(high.y, CaptureResultMenuLayout.margin)
        let tiny = origin(CaptureRect(x: 10, y: 10, width: 20, height: 20), view: (150, 120))
        XCTAssertEqual(tiny.x, CaptureResultMenuLayout.margin, "a page smaller than the menu still starts it at the edge")
        XCTAssertEqual(tiny.y, CaptureResultMenuLayout.margin)
    }

    func testOnlyAClickBesideTheCaptureAndTheMenuDismisses() {
        let region = CaptureRect(x: 600, y: 300, width: 300, height: 200)
        let menu = CaptureRect(x: 388, y: 300, width: 200, height: 260)
        XCTAssertFalse(CaptureResultMenuLayout.clickDismisses(x: 700, y: 400, region: region, menu: menu), "on the capture")
        XCTAssertFalse(CaptureResultMenuLayout.clickDismisses(x: 400, y: 310, region: region, menu: menu), "on the menu")
        XCTAssertTrue(CaptureResultMenuLayout.clickDismisses(x: 100, y: 100, region: region, menu: menu))
        XCTAssertTrue(CaptureResultMenuLayout.clickDismisses(x: 594, y: 310, region: region, menu: menu), "the gap between them")
    }

    // MARK: Send To…

    private let recipes = UUID(), travel = UUID(), cafe = UUID(), kitchen = UUID(), work = UUID()

    private func search(_ query: String) -> [CaptureSendTarget] {
        CaptureSendSearch.targets(query: query,
                                  easels: [(recipes, "Recipes"), (travel, "Travel plans"), (cafe, "Café ideas"), (UUID(), " ")],
                                  spaces: [(kitchen, "Kitchen recipes"), (work, "Work")])
    }

    func testSendToMatchesEveryWordIgnoringCaseAndAccentsEaselsFirst() {
        XCTAssertEqual(search("RECIPES"), [.easel(documentID: recipes, title: "Recipes"), .space(id: kitchen, name: "Kitchen recipes")])
        XCTAssertEqual(search("cafe"), [.easel(documentID: cafe, title: "Café ideas")])
        XCTAssertEqual(search("plans travel"), [.easel(documentID: travel, title: "Travel plans")])
        XCTAssertEqual(search("kitchen  rec"), [.space(id: kitchen, name: "Kitchen recipes")])
        XCTAssertEqual(search("zebra"), [])
        XCTAssertEqual(search("").count, 5, "an empty field lists all, untitled ones left out")
    }

    func testSendToListsEachTargetOnceAndNoMoreThanTheLimit() {
        let id = UUID()
        let many = (0 ..< 20).map { (documentID: UUID(), title: "Easel \($0)") }
        XCTAssertEqual(CaptureSendSearch.targets(query: "easel", easels: many, spaces: []).count, CaptureSendSearch.limit)
        XCTAssertEqual(CaptureSendSearch.targets(query: "a", easels: [(id, "A"), (id, "A")], spaces: []).count, 1,
                       "an Easel in two places is one target")
        XCTAssertEqual(CaptureSendTarget.easel(documentID: id, title: "A").title, "A")
        XCTAssertEqual(CaptureSendTarget.space(id: id, name: "Home").title, "Home")
    }

    // MARK: The menu's keys

    func testTypingTurnsTheRowsIntoMatchesAndTheArrowsGoRound() {
        var menu = CaptureResultMenuState()
        XCTAssertEqual(menu.rows.count, CaptureResultAction.allCases.count)
        XCTAssertNil(menu.submittedRow, "Return picks nothing until a row is highlighted")
        menu.move(by: 1)
        XCTAssertEqual(menu.submittedRow, .action(.saveToLibrary))
        menu.move(by: -1)
        XCTAssertEqual(menu.submittedRow, .action(.newEasel), "↑ from the first row goes to the last")
        menu.move(by: 1)
        XCTAssertEqual(menu.submittedRow, .action(.saveToLibrary))

        let target = CaptureSendTarget.easel(documentID: recipes, title: "Recipes")
        menu.setQuery("rec", targets: [target])
        XCTAssertTrue(menu.isSearching)
        XCTAssertEqual(menu.rows, [.target(target)])
        XCTAssertEqual(menu.submittedRow, .target(target), "Return sends to the first match")
        menu.setQuery("zzz", targets: [])
        XCTAssertNil(menu.submittedRow)
        menu.move(by: 1)
        XCTAssertNil(menu.highlighted, "no rows, nothing to highlight")
        menu.setQuery("  ", targets: [target])
        XCTAssertFalse(menu.isSearching, "spaces alone are not a search")
        XCTAssertEqual(menu.rows.first, .action(.saveToLibrary))

        menu.highlight(.action(.retake))
        XCTAssertEqual(menu.submittedRow, .action(.retake), "the pointer highlights a row")
        menu.highlight(nil)
        XCTAssertNil(menu.submittedRow)
    }

    // Found on screen 2026-12-07: "alp", ↓, Return sent the capture to the
    // first match, not the highlighted one. The field writes its unchanged
    // text back on Return, and every write put the highlight on row 0.

    private var alphaOne: CaptureSendTarget { .easel(documentID: recipes, title: "Alpha One") }
    private var alphaTwo: CaptureSendTarget { .easel(documentID: travel, title: "Alpha Two") }
    private var alphaThree: CaptureSendTarget { .space(id: kitchen, name: "Alpha Three") }

    func testTypeDownReturnCommitsTheHighlightedRow() {
        var menu = CaptureResultMenuState()
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        menu.move(by: 1)
        XCTAssertEqual(menu.submittedRow, .target(alphaTwo))
        // Return: the field's write of the text it already has, then the pick.
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.submittedRow, .target(alphaTwo), "Return sends to the highlighted row, not the first")
    }

    func testTheSameTextAgainKeepsTheHighlight() {
        var menu = CaptureResultMenuState()
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        menu.move(by: 2)
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.highlighted, 2)
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.highlighted, 2, "however many times it is written")

        // The list changed under the same text: the highlight follows its row.
        menu.setQuery("alp", targets: [alphaThree, alphaOne, alphaTwo])
        XCTAssertEqual(menu.submittedRow, .target(alphaThree))
        XCTAssertEqual(menu.highlighted, 0)
        // Its row is gone: the first match, as after typing.
        menu.move(by: 2)
        XCTAssertEqual(menu.submittedRow, .target(alphaTwo))
        menu.setQuery("alp", targets: [alphaThree, alphaOne])
        XCTAssertEqual(menu.submittedRow, .target(alphaThree))
        menu.setQuery("alp", targets: [])
        XCTAssertNil(menu.highlighted)

        // Nothing highlighted (the pointer left the list) stays nothing:
        // Return never picks a row that is not shown highlighted.
        menu.setQuery("alp", targets: [alphaOne, alphaTwo])
        menu.setQuery("alpha", targets: [alphaOne, alphaTwo])
        menu.highlight(nil)
        menu.setQuery("alpha", targets: [alphaOne, alphaTwo])
        XCTAssertNil(menu.submittedRow)
    }

    func testTheSameEmptyTextAgainKeepsTheHighlightedAction() {
        var menu = CaptureResultMenuState()
        menu.move(by: 1)
        menu.move(by: 1)
        XCTAssertEqual(menu.submittedRow, .action(.copy))
        menu.setQuery("", targets: [alphaOne])
        XCTAssertEqual(menu.submittedRow, .action(.copy), "Return on an action row the arrows chose runs it")
        var untouched = CaptureResultMenuState()
        untouched.setQuery("", targets: [alphaOne])
        XCTAssertNil(untouched.submittedRow, "Return with nothing highlighted still picks nothing")
    }

    func testChangedTextStillPutsTheHighlightOnTheFirstMatch() {
        var menu = CaptureResultMenuState()
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        menu.move(by: 2)
        menu.setQuery("alph", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.highlighted, 0, "one more letter, the same matches: the first is highlighted")
        menu.move(by: 1)
        menu.setQuery("alp", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.highlighted, 0, "a letter deleted")
        menu.move(by: 1)
        menu.setQuery("alp ", targets: [alphaOne, alphaTwo, alphaThree])
        XCTAssertEqual(menu.highlighted, 0, "a space is a change too")
        menu.move(by: 1)
        menu.setQuery("", targets: [])
        XCTAssertNil(menu.highlighted, "cleared: the actions, none highlighted")
        menu.move(by: 1)
        menu.setQuery("a", targets: [alphaOne])
        XCTAssertEqual(menu.submittedRow, .target(alphaOne), "from an action row to the first match")
    }

    func testHiddenRowsAreLeftOutAndAnEmptyGroupGoes() {
        let menu = CaptureResultMenuState(hiddenActions: [.sendViaMessages, .edit, .retake])
        XCTAssertEqual(menu.actionGroups, [[.saveToLibrary, .copy, .save], [.newEasel]])
        XCTAssertFalse(menu.rows.contains(.action(.edit)))
    }

    // MARK: Save…

    func testSaveSuggestsTheTitleAndTimeAsAMacScreenshotIs() {
        let date = Date(timeIntervalSince1970: 1_796_639_732) // 2026-12-07 10:35:32 UTC
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(CaptureFileName.suggested(title: "Food | The Guardian", date: date, timeZone: utc),
                       "Food | The Guardian 2026-12-07 at 10.35.32.png")
        XCTAssertEqual(CaptureFileName.suggested(title: "a/b:c\\d\ne", date: date, timeZone: utc), "a b c d e 2026-12-07 at 10.35.32.png")
        XCTAssertEqual(CaptureFileName.suggested(title: "  ", date: date, timeZone: utc), "Capture 2026-12-07 at 10.35.32.png")
        XCTAssertLessThan(CaptureFileName.suggested(title: String(repeating: "x", count: 500), date: date, timeZone: utc).count, 160)
    }
}
