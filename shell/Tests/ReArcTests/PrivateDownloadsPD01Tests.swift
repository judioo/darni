import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security PD-01 (2026-12-14, on the review of 9f451c7ac..f423c202a): a
/// private window's download dropped its icon into the browser windows'
/// Library button and counted in their ring. Older than that change, it was
/// also a row of the one list every window shares: in a browser window's
/// tray, quick view and Library, and in `Downloads.json` with its name and
/// address. Now it is its private session's alone, and never saved.
@MainActor
final class PrivateDownloadsPD01Tests: XCTestCase {
    private final class Backend: DownloadBackend {
        var actions: [(DownloadAction, String)] = []
        var cleared: [[String]] = []
        func perform(_ action: DownloadAction, id: String) -> Bool {
            actions.append((action, id))
            return action != .remove
        }
        func directoryChanged(_ directory: URL) {}
        func removeFinished(_ ids: [String]) { cleared.append(ids) }
    }

    private let session = UUID()
    private let other = UUID()

    private func event(_ kind: DownloadEvent.Kind, _ guid: String, path: String = "", received: Int64 = 10,
                       state: DownloadState = .inProgress) -> DownloadEvent {
        DownloadEvent(kind: kind, guid: guid, url: "https://private.test/\(guid)", targetPath: path, receivedBytes: received, totalBytes: 100,
                      state: state)
    }

    private func privateOrigin(_ session: UUID?) -> DownloadOrigin {
        DownloadOrigin(page: TidyDownloads.Origin(), isPrivate: true, privateSession: session)
    }

    /// A download as its engine reports it: where it started first, then its events.
    private func start(_ id: String, in session: UUID?, on controller: DownloadsController, path: String, state: DownloadState = .inProgress,
                       source: DownloadSource = .chromium) {
        controller.noteOrigin(privateOrigin(session), for: id)
        controller.apply(event(.created, id), source: source)
        controller.apply(event(state == .complete ? .completed : .updated, id, path: path, state: state), source: source)
    }

    // MARK: Nothing of it in a browser window

    /// The cue, the ring, the lists and the file a browser window reads have
    /// nothing of a private window's download; its own session has all of it.
    func testAPrivateWindowsDownloadIsInNothingABrowserWindowShows() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pd-01-\(UUID().uuidString)/Downloads.json")
        let controller = DownloadsController(fileURL: file)
        start("secret", in: session, on: controller, path: "/d/Secret plan.docx")

        // The start cue and the ring (the report), and the tray button's pulse.
        XCTAssertNil(controller.startCue, "a private download dropped its icon into the browser windows' Library button")
        XCTAssertEqual(controller.startCount, 0)
        XCTAssertEqual(controller.activeCount, 0, "a private download counted in the browser windows' ring")
        XCTAssertNil(controller.activeFraction)
        XCTAssertEqual(LibraryButtonProgress(activeCount: controller.activeCount, activeFraction: controller.activeFraction), .none)
        // The lists: the tray, the quick view, the Library and its search.
        XCTAssertTrue(controller.records.isEmpty, "a private download is a row of the shared list")
        XCTAssertTrue(controller.recent.isEmpty)
        XCTAssertTrue(controller.matching("").isEmpty)
        XCTAssertTrue(controller.matching("secret").isEmpty)
        XCTAssertEqual(controller.historyCount, 0)
        XCTAssertTrue(DownloadsTrayView.records(of: controller, privateSession: nil).isEmpty)

        // Its own session has it: the row, the cue, the ring.
        let own = controller.privateDownloads.list(in: session)
        XCTAssertEqual(own.records.map(\.fileName), ["Secret plan.docx"])
        XCTAssertEqual(own.summary.active, 1)
        XCTAssertEqual(controller.privateDownloads.startCues[session]?.fileName, "Secret plan.docx")
        XCTAssertEqual(DownloadsTrayView.records(of: controller, privateSession: session).map(\.id), ["secret"])
        // Another private window's session has none of it.
        XCTAssertTrue(controller.privateDownloads.list(in: other).records.isEmpty)
        XCTAssertNil(controller.privateDownloads.startCues[other])
        XCTAssertTrue(DownloadsTrayView.records(of: controller, privateSession: other).isEmpty)

