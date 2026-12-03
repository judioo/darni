import XCTest
@testable import SidebarModel

/// Owner, 2026-12-03: the arrow keys did not move between sidebar rows. What each key
/// does from each kind of stop: favourites' tiles, rows, open and closed folders.
final class SidebarKeyboardNavigationTests: XCTestCase {
    private typealias Row = SidebarKeyboardStops.Row

    private let f = (0 ..< 6).map { _ in UUID() }
    private let pinnedTab = UUID(), folder = UUID(), child1 = UUID(), child2 = UUID(), closed = UUID()
    private let group = UUID(), grouped = UUID(), today1 = UUID(), today2 = UUID()

    /// Six favourites four to a line (the last line has two), then Pinned: a tab, an
    /// open folder of two tabs, a closed folder; then Today: an open tab group of one
    /// tab and two tabs.
    private var stops: SidebarKeyboardStops {
        SidebarKeyboardStops(favorites: f, favoriteColumns: 4, rows: [
            Row(id: pinnedTab),
            Row(id: folder, isExpanded: true),
            Row(id: child1, depth: 1),
            Row(id: child2, depth: 1),
            Row(id: closed, isExpanded: false),
            Row(id: group, isExpanded: true),
            Row(id: grouped, depth: 1),
            Row(id: today1),
            Row(id: today2),
        ])
    }

    // MARK: Down and Up

    func testDownGoesThroughEveryRowAcrossSectionsAndIntoAndOutOfAnOpenFolder() {
        var at = pinnedTab
        var visited = [at]
        while case .move(let next) = stops.step(.down, from: at) {
            at = next
            visited.append(at)
        }
        XCTAssertEqual(visited, [pinnedTab, folder, child1, child2, closed, group, grouped, today1, today2])
        XCTAssertEqual(stops.step(.down, from: today2), .none, "the last row is the end")
    }

    func testUpGoesBackThroughEveryRowAndIntoTheFavorites() {
        var at = today2
        var visited = [at]
        while case .move(let next) = stops.step(.up, from: at) {
            at = next
            visited.append(at)
        }
        // From the list's first row to the first tile of the favourites' last line, then up a line.
        XCTAssertEqual(visited, [today2, today1, grouped, group, closed, child2, child1, folder, pinnedTab, f[4], f[0]])
        XCTAssertEqual(stops.step(.up, from: f[0]), .none, "the first line of tiles is the top")
    }

    func testDownInTheFavoritesGoesALineDownThenIntoTheList() {
        XCTAssertEqual(stops.step(.down, from: f[0]), .move(f[4]))
        XCTAssertEqual(stops.step(.down, from: f[1]), .move(f[5]))
        XCTAssertEqual(stops.step(.down, from: f[3]), .move(f[5]), "above a short last line: its last tile")
        XCTAssertEqual(stops.step(.down, from: f[4]), .move(pinnedTab), "from the last line, the list's first row")
        XCTAssertEqual(stops.step(.down, from: f[5]), .move(pinnedTab))
        XCTAssertEqual(stops.step(.up, from: f[5]), .move(f[1]))
    }

    func testWithNoFavoritesUpStopsAtTheFirstRow() {
        var bare = stops
        bare.favorites = []
        XCTAssertEqual(bare.step(.up, from: pinnedTab), .none)
        XCTAssertEqual(bare.step(.down, from: nil), .move(pinnedTab))
    }

    func testWithOnlyFavoritesDownStopsAtTheLastLine() {
        let only = SidebarKeyboardStops(favorites: f, favoriteColumns: 4)
        XCTAssertEqual(only.step(.down, from: f[5]), .none)
        XCTAssertEqual(only.step(.up, from: nil), .move(f[5]))
    }

    func testFromNoRowDownStartsAtTheTopAndUpAtTheBottom() {
        XCTAssertEqual(stops.step(.down, from: nil), .move(f[0]))
        XCTAssertEqual(stops.step(.up, from: nil), .move(today2))
        XCTAssertEqual(stops.step(.down, from: UUID()), .move(f[0]), "a row that is gone counts as none")
        XCTAssertEqual(stops.step(.left, from: nil), .none)
        XCTAssertEqual(stops.step(.right, from: nil), .none)
        XCTAssertEqual(stops.step(.open, from: nil), .none)
        XCTAssertEqual(SidebarKeyboardStops().step(.down, from: nil), .none, "an empty sidebar")
    }

    // MARK: Right and Left

