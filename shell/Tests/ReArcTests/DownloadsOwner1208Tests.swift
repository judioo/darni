import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Owner report 2026-12-08 (docs/bugs/DOWNLOADS-NO-INDICATOR-2026-12-08.md),
/// on Darni 2026.1208.2501: a click on a download showed no sign that it
/// started (the file was clicked seven times and saved seven times), no save
/// panel came up and the setting for one could not be found, and the list
/// over the Library button was drawn straight on the sidebar's tabs.
///
/// Everything here is laid out and drawn off screen, in windows that are
/// never ordered in.
@MainActor
final class DownloadsOwner1208Tests: XCTestCase {
    private final class Backend: DownloadBackend {
        var asks: [Bool] = []
        var directories: [URL] = []
        func perform(_ action: DownloadAction, id: String) -> Bool { false }
        func directoryChanged(_ directory: URL) { directories.append(directory) }
        func askWhereToSaveChanged(_ ask: Bool) { asks.append(ask) }
    }

    private func event(_ kind: DownloadEvent.Kind, _ guid: String, path: String = "", url: String? = nil,
                       state: DownloadState = .inProgress) -> DownloadEvent {
        DownloadEvent(kind: kind, guid: guid, url: url ?? "https://files.test/\(guid)", targetPath: path, receivedBytes: 10, totalBytes: 100,
                      state: state)
    }

    // MARK: The start cue

    /// The controller cues a download once, when it has a place to be saved,
    /// and tells whoever listens with the page it came from.
    func testADownloadCuesOnceWhenItHasItsDestination() {
        let controller = DownloadsController(fileURL: nil)
        var started: [(DownloadStartCue, DownloadOrigin?)] = []
        controller.onStarted = { started.append(($0, $1)) }
        let origin = DownloadOrigin(page: TidyDownloads.Origin(pageTitle: "Plan", pageHost: "app.test"), isPrivate: false)

        // The engine's first word of a download has no destination (Ask every time: the panel is open).
        controller.noteOrigin(origin, for: "a")
        controller.apply(event(.created, "a"), source: .chromium)
        XCTAssertEqual(controller.startCount, 1, "the tray button's pulse counts the start as before")
        XCTAssertNil(controller.startCue, "nothing drops into the Library button while the save panel is open")
        XCTAssertTrue(started.isEmpty)

        // Save: the destination arrives.
        controller.apply(event(.updated, "a", path: "/d/Plan ADO 1465.docx"), source: .chromium)
        XCTAssertEqual(controller.startCue, DownloadStartCue(serial: 1, id: "a", fileName: "Plan ADO 1465.docx"))
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.1, origin)

