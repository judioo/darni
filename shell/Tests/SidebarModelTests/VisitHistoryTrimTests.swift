import XCTest
@testable import SidebarModel

/// `VisitHistory.trim(toAtMost:since:)`: the iPhone's own limits on the shared history
/// (iOS milestone 7g2): a number of pages and an age, the oldest going first.
final class VisitHistoryTrimTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 2_000_000_000)

    private func history(pages: Int) -> VisitHistory {
        var history = VisitHistory()
        for index in 0..<pages {
            history.recordVisit(url: URL(string: "https://site\(index).example/")!, title: "Site \(index)",
                                at: start.addingTimeInterval(TimeInterval(index)))
        }
        return history
    }

    func testTheOldestGoBeyondTheCapacity() {
        var history = history(pages: 12)
        XCTAssertEqual(history.trim(toAtMost: 10, since: .distantPast), 2)
        XCTAssertEqual(history.count, 10)
        XCTAssertNil(history.record(for: URL(string: "https://site0.example/")!), "the oldest went")
        XCTAssertNil(history.record(for: URL(string: "https://site1.example/")!))
        XCTAssertNotNil(history.record(for: URL(string: "https://site11.example/")!), "the newest stays")
    }

    func testPagesLastVisitedBeforeTheDateGo() {
        var history = history(pages: 5)
        XCTAssertEqual(history.trim(toAtMost: 1_000, since: start.addingTimeInterval(3)), 3)
        XCTAssertEqual(Set(history.records.values.map(\.title)), ["Site 3", "Site 4"])
        // A page visited again is as new as its last visit.
        history.recordVisit(url: URL(string: "https://site3.example")!, title: nil, at: start.addingTimeInterval(100))
        XCTAssertEqual(history.trim(toAtMost: 1_000, since: start.addingTimeInterval(50)), 1)
        XCTAssertEqual(history.records.values.map(\.title), ["Site 3"])
    }

    func testTheSearchIndexFollowsTheTrim() {
        var history = history(pages: 3)
        history.trim(toAtMost: 1, since: .distantPast)
        XCTAssertEqual(history.matches(for: "site", now: start.addingTimeInterval(10)).map(\.record.title), ["Site 2"])
        XCTAssertEqual(history, VisitHistory(records: Array(history.records.values)), "the same value as a history made of what is left")
    }

    func testNothingChangesWithinTheLimits() {
        var history = history(pages: 3)
        let before = history
        XCTAssertEqual(history.trim(toAtMost: 3, since: start), 0)
        XCTAssertEqual(history, before)
        XCTAssertEqual(history.trim(toAtMost: -1, since: .distantPast), 3, "a negative capacity keeps nothing")
    }
}