        // Finished, it is still in no shared list, and the quick view's rows (finished files) have none of it.
        controller.apply(event(.completed, "secret", path: "/d/Secret plan.docx", received: 100, state: .complete), source: .chromium)
        XCTAssertTrue(controller.records.isEmpty)
        XCTAssertTrue(controller.recent.isEmpty)
        XCTAssertFalse(controller.hasFinished, "Clear in a browser window has nothing of it to clear")

        // Nothing of it is written to disk.
        controller.save()
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains("Secret"), "the private download's name is in Downloads.json")
        XCTAssertFalse(saved.contains("private.test"), "the private download's address is in Downloads.json")
        XCTAssertTrue(DownloadsController(fileURL: file).records.isEmpty)
    }

    /// One of each at once: each window's ring and cue is for its own.
    func testEachWindowsRingAndCueAreForItsOwnDownloads() {
        let controller = DownloadsController(fileURL: nil)
        controller.apply(event(.created, "open", path: "/d/Report.pdf", received: 40), source: .chromium)
        start("secret", in: session, on: controller, path: "/d/Secret.docx")
        start("else", in: other, on: controller, path: "/d/Else.zip")
        controller.apply(event(.updated, "secret", path: "/d/Secret.docx", received: 90), source: .chromium)

        XCTAssertEqual(controller.activeCount, 1)
        XCTAssertEqual(controller.activeFraction ?? 0, 0.4, accuracy: 1e-9, "the browser windows' ring is their one download's share")
        XCTAssertEqual(controller.startCue?.id, "open")
        XCTAssertEqual(controller.records.map(\.id), ["open"])
        XCTAssertEqual(controller.privateDownloads.list(in: session).summary.activeFraction ?? 0, 0.9, accuracy: 1e-9)
        XCTAssertEqual(controller.privateDownloads.list(in: other).summary.activeFraction ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(controller.privateDownloads.startCues[session]?.id, "secret")
        XCTAssertEqual(controller.privateDownloads.startCues[other]?.id, "else")
    }

    /// A batch with both kinds, and events that waited for a later turn: each goes to its own list.
    func testABatchOfBothKindsIsSplitAndWaitingEventsToo() {
        var now: TimeInterval = 0
        let controller = DownloadsController(fileURL: nil, turnBudget: 0.004, clock: { now })
        controller.noteOrigin(privateOrigin(session), for: "secret")
        controller.apply([event(.created, "open", path: "/d/a.zip"), event(.created, "secret", path: "/d/s.zip"),
                          event(.completed, "open", path: "/d/a.zip", state: .complete)], source: .chromium)
        XCTAssertEqual(controller.records.map(\.id), ["open"])
        XCTAssertEqual(controller.records.first?.state, .complete)
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.map(\.id), ["secret"])
        now = 1 // the turn's budget is spent: what comes now waits
        controller.apply(event(.completed, "secret", path: "/d/s.zip", state: .complete), source: .chromium)
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.first?.state, .inProgress)
        controller.flushPending()
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.first?.state, .complete)
        XCTAssertEqual(controller.records.map(\.id), ["open"])
    }

    /// An off-the-record page that is no private window's (a Peek's), and a
    /// page whose session its engine cannot tell: the shared list, as before.
    func testAnOffTheRecordPageOfNoPrivateWindowDownloadsAsBefore() {
        let controller = DownloadsController(fileURL: nil)
        controller.isPrivateWindowSession = { $0 == self.session }
        start("peek", in: other, on: controller, path: "/d/peek.zip")
        start("unknown", in: nil, on: controller, path: "/d/unknown.zip")
        start("secret", in: session, on: controller, path: "/d/secret.zip")
        XCTAssertEqual(Set(controller.records.map(\.id)), ["peek", "unknown"])
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.map(\.id), ["secret"])
        XCTAssertTrue(controller.privateDownloads.list(in: other).records.isEmpty)
        // A download that already has a shared row is never moved.
        controller.apply(event(.created, "early", path: "/d/early.zip"), source: .chromium)
        controller.noteOrigin(privateOrigin(session), for: "early")
        controller.apply(event(.updated, "early", path: "/d/early.zip", received: 50), source: .chromium)
        XCTAssertTrue(controller.records.contains { $0.id == "early" && $0.receivedBytes == 50 })
    }

    // MARK: Its own window can act on it

    func testThePrivateWindowsTrayActsOnItsRows() {
        let controller = DownloadsController(fileURL: nil)
        let backend = Backend()
        controller.chromium = backend
        controller.pasteboard = NSPasteboard.withUniqueName()
        start("secret", in: session, on: controller, path: "/d/Secret.docx")
        start("done", in: session, on: controller, path: "/d/Done.zip", state: .complete)
        controller.apply(event(.created, "open", path: "/d/open.zip", state: .complete), source: .chromium)

        XCTAssertEqual(controller.record(withID: "secret")?.fileName, "Secret.docx")
        controller.perform(.pause, on: "secret")
        XCTAssertEqual(backend.actions.last?.0, .pause)
        XCTAssertEqual(backend.actions.last?.1, "secret")
        controller.perform(.copyLink, on: ["secret"])
        XCTAssertEqual(controller.pasteboard.string(forType: .string), "https://private.test/secret")

        // Clear in the private window: its finished rows, and none of the browser windows'.
        controller.clearFinished(inPrivateSession: session)
        XCTAssertEqual(backend.cleared.last, ["done"])
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.map(\.id), ["secret"])
        XCTAssertEqual(controller.records.map(\.id), ["open"])
        // Clear in a browser window leaves the private window's rows.
        controller.clearFinished()
        XCTAssertTrue(controller.records.isEmpty)
        XCTAssertEqual(controller.privateDownloads.list(in: session).records.map(\.id), ["secret"])

        // Remove from List: the engine did not take it (the fake refuses), so the row goes at once.
        controller.perform(.remove, on: "secret")
        XCTAssertTrue(controller.privateDownloads.list(in: session).records.isEmpty)
        // The engine's late word of it makes no shared row.
        controller.apply(event(.cancelled, "secret", path: "/d/Secret.docx", state: .cancelled), source: .chromium)
        XCTAssertTrue(controller.records.isEmpty, "a late event of a private download made a row in the shared list")
    }

    /// A warned download waits for Keep or Discard in its own window: the
    /// private window's button has the dot, a browser window's has not.
    func testAWarnedPrivateDownloadWaitsInItsOwnWindow() {
        let controller = DownloadsController(fileURL: nil)
        start("secret", in: session, on: controller, path: "/d/tool.dmg")
        controller.updateWarning(DownloadWarning(dangerType: 1, insecureStatus: 0, isDangerous: true, isInsecure: false), for: "secret")
        XCTAssertTrue(controller.hasDangerous(inPrivateSession: session))
        XCTAssertFalse(controller.hasDangerous(inPrivateSession: other))
        XCTAssertFalse(controller.hasDangerous, "a browser window's tray button asks about a private window's download")
        let record = controller.privateDownloads.list(in: session).records[0]
        XCTAssertTrue(controller.needsDecision(record))
        XCTAssertTrue(controller.canKeep(record))
        // Finished or gone, the warning goes with it.
        controller.apply(event(.cancelled, "secret", path: "/d/tool.dmg", state: .cancelled), source: .chromium)
        XCTAssertFalse(controller.hasDangerous(inPrivateSession: session))
        XCTAssertNil(controller.warnings["secret"])
    }

    // MARK: The session ends

    /// The private session's last window closed: what still runs is
    /// cancelled, the rows are forgotten, and the engines' late events make
    /// no row anywhere.
    func testClosingTheSessionCancelsWhatRunsAndForgetsItsRows() {
        let controller = DownloadsController(fileURL: nil)
        let backend = Backend()
        controller.chromium = backend
        start("running", in: session, on: controller, path: "/d/big.zip")
        start("done", in: session, on: controller, path: "/d/done.zip", state: .complete)
        start("else", in: other, on: controller, path: "/d/else.zip")

        controller.endPrivateSession(session)
        XCTAssertEqual(backend.actions.filter { $0.0 == .cancel }.map(\.1), ["running"], "only what still runs is cancelled")
        XCTAssertEqual(Set(backend.actions.filter { $0.0 == .remove }.map(\.1)), ["running", "done"], "the engine forgets each row too")
        XCTAssertTrue(controller.privateDownloads.list(in: session).records.isEmpty)
        XCTAssertNil(controller.privateDownloads.startCues[session])
        XCTAssertNil(controller.record(withID: "running"))
        XCTAssertEqual(controller.privateDownloads.list(in: other).records.map(\.id), ["else"], "another private session keeps its own")

        controller.apply([event(.cancelled, "running", path: "/d/big.zip", state: .cancelled), event(.removed, "done")], source: .chromium)
        XCTAssertTrue(controller.records.isEmpty, "the ended session's events made rows in the shared list")
        XCTAssertTrue(controller.privateDownloads.list(in: session).records.isEmpty)
        XCTAssertNil(controller.startCue)
    }

    /// The model knows a private window's session from an off-the-record page
    /// of no window, and ends the session's downloads with its last window.
    func testTheModelTiesASessionsDownloadsToItsWindows() {
        let model = Build1164TestSupport.makeModel()
        let window = model.openPrivateWindow()
        XCTAssertTrue(model.downloads.isPrivateWindowSession(window.session))
        XCTAssertFalse(model.downloads.isPrivateWindowSession(UUID()), "a Peek's page is off the record too, and no private window's")

        start("secret", in: window.session, on: model.downloads, path: "/d/Secret.docx")
        XCTAssertTrue(model.downloads.records.isEmpty)
        XCTAssertEqual(model.downloads.privateDownloads.list(in: window.session).records.map(\.id), ["secret"])
        XCTAssertNil(model.toast)

        // A second window of the session keeps the session's downloads when the first closes.
        let popup = model.openPrivateWindow(session: window.session, parentProfileID: window.parentProfileID, opening: .popup)
        model.privateWindowClosed(window.id)
        XCTAssertEqual(model.downloads.privateDownloads.list(in: window.session).records.map(\.id), ["secret"])
        model.privateWindowClosed(popup.id)
        XCTAssertTrue(model.downloads.privateDownloads.list(in: window.session).records.isEmpty, "the session's rows outlived its last window")
        XCTAssertTrue(model.downloads.privateDownloads.hasEnded(window.session))
        XCTAssertTrue(model.downloads.records.isEmpty)
    }

    /// A repeat in a private window gets no toast and is not named aloud, as before.
    func testAPrivateRepeatIsStillNotNamed() {
        final class Heard { var texts: [String] = [] }
        let heard = Heard()
        let before = DownloadStartAnnouncer.announce
        DownloadStartAnnouncer.announce = { heard.texts.append($0) }
        defer { DownloadStartAnnouncer.announce = before }
        let model = Build1164TestSupport.makeModel()
        let window = model.openPrivateWindow()
        start("a", in: window.session, on: model.downloads, path: "/d/Secret.docx")
        start("b", in: window.session, on: model.downloads, path: "/d/Secret (1).docx")
        XCTAssertEqual(model.downloads.privateDownloads.startCues[window.session]?.isRepeat, true)
        XCTAssertNil(model.toast)
        XCTAssertEqual(heard.texts, ["Download started", "Download started"])
    }

    // MARK: What the windows draw and say

    /// A browser window's tray and Library button, and a private window's
    /// bar and tray, read as VoiceOver reads them.
    func testOnlyThePrivateWindowShowsAndSaysItsDownload() {
        let controller = DownloadsController(fileURL: nil)
        func texts<V: View>(_ view: V, height: CGFloat = 200) -> [String] {
            Build1164TestSupport.accessibilityTexts(of: view.frame(width: 340), size: NSSize(width: 340, height: height))
        }
        func bar(_ session: UUID) -> [String] { texts(PrivateDownloadsBar(downloads: controller, session: session), height: 80) }

        // No download yet: the private window's button is not there to press or to read.
        XCTAssertFalse(bar(session).contains("Downloads"))
        XCTAssertFalse(PrivateDownloadsBar.showsButton(rows: 0, trayOpen: false))
        XCTAssertTrue(PrivateDownloadsBar.showsButton(rows: 1, trayOpen: false))
        XCTAssertTrue(PrivateDownloadsBar.showsButton(rows: 0, trayOpen: true), "it stays while its tray is open, though the rows were cleared")

        start("secret", in: session, on: controller, path: "/d/Secret plan.docx")

        // A browser window: nothing in its tray, and no progress on its Library button.
        let tray = texts(DownloadsTrayView(downloads: controller), height: 300)
        XCTAssertFalse(tray.contains { $0.contains("Secret") }, "a browser window's tray lists the private download: \(tray)")
        XCTAssertTrue(tray.contains("No downloads yet"))
        let library = texts(DownloadsLibraryButton(downloads: controller, action: {}).accessibilityLabel("Library"), height: 80)
        XCTAssertFalse(library.contains { $0.contains("in progress") }, "a browser window's Library button counts the private download: \(library)")

        // Its own private window: the button with its progress, and the tray with the row and what becomes of it.
        let own = bar(session)
        XCTAssertTrue(own.contains("Downloads"), "\(own)")
        XCTAssertTrue(own.contains("1 download in progress, 10 percent"), "\(own)")
        let ownTray = texts(DownloadsTrayView(downloads: controller, privateSession: session), height: 300)
        XCTAssertTrue(ownTray.contains { $0.contains("Secret plan.docx") }, "\(ownTray)")
        XCTAssertTrue(ownTray.contains(DownloadsTrayView.privateNote), "\(ownTray)")
        // Another private window: neither.
        XCTAssertFalse(bar(other).contains("Downloads"))
        let otherTray = texts(DownloadsTrayView(downloads: controller, privateSession: other), height: 300)
        XCTAssertFalse(otherTray.contains { $0.contains("Secret") }, "\(otherTray)")
        XCTAssertTrue(otherTray.contains(DownloadsTrayView.privateEmptyText))
    }

    /// The ring is drawn round the private window's button while its own
    /// download runs, and not round a browser window's Library button.
    func testTheRingIsDrawnInThePrivateWindowOnly() throws {
        let controller = DownloadsController(fileURL: nil)
        start("secret", in: session, on: controller, path: "/d/big.zip")
        let size = NSSize(width: 80, height: 80)
        func top<V: View>(_ view: V, chipLeading: CGFloat) throws -> NSColor {
            let rep = try DownloadsOwner1208Tests.render(view.background(Color.white), size: size, dark: false)
            // Just right of the top centre of the 30 pt chip, on the ring's line.
            return try XCTUnwrap(DownloadsOwner1208Tests.color(rep, at: NSPoint(x: chipLeading + LibraryButton.chipSize / 2 + 1.5,
                                                                                 y: 40 - LibraryButton.chipSize / 2 + 1)))
        }
        func sum(_ color: NSColor) -> CGFloat { color.redComponent + color.greenComponent + color.blueComponent }
        let browser = try top(DownloadsLibraryButton(downloads: controller, action: {}).frame(width: 80, height: 80), chipLeading: 25)
        XCTAssertGreaterThan(sum(browser), 2.9, "a ring round a browser window's Library button for a private download")
        // The bar's button starts 12 pt in; the bar is centred in the 80 pt height at its own 38 pt.
        let own = try top(PrivateDownloadsBar(downloads: controller, session: session).frame(width: 80, height: 80), chipLeading: 12)
        XCTAssertLessThan(sum(own), 2.8, "no ring round the private window's own button while its download runs")
        let stranger = try top(PrivateDownloadsBar(downloads: controller, session: other).frame(width: 80, height: 80), chipLeading: 12)
        XCTAssertGreaterThan(sum(stranger), 2.9, "another private window draws the ring")
    }
}
