// What the self-test's posted pointer input does to the HID system's per-type idle times
// (CGEventSourceSecondsSinceLastEventType(.hidSystemState, type)), which screen-run-guard.sh
// reads. It does what the self-test's systemClick and systemDrag do, into a small window of its
// own under the pointer, one second apart, then puts the pointer back:
//   A. CGWarpMouseCursorPosition onto the window (no event)
//   B. one posted mouseMoved (what systemClick and systemDrag did before 12-02)
//   C. a posted left down and up after a warp (systemClick from 12-02)
//   D. a posted left down, 3 left drags and up after a warp (systemDrag from 12-02)
//   E. one mouseMoved posted at the session tap from a private-state source
//   F. a left down and up posted at the session tap from a private-state source
//   G. a left down, 3 left drags and up posted at the session tap from a private-state source
//      (the self-test's systemClick and systemDrag from 12-02 post as in E, F and G)
// It prints each step's start time; run screen-guard-sample.py beside it, which prints the time
// each type's idle time drops (the event's arrival in the HID system). It also says whether its
// window got the click and the drag. Run it only with the owner away (screen-run-guard.sh's check
// first): it moves the pointer and shows a window for about 6 seconds.
// Build: swiftc -O scripts/release/screen-guard-measure.swift -o <scratch>/screen-guard-measure
import AppKit

func stamp() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }

final class Recorder: NSView {
    var got: [String] = []
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { got.append("down") }
    override func mouseUp(with event: NSEvent) { got.append("up") }
    override func mouseDragged(with event: NSEvent) { got.append("drag") }
    override func mouseMoved(with event: NSEvent) { got.append("moved") }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.screens[0]
let frame = NSRect(x: screen.frame.minX + 40, y: screen.frame.maxY - 260, width: 240, height: 160)
let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.level = .screenSaver
window.isReleasedWhenClosed = false
let recorder = Recorder(frame: NSRect(origin: .zero, size: frame.size))
window.contentView = recorder
window.backgroundColor = .systemGray
window.acceptsMouseMovedEvents = true
app.activate(ignoringOtherApps: true)
window.orderFrontRegardless()

let saved = CGEvent(source: nil)?.location ?? .zero
let top = screen.frame.maxY
let center = CGPoint(x: frame.midX, y: top - frame.midY)
let source = CGEventSource(stateID: .hidSystemState)
func post(_ type: CGEventType, _ at: CGPoint) {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
}
let privateSource = CGEventSource(stateID: .privateState)
func postSession(_ type: CGEventType, _ at: CGPoint) {
    CGEvent(mouseEventSource: privateSource, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cgSessionEventTap)
}
func got() -> [String] { DispatchQueue.main.sync { let g = recorder.got; recorder.got = []; return g } }
func pointer() -> String { CGEvent(source: nil).map { "\(Int($0.location.x)),\(Int($0.location.y))" } ?? "?" }

print("post access \(CGPreflightPostEventAccess()), pointer at \(Int(saved.x)),\(Int(saved.y)), window centre \(Int(center.x)),\(Int(center.y))")
Thread.detachNewThread {
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) A warp"); CGWarpMouseCursorPosition(center)
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) A done: pointer \(pointer()), window got \(got())")
    print("\(stamp()) B posted mouseMoved"); post(.mouseMoved, center)
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) B done: window got \(got())")
    CGWarpMouseCursorPosition(center)
    Thread.sleep(forTimeInterval: 0.5)
    print("\(stamp()) C posted left down, up (after a warp)")
    post(.leftMouseDown, center); Thread.sleep(forTimeInterval: 0.06); post(.leftMouseUp, center)
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) C done: window got \(got())")
    CGWarpMouseCursorPosition(center)
    Thread.sleep(forTimeInterval: 0.5)
    print("\(stamp()) D posted left down, 3 drags, up (after a warp)")
    post(.leftMouseDown, center); Thread.sleep(forTimeInterval: 0.15)
    for i in 1...3 { post(.leftMouseDragged, CGPoint(x: center.x + CGFloat(10 * i), y: center.y)); Thread.sleep(forTimeInterval: 0.03) }
    post(.leftMouseUp, CGPoint(x: center.x + 30, y: center.y))
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) D done: window got \(got())")
    let aside = CGPoint(x: center.x - 40, y: center.y)
    print("\(stamp()) E session-tap private mouseMoved"); postSession(.mouseMoved, aside)
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) E done: pointer \(pointer()), window got \(got())")
    print("\(stamp()) F session-tap private left down, up"); postSession(.leftMouseDown, aside)
    Thread.sleep(forTimeInterval: 0.06); postSession(.leftMouseUp, aside)
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) F done: window got \(got())")
    print("\(stamp()) G session-tap private left down, 3 drags, up"); postSession(.leftMouseDown, aside)
    Thread.sleep(forTimeInterval: 0.15)
    for i in 1...3 { postSession(.leftMouseDragged, CGPoint(x: aside.x + CGFloat(10 * i), y: aside.y)); Thread.sleep(forTimeInterval: 0.03) }
    postSession(.leftMouseUp, CGPoint(x: aside.x + 30, y: aside.y))
    Thread.sleep(forTimeInterval: 1)
    print("\(stamp()) G done: window got \(got())")
    CGWarpMouseCursorPosition(saved)
    print("\(stamp()) pointer back at \(pointer())")
    DispatchQueue.main.async { window.orderOut(nil); app.terminate(nil) }
}
app.run()
