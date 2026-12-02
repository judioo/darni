import CoreGraphics
import Foundation

/// Whether the self-test may post a pointer event at a point (`ChromiumSelfTest.postSessionMouse`).
/// A posted button press, drag or release goes to whatever window is on top at that point; on a
/// screen run that may be another app's (a notification, an alert, a window the owner left on
/// top). Security, 12-02 19:30 (before run 5e of the 12-03 engine): a down, drag or up is posted
/// only when the topmost window there, the one a mouse-down would hit
/// (`NSWindow.windowNumber(at:belowWindowWithWindowNumber: 0)`), is one of the self-test's own;
/// otherwise nothing is posted and the step fails. A move clicks nothing and is not checked.
enum SelfTestPointerTarget {
    /// The event types that act on the window under the point.
    static func actsOnWindow(_ type: CGEventType) -> Bool {
        type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged
            || type == .rightMouseDown || type == .rightMouseUp || type == .rightMouseDragged
            || type == .otherMouseDown || type == .otherMouseUp || type == .otherMouseDragged
    }

    /// Why the event must not be posted, or nil when it may. `topmost` is the window number a
    /// mouse-down at the point would hit (0: none); `ownWindows`, this process's window numbers.
    static func refusal(type: CGEventType, at point: CGPoint, topmost: Int, ownWindows: Set<Int>) -> String? {
        guard actsOnWindow(type) else { return nil }
        if topmost == 0 { return "no window at (\(Int(point.x)), \(Int(point.y))) for a \(name(type)); nothing posted" }
        guard ownWindows.contains(topmost) else {
            return "the window on top at (\(Int(point.x)), \(Int(point.y))) is window \(topmost), not one of the self-test's own; "
                + "the \(name(type)) was not posted"
        }
        return nil
    }

    static func name(_ type: CGEventType) -> String {
        switch type {
        case .leftMouseDown: return "left mouse down"
        case .leftMouseUp: return "left mouse up"
        case .leftMouseDragged: return "left mouse drag"
        case .rightMouseDown: return "right mouse down"
        case .rightMouseUp: return "right mouse up"
        case .rightMouseDragged: return "right mouse drag"
        case .otherMouseDown: return "other mouse down"
        case .otherMouseUp: return "other mouse up"
        case .otherMouseDragged: return "other mouse drag"
        case .mouseMoved: return "mouse move"
        default: return "event type \(type.rawValue)"
        }
    }
}
