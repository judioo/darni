import XCTest
@testable import SidebarModel

/// tab/114: what the shell does with an extension's tabs.move (security PRE §3).
final class ExtensionTabMoveTests: XCTestCase {
    private let tab = UUID(), a = UUID(), b = UUID(), space = UUID(), other = UUID()

    private func decide(kind: Tab.Kind = .today, grouped: Bool = false, shown: Bool = false, source: UUID? = nil,
                        target: UUID?, sameProfile: Bool = true, index: Int = -1) -> ExtensionTabMoveDecision {
        ExtensionTabMove.decide(tabID: tab, kind: kind, inSplitOrGroup: grouped, isShown: shown, sourceSpace: source ?? space,
                                targetSpace: target, sameProfile: sameProfile, index: index, siblings: [a, tab, b])
    }

    func testAReorderPlacesItBeforeTheTabAtTheIndex() {
        XCTAssertEqual(decide(target: space, index: 0), .reorder(before: a))
        XCTAssertEqual(decide(target: space, index: 1), .reorder(before: b))
        XCTAssertEqual(decide(target: space, index: -1), .reorder(before: nil), "-1: the end")
        XCTAssertEqual(decide(target: space, index: 9), .reorder(before: nil))
    }

    func testAMoveKeepsTheTabsKind() {
        for kind in [Tab.Kind.pinned, .favorite] {
            if case .decline = decide(kind: kind, target: space, index: 0) {} else { XCTFail("\(kind) moved") }
        }
        if case .decline = decide(grouped: true, target: space) {} else { XCTFail("a split, folder or group tab moved") }
        XCTAssertEqual(decide(target: other), .toSpace(other), "a Today tab into another space's Today")
    }

    func testNeverAcrossProfilesNorIntoAWindowThatIsNotASpace() {
        if case .decline = decide(target: other, sameProfile: false) {} else { XCTFail("another profile") }
        if case .decline = decide(target: nil) {} else { XCTFail("an extension's own window") }
    }

    func testATabOnScreenIsNotMovedAway() {
        if case .decline = decide(shown: true, target: other) {} else { XCTFail("moved the tab on screen away") }
        XCTAssertEqual(decide(shown: true, target: space, index: 0), .reorder(before: a), "a reorder changes nothing shown")
    }

    func testThirtyMovesInTenSecondsThenOneToastPerBurst() {
        var rate = ExtensionEventRate()
        let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for i in 0..<30 { XCTAssertTrue(rate.admit("x", at: t0.addingTimeInterval(Double(i) * 0.1)).allowed) }
        XCTAssertEqual(rate.admit("x", at: t0.addingTimeInterval(3)).firstRefusal, true)
        XCTAssertEqual(rate.admit("x", at: t0.addingTimeInterval(3.1)).allowed, false)
        XCTAssertEqual(rate.admit("x", at: t0.addingTimeInterval(3.2)).firstRefusal, false, "one toast per burst")
        XCTAssertTrue(rate.admit("y", at: t0.addingTimeInterval(3.3)).allowed, "per extension")
        XCTAssertTrue(rate.admit("x", at: t0.addingTimeInterval(10.5)).allowed, "the window moves on")
    }
}
