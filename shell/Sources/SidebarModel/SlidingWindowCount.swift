import Foundation

/// How many things happened in the last `window` seconds. Pure, so the Mac and iOS share it,
/// and every rate rule tests its counting with its own clock.
///
/// Only the newest `limit` times are kept: a rule asks whether the count has reached `limit`,
/// so older ones never change its answer, and a flood does not grow the list. A time later
/// than `now` (a clock set back) does not count.
///
/// Used by the flood guard on links from other apps (`ExternalLinkFlood`, 5 in 10 s) and by
/// the cap on an extension's tabs and windows (`ExtensionTabRate`, 10 in 10 s).
public struct SlidingWindowCount: Equatable, Sendable {
    public let limit: Int
    public let window: TimeInterval
    /// Oldest first. Never more than `limit`.
    public private(set) var times: [Date] = []

    public init(limit: Int, window: TimeInterval) {
        self.limit = max(1, limit)
        self.window = window
    }

    /// Whether `date` is in the window that ends at `now`.
    public func isRecent(_ date: Date, at now: Date) -> Bool {
        date <= now && now.timeIntervalSince(date) < window
    }

    /// How many of the kept times are in the window at `now`. The others are forgotten.
    @discardableResult
    public mutating func count(at now: Date) -> Int {
        let window = window
        times.removeAll { !($0 <= now && now.timeIntervalSince($0) < window) }
        return times.count
    }

    /// Whether `limit` things already happened in the window at `now`.
    public mutating func isFull(at now: Date) -> Bool {
        count(at: now) >= limit
    }

    /// One more thing happened at `now`. The oldest goes when more than `limit` would be kept.
    public mutating func record(at now: Date) {
        count(at: now)
        times.append(now)
        if times.count > limit { times.removeFirst(times.count - limit) }
    }

    /// The latest time kept, recent or not.
    public var latest: Date? { times.last }

    /// Starts the count again.
    public mutating func reset() {
        times = []
    }
}
