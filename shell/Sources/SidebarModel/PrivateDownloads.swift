import Foundation

/// The downloads of private windows, by private session (security PD-01,
/// 2026-12-14). A private window's download is the session's own: it is
/// listed, cued and counted in that session's windows and nowhere else, and
/// it is never saved. Before, it was a row of the one list every window
/// shares: it showed in an ordinary window's tray, quick view and Library,
/// counted in the ordinary windows' progress, and was written to
/// `Downloads.json` with its name and address.
///
/// A download belongs here from the moment its engine says which private
/// session started it (`adopt`), before its first event. Its id stays the
/// session's for good: an event that comes after its row has gone, or after
/// the session ended, is dropped here and never makes a row in the shared list.
public struct PrivateDownloads {
    /// Each session's rows, with the counts its windows show (`DownloadList.summary`).
    public private(set) var lists: [UUID: DownloadList] = [:]
    /// Each session's newest start cue.
    public private(set) var startCues: [UUID: DownloadStartCue] = [:]
    private var owners: [String: UUID] = [:]
    private var ended: Set<UUID> = []
    private var cues: [UUID: DownloadStartCues] = [:]

    public init() {}

    /// What one event did.
    public struct Outcome: Equatable {
        public var session: UUID
        public var change: DownloadList.Change
        /// The download has just got its place: its file icon drops in its session's windows.
        public var cue: DownloadStartCue?
    }

    /// No download was ever a private session's: every event is the shared list's.
    public var isEmpty: Bool { owners.isEmpty }

    /// The private session a download belongs to; nil for the shared list's.
    public func session(of id: String) -> UUID? { owners[id] }

    public func hasEnded(_ session: UUID) -> Bool { ended.contains(session) }

    /// The engine says a new download started in a private session. The first word stands.
    public mutating func adopt(_ id: String, session: UUID) {
        guard !id.isEmpty, owners[id] == nil else { return }
        owners[id] = session
    }

    /// The session's rows, newest first; none for a session with no download, or one that ended.
    public func list(in session: UUID) -> DownloadList { lists[session] ?? DownloadList() }

    public func record(withID id: String) -> DownloadRecord? {
        owners[id].flatMap { lists[$0]?.record(withID: id) }
    }

    /// Applies an event of a download that is a session's. Nil: the download
    /// is not a private session's (the shared list's), or its session ended
    /// (the event is dropped).
    public mutating func apply(_ event: DownloadEvent, source: DownloadSource, now: Date) -> Outcome? {
        guard let session = owners[event.guid], !ended.contains(session) else { return nil }
        var list = lists[session] ?? DownloadList()
        let change = list.apply(event, source: source, now: now)
        lists[session] = list
        var tracker = cues[session] ?? DownloadStartCues()
        var cue: DownloadStartCue?
        if event.kind == .removed {
            tracker.forget(event.guid)
        } else {
            var inserted = false
            if case .inserted = change { inserted = true }
            if tracker.wants(inserted: inserted, id: event.guid, state: event.state) {
                cue = tracker.note(started: inserted && event.state == .inProgress, record: list.record(withID: event.guid), now: now)
            }
        }
        cues[session] = tracker
        if let cue { startCues[session] = cue }
        return Outcome(session: session, change: change, cue: cue)
    }

    /// Drops a row (Remove from List, a file moved to the Trash). Its id stays the session's.
    @discardableResult
    public mutating func remove(id: String) -> Bool {
        guard let session = owners[id], var list = lists[session] else { return false }
        let removed = list.remove(id: id)
        lists[session] = list
        cues[session]?.forget(id)
        return removed
    }

    /// Clear, in a private window: the session's finished rows go.
    public mutating func clearFinished(in session: UUID) -> [DownloadRecord] {
        guard var list = lists[session] else { return [] }
        let finished = list.clearFinished()
        lists[session] = list
        return finished
    }

    /// The session's last window closed: its rows and its cue go, and nothing
    /// more is taken for it. Returns the rows it had.
    @discardableResult
    public mutating func endSession(_ session: UUID) -> [DownloadRecord] {
        ended.insert(session)
        cues[session] = nil
        startCues[session] = nil
        return lists.removeValue(forKey: session)?.records ?? []
    }
}
