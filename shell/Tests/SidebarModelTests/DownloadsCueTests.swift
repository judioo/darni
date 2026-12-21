import XCTest
@testable import SidebarModel

/// Owner report 2026-12-08 (docs/bugs/DOWNLOADS-NO-INDICATOR-2026-12-08.md):
/// a download showed no sign that it started, the downloads list was drawn
/// straight over the sidebar's tabs, and Ask every time could not be found.
/// The decisions behind the fixes, without a view.
final class DownloadsCueTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func record(_ id: String, path: String = "", url: String? = nil, state: DownloadState = .inProgress) -> DownloadRecord {
        DownloadRecord(id: id, source: .chromium, url: url ?? "https://files.test/\(id)", targetPath: path, state: state, startedAt: t0)
    }

    // MARK: When a download cues

    /// A new download arrives with no destination: its cue waits for one, so
    /// the icon drops after Save when each file is asked for.
    func testTheCueWaitsForTheDestination() {
        var cues = DownloadStartCues()
        XCTAssertTrue(cues.wants(inserted: true, id: "a", state: .inProgress))
        XCTAssertNil(cues.note(started: true, record: record("a"), now: t0), "no destination yet: the save panel may still be open")
        XCTAssertEqual(cues.waitingCount, 1)
        XCTAssertTrue(cues.wants(inserted: false, id: "a", state: .inProgress), "the row waits for its destination")
        let cue = cues.note(started: false, record: record("a", path: "/d/Report.docx"), now: t0.addingTimeInterval(4))
        XCTAssertEqual(cue, DownloadStartCue(serial: 1, id: "a", fileName: "Report.docx"))
        XCTAssertEqual(cues.waitingCount, 0)
        // Its progress and its end cue nothing more.
        XCTAssertFalse(cues.wants(inserted: false, id: "a", state: .inProgress))
        XCTAssertNil(cues.note(started: false, record: record("a", path: "/d/Report.docx", state: .complete), now: t0.addingTimeInterval(5)))
    }

    /// Cancel in the save panel, a failure before the file has a place, or a
    /// row removed: nothing is shown.
    func testACancelledSavePanelCuesNothing() {
        var cues = DownloadStartCues()
        XCTAssertNil(cues.note(started: true, record: record("a"), now: t0))
        XCTAssertNil(cues.note(started: false, record: record("a", state: .cancelled), now: t0))
        XCTAssertEqual(cues.waitingCount, 0)
        XCTAssertNil(cues.note(started: false, record: record("a", path: "/d/a.zip"), now: t0), "a cancelled row never cues later")

        XCTAssertNil(cues.note(started: true, record: record("b"), now: t0))
        XCTAssertNil(cues.note(started: false, record: record("b", state: .interrupted), now: t0))
        XCTAssertNil(cues.note(started: true, record: record("c"), now: t0))
        cues.forget("c")
        XCTAssertEqual(cues.waitingCount, 0)
        XCTAssertNil(cues.note(started: true, record: nil, now: t0), "a row that is already gone")
    }

    /// A small file is in progress and complete in one batch of events: the
    /// row is already complete when the cue is worked out, and it still cues, once.
    func testAFileThatFinishesAtOnceStillCuesOnce() {
        var cues = DownloadStartCues()
        let done = record("a", path: "/d/small.docx", state: .complete)
        XCTAssertEqual(cues.note(started: true, record: done, now: t0)?.fileName, "small.docx")
        XCTAssertFalse(cues.wants(inserted: false, id: "a", state: .complete))
        XCTAssertNil(cues.note(started: false, record: done, now: t0))
    }

    /// The engine replays its history as new rows that are not in progress:
    /// none is looked up and none cues.
    func testRestoredHistoryNeverCues() {
        var cues = DownloadStartCues()
        for state in [DownloadState.complete, .cancelled, .interrupted] {
            XCTAssertFalse(cues.wants(inserted: true, id: "old-\(state)", state: state))
            XCTAssertNil(cues.note(started: false, record: record("old-\(state)", path: "/d/old.zip", state: state), now: t0))
        }
        XCTAssertEqual(cues.waitingCount, 0)
    }

    // MARK: Repeats

    /// The owner clicked one button seven times and got "… ADO 1465.docx",
    /// "(1)" … "(6)". A page that builds its file for each click gives each
    /// copy its own address, so the name tells the repeat.
    func testTheSameFileAgainWithinAFewSecondsIsARepeat() {
        var cues = DownloadStartCues()
        let first = cues.note(started: true, record: record("a", path: "/d/Plan ADO 1465.docx", url: "blob:https://app.test/1"), now: t0)
        XCTAssertEqual(first?.isRepeat, false)
        let second = cues.note(started: true, record: record("b", path: "/d/Plan ADO 1465 (1).docx", url: "blob:https://app.test/2"),
                               now: t0.addingTimeInterval(3))
        XCTAssertEqual(second?.isRepeat, true)
        XCTAssertEqual(second?.serial, 2)
        // The same address is a repeat whatever the name it was saved under.
        let third = cues.note(started: true, record: record("c", path: "/other/renamed.docx", url: "blob:https://app.test/2"),
                              now: t0.addingTimeInterval(5))
        XCTAssertEqual(third?.isRepeat, true)
        // Another file, the same name in another folder, and the same file much later are not.
        XCTAssertEqual(cues.note(started: true, record: record("d", path: "/d/Other.docx"), now: t0.addingTimeInterval(6))?.isRepeat, false)
        XCTAssertEqual(cues.note(started: true, record: record("e", path: "/elsewhere/Plan ADO 1465.docx"), now: t0.addingTimeInterval(6))?.isRepeat, false)
        let late = t0.addingTimeInterval(6 + DownloadStartCues.repeatWindow + 1)
        XCTAssertEqual(cues.note(started: true, record: record("f", path: "/d/Plan ADO 1465 (2).docx"), now: late)?.isRepeat, false)
    }

    func testTheNameWithoutTheCopyNumber() {
        XCTAssertEqual(DownloadStartCues.originalName(of: "Report (2).docx"), "Report.docx")
        XCTAssertEqual(DownloadStartCues.originalName(of: "Report (12)"), "Report")
        XCTAssertEqual(DownloadStartCues.originalName(of: "Report.docx"), "Report.docx")
        XCTAssertEqual(DownloadStartCues.originalName(of: "Budget (draft).xlsx"), "Budget (draft).xlsx", "words in brackets are the name")
        XCTAssertEqual(DownloadStartCues.originalName(of: "Report(2).docx"), "Report(2).docx", "no space: not an engine's copy number")
        XCTAssertEqual(DownloadStartCues.originalName(of: "(1).txt"), "(1).txt")
        XCTAssertEqual(DownloadStartCues.originalName(of: "a ().txt"), "a ().txt")
        XCTAssertEqual(DownloadStartCues.fileKey(forPath: "/d/Report (3).docx"), DownloadStartCues.fileKey(forPath: "/d/Report.docx"))
        XCTAssertNotEqual(DownloadStartCues.fileKey(forPath: "/d/Report.docx"), DownloadStartCues.fileKey(forPath: "/e/Report.docx"))
    }

    func testTheRepeatNoteNamesTheFileAndStaysShort() {
        XCTAssertEqual(DownloadStartCues.repeatNote(fileName: "Plan ADO 1465 (3).docx"), "Another copy of “Plan ADO 1465.docx” is downloading")
        let long = DownloadStartCues.repeatNote(fileName: String(repeating: "A very long name ", count: 6) + ".docx", limit: 36)
        XCTAssertTrue(long.contains("…"))
        XCTAssertTrue(long.hasSuffix(".docx” is downloading"), "the end of the name, with its type, is kept: \(long)")
        XCTAssertLessThanOrEqual(long.count, "Another copy of “” is downloading".count + 36)
    }

    // MARK: The cue's motion

    func testTheIconShowsAboveTheButtonRestsAndDropsIntoIt() {
        typealias Motion = DownloadStartCueMotion
        let start = Motion.pose(elapsed: 0, reduceMotion: false)
        XCTAssertEqual(start.offset, -Motion.rise)
        XCTAssertEqual(start.opacity, 0)
        // It rests where it showed, whole, long enough to be seen.
        XCTAssertGreaterThanOrEqual(Motion.hold, 0.15)
        for t in stride(from: Motion.appear, to: Motion.appear + Motion.hold, by: 0.02) {
            XCTAssertEqual(Motion.pose(elapsed: t, reduceMotion: false), Motion.Pose(offset: -Motion.rise, scale: 1, opacity: 1), "at \(t)")
        }
        // Then down, never back up, shrinking, and gone as it reaches the box.
        var last = Motion.pose(elapsed: Motion.appear + Motion.hold, reduceMotion: false)
        for t in stride(from: Motion.appear + Motion.hold + 0.01, to: Motion.duration, by: 0.01) {
            let pose = Motion.pose(elapsed: t, reduceMotion: false)
            XCTAssertGreaterThanOrEqual(pose.offset, last.offset, "at \(t)")
            XCTAssertLessThanOrEqual(pose.scale, last.scale, "at \(t)")
            XCTAssertLessThanOrEqual(pose.opacity, last.opacity, "at \(t)")
            XCTAssertLessThanOrEqual(pose.offset, 0, "never below the button")
            last = pose
        }
        XCTAssertGreaterThan(last.offset, -Motion.rise * 0.1, "it has all but reached the box")
        XCTAssertEqual(Motion.pose(elapsed: Motion.duration, reduceMotion: false), .gone)
        XCTAssertEqual(Motion.pose(elapsed: 5, reduceMotion: false).opacity, 0)
        XCTAssertEqual(Motion.pose(elapsed: -1, reduceMotion: false), start)
        XCTAssertLessThan(Motion.duration, 0.8, "a cue, not a wait")
    }

    func testUnderReduceMotionTheIconFadesAndDoesNotMove() {
        typealias Motion = DownloadStartCueMotion
        XCTAssertEqual(Motion.duration(reduceMotion: true), Motion.stillDuration)
        XCTAssertEqual(Motion.duration(reduceMotion: false), Motion.duration)
        var seen = false
        for t in stride(from: 0, through: Motion.stillDuration + 0.1, by: 0.01) {
            let pose = Motion.pose(elapsed: t, reduceMotion: true)
            XCTAssertEqual(pose.offset, -Motion.rise, "at \(t)")
            XCTAssertEqual(pose.scale, 1, "at \(t)")
            if pose.opacity == 1 { seen = true }
        }
        XCTAssertTrue(seen, "it is whole for a while")
        XCTAssertEqual(Motion.pose(elapsed: 0, reduceMotion: true).opacity, 0)
        XCTAssertEqual(Motion.pose(elapsed: Motion.stillDuration, reduceMotion: true).opacity, 0)
    }

    // MARK: Progress on the Library button

    func testTheLibraryButtonShowsWhatIsRunning() {
        XCTAssertEqual(LibraryButtonProgress(activeCount: 0, activeFraction: nil), .none)
        XCTAssertEqual(LibraryButtonProgress(activeCount: 0, activeFraction: 0.5), .none, "nothing runs: no ring, whatever the last fraction")
        XCTAssertEqual(LibraryButtonProgress(activeCount: 1, activeFraction: nil), .indeterminate)
        XCTAssertEqual(LibraryButtonProgress(activeCount: 2, activeFraction: 0.4), .fraction(0.4))
        XCTAssertEqual(LibraryButtonProgress(activeCount: 1, activeFraction: 0), .fraction(LibraryButtonProgress.minimumFraction),
                       "a download that has just started shows a little of the ring")
        XCTAssertEqual(LibraryButtonProgress(activeCount: 1, activeFraction: 1.4), .fraction(1))

        XCTAssertNil(LibraryButtonProgress.none.accessibilityValue(activeCount: 0))
        XCTAssertEqual(LibraryButtonProgress.indeterminate.accessibilityValue(activeCount: 1), "1 download in progress")
        XCTAssertEqual(LibraryButtonProgress.fraction(0.404).accessibilityValue(activeCount: 3), "3 downloads in progress, 40 percent")
    }

    // MARK: Settings › Profiles › Download location

    /// Arc's pop-up: the folder, Other…, a line, Ask every time. Darni saves
    /// without asking until Ask every time is chosen, as Arc does.
    func testTheDownloadLocationPopUpHasArcsRows() {
        let saving = DownloadLocationMenu.rows(folderName: "Downloads", asks: false, canAsk: true)
        XCTAssertEqual(saving.map(\.choice), [.folder, .other, .askEveryTime])
        XCTAssertEqual(saving.map(\.title), ["Downloads", "Other…", "Ask every time"])
        XCTAssertEqual(saving.map(\.isChecked), [true, false, false])
        XCTAssertEqual(saving.map(\.startsGroup), [false, false, true], "a line above Ask every time")
        XCTAssertTrue(saving.allSatisfy(\.isEnabled))
        XCTAssertEqual(DownloadLocationMenu.buttonTitle(folderName: "Downloads", asks: false, canAsk: true), "Downloads")

        let asking = DownloadLocationMenu.rows(folderName: "Incoming", asks: true, canAsk: true)
        XCTAssertEqual(asking.map(\.isChecked), [false, false, true])
        XCTAssertEqual(DownloadLocationMenu.buttonTitle(folderName: "Incoming", asks: true, canAsk: true), "Ask every time")

        // An engine that cannot ask: the row is off, and the folder is what is in effect.
        let cannot = DownloadLocationMenu.rows(folderName: "Downloads", asks: true, canAsk: false)
        XCTAssertEqual(cannot.map(\.isEnabled), [true, true, false])
        XCTAssertEqual(cannot.map(\.isChecked), [true, false, false])
        XCTAssertEqual(DownloadLocationMenu.buttonTitle(folderName: "Downloads", asks: true, canAsk: false), "Downloads")
        // What a view draws and says of a row is the model's too: the folder's symbol, and why Ask is off.
        XCTAssertEqual(saving.map(\.systemImage), [DownloadLocationMenu.folderSymbol, nil, nil])
        XCTAssertEqual(saving.map(\.help), [nil, nil, nil])
        XCTAssertEqual(cannot.map(\.help), [nil, nil, DownloadLocationMenu.cannotAskHelp])
        // A volume's root has no name.
        XCTAssertEqual(DownloadLocationMenu.rows(folderName: "", asks: false, canAsk: true)[0].title, DownloadLocationMenu.unnamedFolder)
    }

    // MARK: The quick view's panel

    /// The rows sit on a panel. It is solid under every row that can be
    /// seen, opening and closing: the tabs under it never show through one.
    func testThePanelIsSolidUnderEveryRowThatShows() {
        typealias Quick = DownloadsQuickView
        XCTAssertEqual(Quick.panel(.opening, elapsed: 0), Quick.PanelPose(scale: 0, opacity: 0))
        XCTAssertEqual(Quick.panel(.opening, elapsed: Quick.openDuration), .rest)
        XCTAssertEqual(Quick.panel(.closing, elapsed: 0), .rest)
        XCTAssertEqual(Quick.panel(.closing, elapsed: Quick.closeDuration).opacity, 0)
        for phase in [Quick.Phase.opening, .closing] {
            let duration = phase == .opening ? Quick.openDuration : Quick.closeDuration
            for step in 0 ... 200 {
                let elapsed = duration * Double(step) / 200
                let panel = Quick.panel(phase, elapsed: elapsed)
                for row in 0 ..< RecentDownloads.limit {
                    let pose = Quick.pose(phase, fromBottom: row, elapsed: elapsed)
                    XCTAssertGreaterThanOrEqual(panel.opacity + 1e-9, pose.opacity, "\(phase) at \(elapsed): row \(row) shows more than its panel")
                }
            }
        }
        // Opening, it grows with the rows' spacing and never past its size.
        var last = 0.0
        for step in 0 ... 50 {
            let scale = Quick.panel(.opening, elapsed: Quick.openDuration * Double(step) / 50).scale
            XCTAssertGreaterThanOrEqual(scale, last)
            XCTAssertLessThanOrEqual(scale, 1)
            last = scale
        }
    }
}