    func testRightOpensAClosedFolderAndStepsIntoAnOpenOne() {
        XCTAssertEqual(stops.step(.right, from: closed), .expand(closed))
        XCTAssertEqual(stops.step(.right, from: folder), .move(child1))
        XCTAssertEqual(stops.step(.right, from: group), .move(grouped), "a tab group opens and closes as a folder does")
        XCTAssertEqual(stops.step(.right, from: pinnedTab), .none, "a tab does not open")
        XCTAssertEqual(stops.step(.right, from: child1), .none)
    }

    func testRightOnAnOpenFolderWithNothingInItDoesNothing() {
        let empty = SidebarKeyboardStops(rows: [Row(id: folder, isExpanded: true), Row(id: today1)])
        XCTAssertEqual(empty.step(.right, from: folder), .none)
    }

    func testLeftClosesAnOpenFolderAndGoesFromARowInsideOneToTheFolder() {
        XCTAssertEqual(stops.step(.left, from: folder), .collapse(folder))
        XCTAssertEqual(stops.step(.left, from: group), .collapse(group))
        XCTAssertEqual(stops.step(.left, from: child2), .move(folder))
        XCTAssertEqual(stops.step(.left, from: grouped), .move(group))
        XCTAssertEqual(stops.step(.left, from: closed), .none, "a closed folder at the top level stays")
        XCTAssertEqual(stops.step(.left, from: today1), .none)
    }

    func testLeftFromANestedFolderGoesToTheFolderAroundIt() {
        let inner = UUID(), leaf = UUID()
        let nested = SidebarKeyboardStops(rows: [
            Row(id: folder, isExpanded: true),
            Row(id: child1, depth: 1),
            Row(id: inner, depth: 1, isExpanded: false),
            Row(id: leaf, depth: 2),
        ])
        XCTAssertEqual(nested.step(.left, from: inner), .move(folder), "closed already: out to its parent")
        XCTAssertEqual(nested.step(.left, from: leaf), .move(inner), "a closed folder's shown tab goes to that folder")
        XCTAssertEqual(nested.step(.right, from: inner), .expand(inner))
    }

    func testRightAndLeftAmongTheFavoritesGoFromTileToTile() {
        XCTAssertEqual(stops.step(.right, from: f[0]), .move(f[1]))
        XCTAssertEqual(stops.step(.right, from: f[3]), .move(f[4]), "on to the next line")
        XCTAssertEqual(stops.step(.right, from: f[5]), .none)
        XCTAssertEqual(stops.step(.left, from: f[4]), .move(f[3]))
        XCTAssertEqual(stops.step(.left, from: f[0]), .none)
    }

    // MARK: Return

    func testReturnOpensTheRowTheKeyboardIsOn() {
        XCTAssertEqual(stops.step(.open, from: today1), .open(today1))
        XCTAssertEqual(stops.step(.open, from: folder), .open(folder))
        XCTAssertEqual(stops.step(.open, from: f[2]), .open(f[2]))
    }

    // MARK: A row that left

    func testTheKeyboardGoesToTheNearestRowLeftWhenItsRowIsGone() {
        let old = stops
        var now = old
        now.rows.removeAll { $0.id == today1 }
        XCTAssertEqual(now.replacement(for: today1, in: old), grouped, "the row before it")

        // A click closed the folder around the row: the folder is the nearest before it.
        now = old
        now.rows.removeAll { $0.id == child1 || $0.id == child2 }
        XCTAssertEqual(now.replacement(for: child2, in: old), folder)

        // Nothing before it is left: the first after it.
        let first = SidebarKeyboardStops(rows: [Row(id: pinnedTab), Row(id: today1)])
        XCTAssertEqual(SidebarKeyboardStops(rows: [Row(id: today1)]).replacement(for: pinnedTab, in: first), today1)
        XCTAssertNil(SidebarKeyboardStops().replacement(for: pinnedTab, in: first), "an empty sidebar has no row for it")
        XCTAssertNil(now.replacement(for: UUID(), in: old), "a row the old list never had")
    }

    func testTheStopsKnowTheirRows() {
        XCTAssertEqual(stops.ids.count, 15)
        XCTAssertTrue(stops.contains(f[3]))
        XCTAssertTrue(stops.contains(grouped))
        XCTAssertFalse(stops.contains(UUID()))
        XCTAssertEqual(SidebarKeyboardStops(favorites: f, favoriteColumns: 0).favoriteColumns, 1, "never no column")
    }
}
