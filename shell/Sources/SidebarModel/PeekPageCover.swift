import Foundation

/// What a Peek's card shows over its page until the page has drawn
/// something. A page that has drawn nothing is a blank white view, so the
/// card keeps its own surface over it, with the load bar after a moment.
///
/// The cover lifts once, at the first of:
/// - the page's first paint (`painted`), when the engine can report one;
/// - `paintGrace` after its document committed with no paint reported
///   (`unreportedPaintGrace` when the engine cannot report one);
/// - `settledGrace` after its load ended;
/// - `limit` after the page went into the card, so a slow page still shows.
///
/// A hidden page draws nothing, so each wait runs from the moment the page
/// is in the card (`pageShown`) when that is later. Later navigations in the
/// same Peek are never covered. Times are seconds on any one monotonic clock.
public struct PeekPageCover: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The page shows.
        case clear
        /// The card's own surface over the page.
        case plain
        /// The surface with the loading indicator.
        case loading
    }

    /// Why the cover lifted.
    public enum Lift: Equatable, Sendable {
        case painted
        case paintGrace
        case loadEnded
        case limit
    }

    /// A page that draws this soon after it is shown never gets the indicator.
    public static let indicatorDelay = 0.2
    /// After the commit, when the engine reports the first paint.
    public static let paintGrace = 2.5
    /// After the commit, when it cannot: about a frame or two of drawing.
    public static let unreportedPaintGrace = 0.25
    /// After the load ended with no paint reported: a page that loaded
    /// before it was shown still has its first frame to draw.
    public static let settledGrace = 0.5
    /// After the page went into the card.
    public static let limit = 5.0

    public private(set) var shownAt: TimeInterval?
    public private(set) var committedAt: TimeInterval?
    /// The engine reports the first paint of the committed document.
    public private(set) var reportsPaint = false
    public private(set) var loadEndedAt: TimeInterval?
    /// Set once: the page shows from then on.
    public private(set) var lift: Lift?

    public init() {}

    public var isLifted: Bool { lift != nil }

    /// The page went into the card (the card is full size).
    public mutating func pageShown(at now: TimeInterval) {
        advance(to: now)
        if shownAt == nil { shownAt = now }
    }

    /// The page's document committed. Only the first one counts: a later
    /// document (a script's redirect) must not push the wait back.
    public mutating func committed(at now: TimeInterval, reportsPaint: Bool) {
        advance(to: now)
        guard committedAt == nil else { return }
        committedAt = now
        self.reportsPaint = reportsPaint
    }

    /// The load ended, finished or failed.
    public mutating func loadEnded(at now: TimeInterval) {
        advance(to: now)
        if loadEndedAt == nil { loadEndedAt = now }
    }

    /// The page drew something. Before the page is in the card too: it then
    /// shows at once, with no cover.
    public mutating func painted() {
        if lift == nil { lift = .painted }
    }

    /// Lifts the cover when a wait has run out by `now`.
    public mutating func advance(to now: TimeInterval) {
        guard lift == nil, let due = deadline, due.time <= now else { return }
        lift = due.lift
    }

    public func phase(at now: TimeInterval) -> Phase {
        if lift != nil { return .clear }
        guard let shownAt else { return .plain }
        if let due = deadline, due.time <= now { return .clear }
        return now >= shownAt + Self.indicatorDelay ? .loading : .plain
    }

    /// When `phase` next changes by time alone; nil when only an event can change it.
    public func nextChange(after now: TimeInterval) -> TimeInterval? {
        guard lift == nil, let shownAt, let due = deadline, due.time > now else { return nil }
        let indicator = shownAt + Self.indicatorDelay
        return indicator > now ? min(indicator, due.time) : due.time
    }

    /// The earliest wait that lifts the cover; nil until the page is in the card.
    private var deadline: (time: TimeInterval, lift: Lift)? {
        guard let shownAt else { return nil }
        var due: (time: TimeInterval, lift: Lift) = (shownAt + Self.limit, .limit)
        if let committedAt {
            let time = max(committedAt, shownAt) + (reportsPaint ? Self.paintGrace : Self.unreportedPaintGrace)
            if time < due.time { due = (time, .paintGrace) }
        }
        if let loadEndedAt {
            let time = max(loadEndedAt, shownAt) + Self.settledGrace
            if time < due.time { due = (time, .loadEnded) }
        }
        return due
    }
}
