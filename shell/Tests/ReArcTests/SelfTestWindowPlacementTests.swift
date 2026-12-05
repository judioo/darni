import AppKit
import XCTest
@testable import ReArc
import SidebarModel

/// RC 2103 (2026-12-05): six persistent alerts at the top-right of the built-in display made the
/// self-test's pointer guard refuse a click at (1471, 988) twice. With
/// `--rearc-selftest-clear-of-notifications` (release.sh passes it) the first window stays clear.
final class SelfTestWindowPlacementTests: XCTestCase {
    /// The built-in display of RC 2103 in AppKit coordinates: 1728 x 1117 pt, menu bar 33 pt.
    private let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)
    /// The alerts' area, x 1368–1704 and y 45–517 from the top, in AppKit coordinates.
    private var alerts: CGRect { CGRect(x: 1368, y: screen.maxY - 517, width: 1704 - 1368, height: 517 - 45) }
    private let refusedClick = CGPoint(x: 1471, y: 988)
    private let size = CGSize(width: 1280, height: 820)

    func testTheCentredWindowOfRC2103ReachedTheAlerts() {
        // What window.center() gave: the negative control.
        let centred = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        XCTAssertTrue(centred.intersects(alerts))
        XCTAssertTrue(alerts.contains(refusedClick))
    }

    func testTheFirstWindowIsClearOfTheAlertsWithRoomForFourNewWindows() {
        let frame = SelfTestWindowPlacement.firstWindowFrame(size: size, visible: visible, minimum: BrowserView.minimumSize)
        XCTAssertFalse(frame.intersects(alerts), "\(frame)")
        XCTAssertFalse(frame.contains(refusedClick))
        XCTAssertTrue(visible.contains(frame), "on the screen")
        XCTAssertEqual(frame.minX, SelfTestWindowPlacement.margin)
        XCTAssertEqual(frame.height, size.height, "its height kept")
        XCTAssertGreaterThanOrEqual(frame.width, BrowserView.minimumSize.width)
        var stepped = frame
        for step in 1...4 {
            stepped = stepped.offsetBy(dx: NewWindowPlacement.cascadeStep, dy: -NewWindowPlacement.cascadeStep)
            XCTAssertFalse(stepped.intersects(SelfTestWindowPlacement.notificationBand(in: visible)), "new window \(step): \(stepped)")
        }
        XCTAssertTrue(SelfTestWindowPlacement.notificationBand(in: visible).contains(alerts), "the band holds the alerts")
    }

    func testAWideScreenKeepsTheWindowsSize() {
        let wide = CGRect(x: 0, y: 0, width: 2560, height: 1415)
        let frame = SelfTestWindowPlacement.firstWindowFrame(size: size, visible: wide)
        XCTAssertEqual(frame.size, size)
        XCTAssertFalse(frame.intersects(SelfTestWindowPlacement.notificationBand(in: wide)))
        XCTAssertEqual(frame.midY, wide.midY, accuracy: 1)
    }

    func testASmallScreenShrinksTheWindowButNotBelowItsMinimum() {
        let small = CGRect(x: 0, y: 25, width: 1280, height: 775)
        let frame = SelfTestWindowPlacement.firstWindowFrame(size: size, visible: small, minimum: BrowserView.minimumSize)
        XCTAssertGreaterThanOrEqual(frame.width, BrowserView.minimumSize.width)
        XCTAssertLessThanOrEqual(frame.maxX, SelfTestWindowPlacement.notificationBand(in: small).minX)
        XCTAssertLessThanOrEqual(frame.height, small.height)
    }

    func testOnlyASelfTestRunAsksForIt() {
        let app = "/Applications/Darni.app/Contents/MacOS/ReArc"
        XCTAssertTrue(SelfTestWindowPlacement.isRequested([app, "--rearc-selftest", "--user-data-dir=/tmp/x", SelfTestWindowPlacement.flag]))
        XCTAssertFalse(SelfTestWindowPlacement.isRequested([app, "--rearc-selftest", "--user-data-dir=/tmp/x"]))
        XCTAssertFalse(SelfTestWindowPlacement.isRequested([app, SelfTestWindowPlacement.flag]), "the flag alone places nothing")
        // A launch carrying it is never the person's own (the self-test's flags are matched by prefix).
        XCTAssertEqual(ShellDataLocation.throwaway(arguments: [app, SelfTestWindowPlacement.flag]), .selfTest)
    }
}
