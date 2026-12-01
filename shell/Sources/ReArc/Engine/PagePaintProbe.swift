import Foundation

/// Engines that can tell when the page they show has first drawn something.
/// A Peek keeps its own surface over its page until then (`PeekPageCover`).
protocol FirstPaintReporting: AnyObject {
    /// Runs on the main thread when the current document has drawn something,
    /// once for each document that commits while it is set. Nil stops the
    /// engine looking.
    var onFirstPaint: (() -> Void)? { get set }
    /// The engine can tell for a document at `url`.
    func reportsFirstPaint(of url: URL?) -> Bool
}

/// Engines whose page is drawn into the window by another process (Chromium:
/// the GPU process, through a layer the page's view hosts).
///
/// When such a page is taken out of its window, two things change on screen:
/// the engine hears that the page is hidden and the GPU process lets go of
/// its picture, and the window takes the page's view out and draws what
/// comes instead (a Peek's closing card, the blank window after an unload).
/// They are two processes' changes and nothing orders them: for a frame or
/// two the page's view could still be in the window with its picture gone,
/// and what is under the picture is the engine's own white. Seen on 1615:
/// one white card frame when a Peek closed, two white frames before an
/// unloaded tab's window went blank.
///
/// So the shell first stops drawing the page, in a change of its own that
/// reaches the screen before the engine is told anything: what was behind the
/// page shows (the Peek card's surface, the page card's fill), which is what
/// the window is about to show anyway. Then the page is taken out as before.
protocol PageLeaveHiding: AnyObject {
    /// Stops drawing the page where it is shown, now. Call it before the
    /// change that takes the page out of its window, in the same turn. A page
    /// that stays after all is drawn again a moment later.
    func hidePageBeforeItLeaves()
}

/// How the Chromium engine learns of a document's first paint with no engine
/// event for it: it asks the document's paint timing from the isolated editor
/// world, a few times a second, until an entry is there. Chromium adds the
/// entry when the frame has been presented (a box, text, or the page's own
/// background colour), so an entry means the view shows the page and no
/// longer the engine's blank white. A hidden page has none: it draws when
/// it is shown. The page's own scripts cannot change the answer (the world
/// has its own `performance` wrapper), and it only ever lifts a cover.
/// Checked on 156.0.8078.114, headless: true while the page still loads,
/// never in a background tab, 59 ms after that tab is shown.
enum PagePaintProbe {
    /// True once the document has a paint timing entry.
    static let source = "performance.getEntriesByType('paint').length > 0"
    static let interval: Duration = .milliseconds(50)
    static let evaluationTimeoutMS: UInt32 = 1000
    /// The probe gives up after this many asks (about twice `PeekPageCover.limit`).
    static let maximumAsks = 200

    /// Documents the engine evaluates scripts in (C-ABI.md "Script
    /// evaluation": http(s) and data; file and internal pages are refused).
    static func canAsk(_ url: URL?) -> Bool {
        switch url?.scheme?.lowercased() {
        case "http", "https", "data": return true
        default: return false
        }
    }

    /// The evaluation's decoded JSON value says the document has painted.
    static func hasPainted(_ value: Any) -> Bool {
        // JSON true decodes to an NSNumber: only the boolean one counts.
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }
}
