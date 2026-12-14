import XCTest
@testable import SidebarModel

/// Security PD-01 (2026-12-14): a private window's download is its private
/// session's alone. The rule, without a controller or a view.
final class PrivateDownloadsTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let a = UUID()
    private let b = UUID()

    private func event(_ kind: DownloadEvent.Kind, _ guid: String, path: String = "", received: Int64 = 10, total: Int64 = 100,
                       state: DownloadState = .inProgress) -> DownloadEvent {
        DownloadEvent(kind: kind, guid: guid, url: "https://private.test/\(guid)", targetPath: path, receivedBytes: received, totalBytes: total,
                      state: state)
    }

    func testADownloadIsItsSessionsFromTheEnginesFirstWord() {
        var downloads = PrivateDownloads()
        XCTAssertTrue(downloads.isEmpty)
        XCTAssertNil(downloads.apply(event(.created, "shared"), source: .chromium, now: t0), "a download of no private session is not taken here")
        XCTAssertTrue(downloads.lists.isEmpty)

        downloads.adopt("x", session: a)
        XCTAssertFalse(downloads.isEmpty)
        XCTAssertEqual(downloads.session(of: "x"), a)
        downloads.adopt("x", session: b)
        XCTAssertEqual(downloads.session(of: "x"), a, "the first word stands")
        downloads.adopt("", session: a)
        XCTAssertNil(downloads.session(of: ""))

        let outcome = downloads.apply(event(.created, "x"), source: .chromium, now: t0)
        XCTAssertEqual(outcome, PrivateDownloads.Outcome(session: a, change: .inserted("x"), cue: nil))
        XCTAssertEqual(downloads.list(in: a).records.map(\.id), ["x"])
        XCTAssertTrue(downloads.list(in: b).records.isEmpty, "another private session has none of it")
        XCTAssertEqual(downloads.record(withID: "x")?.url, "https://private.test/x")
        XCTAssertNil(downloads.record(withID: "shared"))
    }

    /// Each session has its own cue and its own counts: one window's download
    /// drops no icon and fills no ring in another's.
    func testEachSessionHasItsOwnCueAndItsOwnProgress() {
        var downloads = PrivateDownloads()
        downloads.adopt("x", session: a)
        downloads.adopt("y", session: b)
        _ = downloads.apply(event(.created, "x"), source: .chromium, now: t0)
        XCTAssertNil(downloads.startCues[a], "no destination yet: the save panel may still be open")
        let cued = downloads.apply(event(.updated, "x", path: "/d/Secret.docx", received: 25), source: .chromium, now: t0)
        XCTAssertEqual(cued?.cue, DownloadStartCue(serial: 1, id: "x", fileName: "Secret.docx"))
        XCTAssertEqual(downloads.startCues[a]?.id, "x")
        XCTAssertNil(downloads.startCues[b])

        _ = downloads.apply(event(.created, "y", path: "/d/Other.zip", received: 80), source: .webKit, now: t0)
        XCTAssertEqual(downloads.startCues[b]?.fileName, "Other.zip")
        XCTAssertEqual(downloads.startCues[b]?.serial, 1, "a session counts its own starts")
        XCTAssertEqual(downloads.startCues[a]?.id, "x")

        XCTAssertEqual(downloads.list(in: a).summary.active, 1)
        XCTAssertEqual(downloads.list(in: a).summary.activeFraction ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(downloads.list(in: b).summary.activeFraction ?? 0, 0.8, accuracy: 1e-9)
        _ = downloads.apply(event(.completed, "x", path: "/d/Secret.docx", received: 100, state: .complete), source: .chromium, now: t0)
        XCTAssertEqual(downloads.list(in: a).summary.active, 0)
        XCTAssertEqual(downloads.list(in: b).summary.active, 1)
    }

    /// A row that is removed, or cleared, leaves its id the session's: a late
    /// event for it comes here and never makes a row in the shared list.
    func testARemovedRowsIdStaysItsSessions() {
        var downloads = PrivateDownloads()
        downloads.adopt("x", session: a)
        downloads.adopt("y", session: a)
        downloads.adopt("z", session: b)
        _ = downloads.apply(event(.created, "x", path: "/d/x.zip", state: .complete), source: .chromium, now: t0)
        _ = downloads.apply(event(.created, "y", path: "/d/y.zip"), source: .chromium, now: t0)
        _ = downloads.apply(event(.created, "z", path: "/d/z.zip", state: .complete), source: .chromium, now: t0)

        XCTAssertEqual(downloads.clearFinished(in: a).map(\.id), ["x"], "Clear takes the session's finished rows")
        XCTAssertEqual(downloads.list(in: a).records.map(\.id), ["y"])
        XCTAssertEqual(downloads.list(in: b).records.map(\.id), ["z"], "and no other session's")

        XCTAssertTrue(downloads.remove(id: "y"))
        XCTAssertFalse(downloads.remove(id: "y"))
        XCTAssertFalse(downloads.remove(id: "shared"))
        XCTAssertTrue(downloads.list(in: a).records.isEmpty)
        XCTAssertEqual(downloads.session(of: "y"), a)
        XCTAssertEqual(downloads.apply(event(.removed, "y"), source: .chromium, now: t0)?.change, .ignored, "the engine's own word that it is gone")
        XCTAssertNotNil(downloads.apply(event(.cancelled, "x", state: .cancelled), source: .chromium, now: t0), "a late event is still taken here")
    }

    /// The session's last window closed: its rows and its cue go, and nothing more is taken for it.
    func testAnEndedSessionKeepsNothingAndTakesNothing() {
        var downloads = PrivateDownloads()
        downloads.adopt("x", session: a)
        downloads.adopt("z", session: b)
        _ = downloads.apply(event(.created, "x", path: "/d/x.zip"), source: .chromium, now: t0)
        _ = downloads.apply(event(.created, "z", path: "/d/z.zip"), source: .chromium, now: t0)

        XCTAssertEqual(downloads.endSession(a).map(\.id), ["x"])
        XCTAssertTrue(downloads.hasEnded(a))
        XCTAssertFalse(downloads.hasEnded(b))
        XCTAssertTrue(downloads.list(in: a).records.isEmpty)
        XCTAssertNil(downloads.startCues[a])
        XCTAssertNil(downloads.record(withID: "x"))
        // The engine cancels what was running as the session goes: the event is dropped, here.
        XCTAssertEqual(downloads.session(of: "x"), a, "the id is still the session's, so the shared list never gets the event")
        XCTAssertNil(downloads.apply(event(.cancelled, "x", path: "/d/x.zip", state: .cancelled), source: .chromium, now: t0))
        XCTAssertTrue(downloads.list(in: a).records.isEmpty)
        // A download that starts as the session ends is dropped too.
        downloads.adopt("late", session: a)
        XCTAssertNil(downloads.apply(event(.created, "late", path: "/d/late.zip"), source: .chromium, now: t0))
        XCTAssertNil(downloads.startCues[a])
        XCTAssertEqual(downloads.endSession(a), [])
        // The other session is as it was.
        XCTAssertEqual(downloads.list(in: b).records.map(\.id), ["z"])
        XCTAssertEqual(downloads.startCues[b]?.id, "z")
    }
}