        // Progress and the end cue nothing more.
        controller.apply(event(.updated, "a", path: "/d/Plan ADO 1465.docx"), source: .chromium)
        controller.apply(event(.completed, "a", path: "/d/Plan ADO 1465.docx", state: .complete), source: .chromium)
        XCTAssertEqual(controller.startCue?.serial, 1)
        XCTAssertEqual(started.count, 1)
    }

    /// The owner's case: a small .docx is created and complete in the same
    /// turn. The tray button is on screen only while a download runs, so it
    /// showed nothing; the cue does not depend on how long the download ran.
    func testAFileThatFinishesInTheSameBatchStillCues() {
        let controller = DownloadsController(fileURL: nil)
        controller.apply([event(.created, "a"), event(.completed, "a", path: "/d/small.docx", state: .complete)], source: .chromium)
        XCTAssertEqual(controller.activeCount, 0, "it is over before the bar is drawn again: the tray button never showed")
        XCTAssertEqual(controller.startCue?.fileName, "small.docx")
        XCTAssertEqual(controller.startCue?.serial, 1)
    }

    func testACancelledSavePanelAndRestoredHistoryCueNothing() {
        let controller = DownloadsController(fileURL: nil)
        var started = 0
        controller.onStarted = { _, _ in started += 1 }
        controller.apply(event(.created, "a"), source: .chromium)
        controller.apply(event(.cancelled, "a", state: .cancelled), source: .chromium)
        controller.apply(event(.created, "b"), source: .chromium)
        controller.apply(event(.removed, "b"), source: .chromium)
        // The engine's history, replayed at the session's first download.
        controller.apply((0 ..< 40).map { event(.created, "old-\($0)", path: "/d/old-\($0).zip", state: .complete) }, source: .chromium)
        XCTAssertNil(controller.startCue)
        XCTAssertEqual(started, 0)
    }

    /// With a turn budget, events wait for later turns: the cue comes when they are applied.
    func testTheCueComesWithEventsThatWaitedForALaterTurn() {
        var now: TimeInterval = 0
        let controller = DownloadsController(fileURL: nil, turnBudget: 0.004, clock: { now })
        controller.apply(event(.created, "first", path: "/d/first.zip"), source: .chromium)
        now = 1 // the turn's budget is spent
        controller.apply(event(.created, "late", path: "/d/late.zip"), source: .chromium)
        XCTAssertEqual(controller.startCue?.id, "first")
        controller.flushPending()
        XCTAssertEqual(controller.startCue?.id, "late")
        XCTAssertEqual(controller.startCue?.serial, 2)
    }

    /// The Library button's layer takes each cue and says when its icon has
    /// reached the box (the box then pops). Hosted off screen; the wait is
    /// the cue's own length.
    func testTheLibraryButtonsLayerTakesEachCueAndLands() throws {
        // The layer's cue is read in a view's body, as in the bars, so that the view follows the controller.
        struct Host: View {
            let controller: DownloadsController
            let landed: () -> Void
            var body: some View {
                DownloadsLibraryButton(downloads: controller, action: {})
                    .overlay { DownloadStartCueLayer(cue: controller.startCue, landed: landed) }
                    .frame(width: 120, height: 160, alignment: .bottom)
            }
        }
        let controller = DownloadsController(fileURL: nil)
        var landed = 0
        let view = Host(controller: controller) { landed += 1 }
        try Self.hosted(view, size: NSSize(width: 120, height: 160), dark: false) { _, _ in
            controller.apply(event(.created, "old", path: "/d/old.zip", state: .complete), source: .chromium)
            controller.apply(event(.created, "a", path: "/d/a.docx"), source: .chromium)
            let deadline = Date().addingTimeInterval(5)
            while landed == 0, Date() < deadline { Self.spin(0.05) }
            XCTAssertEqual(landed, 1, "the cue's icon never reached the box")
            // The restored row dropped nothing of its own, before or after.
            Self.spin(DownloadStartCueMotion.stillDuration + 0.3)
            XCTAssertEqual(landed, 1, "one download, one icon")
        }
    }

    /// The icon as it is drawn at a moment of the cue: above the button while
    /// it rests, nothing once it has dropped in.
    func testTheCuesIconIsDrawnAboveTheButtonAndGoneAtTheEnd() throws {
        typealias Motion = DownloadStartCueMotion
        func frame(at elapsed: TimeInterval) -> some View {
            // The layer's place: a point at the button's centre, 20 pt above the bottom edge.
            Color.clear.frame(width: 0, height: 0)
                .overlay {
                    DownloadFileIcon(fileName: "Plan.docx", path: "", size: CGFloat(Motion.iconSize))
                        .modifier(DownloadStartCuePose(elapsed: elapsed, reduceMotion: false))
                }
                .padding(.bottom, 20)
                .frame(width: 120, height: 160, alignment: .bottom)
                .background(Color.red)
        }
        // Anything that is not the red backdrop (a document's icon is mostly a white page).
        func inked(_ rep: NSBitmapImageRep, around y: CGFloat) -> Bool {
            guard let backdrop = Self.color(rep, at: NSPoint(x: 3, y: 3)) else { return false }
            for dy in stride(from: -8.0, through: 8, by: 2) {
                for dx in stride(from: -8.0, through: 8, by: 2) {
                    guard let color = Self.color(rep, at: NSPoint(x: 60 + dx, y: y + dy)) else { continue }
                    if abs(color.redComponent - backdrop.redComponent) > 0.1 || abs(color.greenComponent - backdrop.greenComponent) > 0.1
                        || abs(color.blueComponent - backdrop.blueComponent) > 0.1 { return true }
                }
            }
            return false
        }
        let size = NSSize(width: 120, height: 160)
        let resting = try Self.render(frame(at: Motion.appear + Motion.hold / 2), size: size, dark: false)
        let centre = 160 - 20 - CGFloat(Motion.rise)
        XCTAssertTrue(inked(resting, around: centre), "the file's icon is drawn \(Motion.rise) pt above the button while it rests")
        XCTAssertFalse(inked(resting, around: 160 - 20), "nothing is on the button itself yet")
        let over = try Self.render(frame(at: Motion.duration), size: size, dark: false)
        XCTAssertFalse(inked(over, around: centre), "the icon has left where it rested")
        XCTAssertFalse(inked(over, around: 160 - 20), "and is gone once it is in the box")
    }

    // MARK: A repeat, and what VoiceOver hears

    private func listen() -> (heard: () -> [String], restore: () -> Void) {
        final class Heard { var texts: [String] = [] }
        let heard = Heard()
        let before = DownloadStartAnnouncer.announce
        DownloadStartAnnouncer.announce = { heard.texts.append($0) }
        return ({ heard.texts }, { DownloadStartAnnouncer.announce = before })
    }

    /// The same file started again within a few seconds: Darni says so, in
    /// its own toast. A first download is only spoken to VoiceOver.
    func testTheSameFileAgainGetsANote() {
        let (heard, restore) = listen()
        defer { restore() }
        let model = Build1164TestSupport.makeModel()
        let page = DownloadOrigin(page: TidyDownloads.Origin(pageTitle: "Plan", pageHost: "app.test"), isPrivate: false)
        model.downloads.noteOrigin(page, for: "a")
        model.downloads.apply(event(.created, "a", path: "/d/Plan ADO 1465.docx", url: "blob:https://app.test/1"), source: .chromium)
        XCTAssertNil(model.toast, "a first download has the cue, and no toast")
        XCTAssertEqual(heard(), ["Downloading Plan ADO 1465.docx"])

        model.downloads.noteOrigin(page, for: "b")
        model.downloads.apply(event(.created, "b", path: "/d/Plan ADO 1465 (1).docx", url: "blob:https://app.test/2"), source: .chromium)
        XCTAssertEqual(model.toast?.message, "Another copy of “Plan ADO 1465.docx” is downloading")
        XCTAssertEqual(model.downloads.startCue?.isRepeat, true)
        XCTAssertEqual(model.downloads.startCue?.serial, 2, "the repeat still has its own cue")
    }

    /// A private window's file is never named on screen or aloud; nor is one
    /// whose page is not known.
    func testAPrivateWindowsDownloadIsNotNamed() {
        let (heard, restore) = listen()
        defer { restore() }
        let model = Build1164TestSupport.makeModel()
        let hidden = DownloadOrigin(page: TidyDownloads.Origin(), isPrivate: true)
        for id in ["a", "b"] {
            model.downloads.noteOrigin(hidden, for: id)
            model.downloads.apply(event(.created, id, path: "/d/Secret.docx", url: "https://private.test/secret"), source: .chromium)
        }
        XCTAssertEqual(model.downloads.startCue?.isRepeat, true)
        XCTAssertNil(model.toast)
        XCTAssertEqual(heard(), ["Download started", "Download started"])
        XCTAssertNil(BrowserViewModel.downloadStartNote(for: DownloadStartCue(serial: 3, id: "c", fileName: "x.zip", isRepeat: true), origin: nil))
        XCTAssertNotNil(BrowserViewModel.downloadStartNote(for: DownloadStartCue(serial: 3, id: "c", fileName: "x.zip", isRepeat: true),
                                                           origin: DownloadOrigin(page: TidyDownloads.Origin(), isPrivate: false)))
    }

    // MARK: Progress on the Library button

    func testTheRingsPieceGoesRoundPastTheTop() {
        XCTAssertEqual(LibraryChipArc.segments(start: 0, length: 0.4), [0 ... 0.4])
        XCTAssertEqual(LibraryChipArc.segments(start: 0, length: 0), [])
        XCTAssertEqual(LibraryChipArc.segments(start: 0.3, length: 1.5), [0 ... 1])
        let wrapped = LibraryChipArc.segments(start: 0.9, length: 0.25)
        XCTAssertEqual(wrapped.count, 2)
        XCTAssertEqual(wrapped[0].lowerBound, 0.9, accuracy: 1e-9)
        XCTAssertEqual(wrapped[0].upperBound, 1, accuracy: 1e-9)
        XCTAssertEqual(wrapped[1].lowerBound, 0, accuracy: 1e-9)
        XCTAssertEqual(wrapped[1].upperBound, 0.15, accuracy: 1e-9)
        XCTAssertEqual(LibraryChipArc.segments(start: 3.5, length: 0.25).first?.lowerBound ?? 0, 0.5, accuracy: 1e-9, "whole turns are the same place")
        // Progress starts at 12 o'clock and stays inside the chip.
        let side = LibraryButton.chipSize
        let outline = LibraryChipOutline().path(in: CGRect(x: 0, y: 0, width: side, height: side))
        let start = try? XCTUnwrap(outline.trimmedPath(from: 0, to: 0.001).currentPoint)
        XCTAssertEqual(start?.x ?? 0, side / 2, accuracy: 0.5)
        XCTAssertEqual(start?.y ?? 0, LibraryProgressRing.lineWidth / 2, accuracy: 0.5)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: side, height: side).contains(outline.boundingRect))
    }

    /// The bar's Library button, drawn with nothing running and with a
    /// download half done: the ring is on the chip's top edge only while one runs.
    func testARingIsDrawnRoundTheLibraryButtonWhileADownloadRuns() throws {
        let controller = DownloadsController(fileURL: nil)
        let size = NSSize(width: 80, height: 80)
        func top() throws -> NSColor {
            let view = DownloadsLibraryButton(downloads: controller, action: {})
                .frame(width: 80, height: 80)
                .background(Color.white)
            let rep = try Self.render(view, size: size, dark: false)
            // The chip is 30 pt, centred: its top edge is 15 pt above the middle, and the ring's line is 2 pt in from it.
            return try XCTUnwrap(Self.color(rep, at: NSPoint(x: 41.5, y: 40 - LibraryButton.chipSize / 2 + 1)))
        }
        let idle = try top()
        XCTAssertGreaterThan(idle.redComponent + idle.greenComponent + idle.blueComponent, 2.9, "no ring while nothing runs")
        controller.apply(event(.created, "a", path: "/d/big.zip"), source: .chromium)
        XCTAssertEqual(controller.activeCount, 1)
        let running = try top()
        XCTAssertLessThan(running.redComponent + running.greenComponent + running.blueComponent, 2.8, "the ring is drawn while a download runs")
        controller.apply(event(.completed, "a", path: "/d/big.zip", state: .complete), source: .chromium)
        let done = try top()
        XCTAssertGreaterThan(done.redComponent + done.greenComponent + done.blueComponent, 2.9, "the ring goes when the download ends")
    }

    func testVoiceOverHearsTheProgressOnTheLibraryButton() {
        let controller = DownloadsController(fileURL: nil)
        func texts() -> [String] {
            Build1164TestSupport.accessibilityTexts(of: DownloadsLibraryButton(downloads: controller, action: {})
                .accessibilityLabel("Library").frame(width: 80, height: 80), size: NSSize(width: 80, height: 80))
        }
        XCTAssertFalse(texts().contains { $0.contains("in progress") })
        controller.apply(event(.created, "a", path: "/d/big.zip"), source: .chromium)
        XCTAssertTrue(texts().contains("1 download in progress, 10 percent"), "\(texts())")
    }

    // MARK: The downloads list is solid

    /// The list over the Library button, drawn over black, white and red in
    /// light and dark: between its rows the panel's own colour is drawn,
    /// whatever is under it. Before, the rows sat straight on the sidebar and
    /// the tab titles under them showed between and through the names.
    func testTheDownloadsListIsDrawnOnASolidPanel() throws {
        let controller = DownloadsController(fileURL: nil)
        controller.apply((0 ..< 3).map { event(.created, "f\($0)", path: "/tmp/rearc-tests/owner-1208/File \($0).docx", state: .complete) },
                         source: .chromium)
        let records = controller.recent
        XCTAssertEqual(records.count, 3)
        let size = NSSize(width: 240, height: 320)
        let rows = CGFloat(DownloadsQuickView.rowPitch) * 3
        let panelTop = size.height - RecentDownloadsStack.panelLift - rows - 2 * RecentDownloadsStack.panelPadding
        for dark in [false, true] {
            let fill = try XCTUnwrap(NSColor(DarniMenuSurface.fill(dark: dark)).usingColorSpace(.sRGB))
            for (name, backdrop) in [("black", Color.black), ("white", .white), ("red", .red)] {
                let view = RecentDownloadsStack(records: records, downloads: controller)
                    .frame(width: size.width, height: size.height, alignment: .bottom)
                    .background(backdrop)
                let rep = try Self.render(view, size: size, dark: dark)
                // Inside the panel, clear of every icon and word: its leading margin beside each row, and between two rows' text.
                var points = (0 ..< 3).map { NSPoint(x: RecentDownloadsStack.panelInset + 3, y: panelTop + 4 + CGFloat($0) * 56 + 28) }
                points.append(NSPoint(x: size.width - RecentDownloadsStack.panelInset - 2.5, y: panelTop + 4 + 56))
                for point in points {
                    let sampled = try XCTUnwrap(Self.color(rep, at: point), "\(name) \(dark) \(point)")
                    XCTAssertEqual(sampled.alphaComponent, 1, accuracy: 0.001, "\(name) \(dark) \(point)")
                    XCTAssertEqual(sampled.redComponent, fill.redComponent, accuracy: 0.03, "\(name), dark \(dark), at \(point): the backdrop shows through")
                    XCTAssertEqual(sampled.greenComponent, fill.greenComponent, accuracy: 0.03, "\(name), dark \(dark), at \(point)")
                    XCTAssertEqual(sampled.blueComponent, fill.blueComponent, accuracy: 0.03, "\(name), dark \(dark), at \(point)")
                }
                // Well above the panel and its shadow the backdrop is untouched: the panel is as tall as its rows.
                let above = try XCTUnwrap(Self.color(rep, at: NSPoint(x: 120, y: 40)))
                if name == "red" {
                    XCTAssertGreaterThan(above.redComponent, 0.8)
                    XCTAssertLessThan(above.greenComponent, 0.4)
                }
            }
        }
        XCTAssertTrue(RecentDownloadsStack.panelInset >= 4, "the panel stands clear of the sidebar's edges, as Darni's menus do of a window's")
    }

    // MARK: Settings › Profiles › Download location

    /// The pop-up's choices reach the controller, the engine and the file:
    /// the folder saves without asking, Ask every time asks, Other… picks a
    /// folder with Darni's chooser and saves there without asking.
    func testTheDownloadLocationChoicesSetTheFolderAndWhetherToAsk() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("owner-1208-\(UUID().uuidString)/Downloads.json")
        let controller = DownloadsController(fileURL: file)
        let backend = Backend()
        controller.chromium = backend
        XCTAssertFalse(controller.askWhereToSave, "Darni saves to the folder without asking until told otherwise, as Arc does")

        controller.chooseLocation(.askEveryTime)
        XCTAssertTrue(controller.askWhereToSave)
        XCTAssertEqual(backend.asks.last, true, "the engine is told to ask")

        // Other…, cancelled: nothing changes.
        var offered: [URL] = []
        controller.pickDirectory = { offered.append($0); return nil }
        let before = controller.directory
        controller.chooseLocation(.other)
        XCTAssertEqual(offered, [before], "the chooser opens on the folder in use")
        XCTAssertEqual(controller.directory, before)
        XCTAssertTrue(controller.askWhereToSave, "a cancelled chooser leaves Ask every time on")

        // Other…, a folder chosen: it is the folder, and no more asking.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owner-1208-incoming", isDirectory: true)
        controller.pickDirectory = { _ in folder }
        controller.chooseLocation(.other)
        XCTAssertEqual(controller.directory, folder.standardizedFileURL)
        XCTAssertFalse(controller.askWhereToSave)
        XCTAssertEqual(backend.asks.last, false)
        XCTAssertEqual(backend.directories.last, folder.standardizedFileURL)

        controller.chooseLocation(.askEveryTime)
        controller.chooseLocation(.folder)
        XCTAssertFalse(controller.askWhereToSave, "the folder's own row stops the asking")

        // It is kept.
        controller.chooseLocation(.askEveryTime)
        controller.save()
        let reloaded = DownloadsController(fileURL: file)
        XCTAssertTrue(reloaded.askWhereToSave)
        XCTAssertEqual(reloaded.directory.path, folder.standardizedFileURL.path)

        // An engine that cannot show a save panel for a download: the choice does nothing.
        let old = DownloadsController(fileURL: nil)
        old.canAskWhereToSave = false
        old.chooseLocation(.askEveryTime)
        XCTAssertFalse(old.askWhereToSave)
    }

    /// The row's menu is Darni's own (`DarniMenuItem`s under a Darni
    /// button), with Arc's rows; choosing one sends that choice.
    func testTheDownloadLocationRowOpensADarniMenuOfArcsRows() throws {
        var chosen: [DownloadLocationChoice] = []
        let items = DownloadLocationRowContent.items(folderName: "Downloads", asks: true, canAsk: true) { chosen.append($0) }
        XCTAssertEqual(items.map { $0.isSeparator ? "—" : $0.title }, ["Downloads", "Other…", "—", "Ask every time"])
        XCTAssertEqual(items.filter { !$0.isSeparator }.map(\.isChecked), [false, false, true])
        items.filter { !$0.isSeparator }.forEach { $0.action() }
        XCTAssertEqual(chosen, [.folder, .other, .askEveryTime])
        let cannot = DownloadLocationRowContent.items(folderName: "Downloads", asks: false, canAsk: false) { _ in }
        XCTAssertEqual(cannot.last?.isEnabled, false)
        XCTAssertNotNil(cannot.last?.help, "VoiceOver hears why the row is off")

        // The row, read as VoiceOver reads it: a pop-up named Download location whose value is the choice in effect.
        let controller = DownloadsController(fileURL: nil)
        func texts() -> [String] {
            Build1164TestSupport.accessibilityTexts(of: SettingsGroup { DownloadLocationRow(downloads: controller) }.frame(width: 341),
                                                    size: NSSize(width: 341, height: 120))
        }
        XCTAssertTrue(texts().contains(DownloadLocationText.folderName(controller.directory)), "\(texts())")
        controller.chooseLocation(.askEveryTime)
        XCTAssertTrue(texts().contains(DownloadLocationMenu.askTitle), "\(texts())")
        XCTAssertFalse(texts().contains { $0.hasPrefix("/") }, "the folder is named, not located")
    }

    // MARK: Off-screen drawing

    static func spin(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    static func hosted<V: View>(_ view: V, size: NSSize, dark: Bool, _ body: (NSHostingView<V>, NSWindow) throws -> Void) throws {
        _ = NSApplication.shared
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        for _ in 0 ..< 2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        try body(host, window)
    }

    static func render<V: View>(_ view: V, size: NSSize, dark: Bool) throws -> NSBitmapImageRep {
        var rep: NSBitmapImageRep?
        try hosted(view, size: size, dark: dark) { host, _ in
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            rep = bitmap
        }
        return try XCTUnwrap(rep)
    }

    /// The colour at a point of the view, from its top-left corner.
    static func color(_ rep: NSBitmapImageRep, at point: NSPoint) -> NSColor? {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
    }
}
