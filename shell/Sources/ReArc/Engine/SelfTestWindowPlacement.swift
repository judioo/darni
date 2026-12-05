import CoreGraphics
import Foundation
import SidebarModel

/// Where a self-test run started with `--rearc-selftest-clear-of-notifications` puts its first
/// browser window: on the left of the main screen, clear of the band at its right edge where
/// Notification Centre stacks banners and alerts. RC 2103 (2026-12-05) stopped twice at the
/// pointer guard (`SelfTestPointerTarget`) because six persistent alerts covered x 1368–1704,
/// y 45–517 (from the top) of the built-in display, and the first window, centred, reached
/// x 1504. release.sh passes the flag. Windows the self-test's steps place themselves keep their
/// frames; a new window steps 30 pt right (`NewWindowPlacement.cascadeStep`), so the first window
/// leaves room for `cascadeRoom` of them before the band.
enum SelfTestWindowPlacement {
    static let flag = "--rearc-selftest-clear-of-notifications"
    /// The width of the band, measured from the right edge of the screen's visible frame. RC 2103's
    /// alerts were 336 pt wide, 24 pt in from the edge (1728 pt display): 360 pt, and some margin.
    static let notificationBandWidth: CGFloat = 400
    /// Room left between the first window and the band for new windows stepped off it.
    static let cascadeRoom: CGFloat = 4 * 30
    /// The gap kept from the screen's left edge.
    static let margin: CGFloat = 20

    /// Only a self-test run asks for it.
    static func isRequested(_ arguments: [String]) -> Bool {
        arguments.contains(ShellDataLocation.selfTestFlag) && arguments.contains(flag)
    }

    /// The band Notification Centre uses on a screen with this visible frame (its whole height:
    /// alerts stack down from the top as more come).
    static func notificationBand(in visible: CGRect) -> CGRect {
        let width = min(notificationBandWidth, visible.width)
        return CGRect(x: visible.maxX - width, y: visible.minY, width: width, height: visible.height)
    }

    /// The first browser window's frame for a window of `size` on a screen with this visible
    /// frame: its size kept where it fits, shrunk where it must, never smaller than `minimum`;
    /// at the left, centred top to bottom, its right edge `cascadeRoom` short of the band.
    static func firstWindowFrame(size: CGSize, visible: CGRect, minimum: CGSize = .zero) -> CGRect {
        let band = notificationBand(in: visible)
        let room = band.minX - visible.minX - margin - cascadeRoom
        let width = max(minimum.width, min(size.width, room))
        let height = max(minimum.height, min(size.height, visible.height - 2 * margin))
        return CGRect(x: (visible.minX + margin).rounded(), y: (visible.midY - height / 2).rounded(.down),
                      width: width.rounded(.down), height: height.rounded(.down))
    }
}
