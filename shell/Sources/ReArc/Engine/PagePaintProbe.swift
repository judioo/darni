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
