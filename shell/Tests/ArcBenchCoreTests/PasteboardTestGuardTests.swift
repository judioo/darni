import AppKit
import PasteboardTestGuard
import XCTest

/// Owner bug 12-18: no test reaches the person's clipboard. This bundle loads
/// the guard, which stands in for the general pasteboard and fails any test
/// that touches it (ReArcTests' PasteboardTestGuardTests proves the failure).
final class PasteboardTestGuardTests: XCTestCase {
    func testTheGuardStandsInForTheGeneralPasteboardInThisBundle() {
        XCTAssertTrue(PasteboardTestGuardIsInstalled())
        XCTAssertFalse(PasteboardTestGuardStandInName().isEmpty)
        XCTAssertNotEqual(PasteboardTestGuardStandInName(), NSPasteboard.Name.general.rawValue)
    }
}
