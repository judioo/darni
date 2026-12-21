import AppKit
import PasteboardTestGuard
import XCTest

/// Owner bug 12-18: tests copied to NSPasteboard.general, the owner's clipboard,
/// and a rich copy froze their clipboard manager. Every test target links
/// PasteboardTestGuard: in a test process a private stand-in answers for the
/// general pasteboard, and a test that touches it fails.
final class PasteboardTestGuardTests: XCTestCase {
    func testTheGuardStandsInForTheGeneralPasteboardInThisBundle() {
        XCTAssertTrue(PasteboardTestGuardIsInstalled())
        XCTAssertNotEqual(PasteboardTestGuardStandInName(), NSPasteboard.Name.general.rawValue)
    }

    /// Both ways to name the general pasteboard reach the stand-in, never the
    /// person's clipboard, and the touch fails the test that made it.
    func testTouchingTheGeneralPasteboardFailsTheTestAndNeverReachesTheClipboard() {
        let before = PasteboardTestGuardTouchCount()
        XCTExpectFailure("the guard fails a test that touches the general pasteboard") {
            XCTAssertEqual(NSPasteboard.general.name.rawValue, PasteboardTestGuardStandInName())
            XCTAssertEqual(NSPasteboard(name: .general).name.rawValue, PasteboardTestGuardStandInName())
        }
        XCTAssertEqual(PasteboardTestGuardTouchCount(), before + 2)
    }
}
