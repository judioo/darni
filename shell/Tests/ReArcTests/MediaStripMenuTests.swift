import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The media strip's menu as a Darni menu (`MediaStripMenu`): its rows and
/// their order for each state of the media, what each row does, that the
/// strip, the live video card and the mini sidebar's icons open it (a
/// right-click, VoiceOver's Show Menu), and that none of them has a stock
/// menu left. Nothing is ever on screen (`DarniMenuTesting`).
@MainActor
final class MediaStripMenuTests: XCTestCase {

    private func info(playing: Bool = true, muted: Bool = false, previous: Bool = false, next: Bool = false,
                      moves: [VideoLeaveMode] = [], id: SidebarModel.Tab.ID = UUID(), session: Bool = true) -> MediaStripInfo {
        MediaStripInfo(id: id, title: "Video", site: "video.test", location: "Main", favicon: nil, faviconToken: "",
                       isPlaying: playing, canPlayPause: session, isMuted: muted, canPreviousTrack: previous, canNextTrack: next,
                       videoMoves: moves)
    }

    private func titles(_ info: MediaStripInfo) -> [String] {
        DarniMenuTesting.titles(MediaStripMenu.items(for: info, model: VideoFixture(.controlsOnly).model))
    }

    // MARK: The rows and their order

    func testPlayingAndPausedSoundAlone() {
        XCTAssertEqual(titles(info(playing: true)), ["Back to Tab", "Pause", "Mute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: false)), ["Back to Tab", "Play", "Mute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: true, muted: true)), ["Back to Tab", "Pause", "Unmute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: false, muted: true)), ["Back to Tab", "Play", "Unmute", "—", "Close Mini Player"])
    }

    /// Sound with no media session (Web Audio): nothing to play or pause, so no such row.
    func testSoundWithNoSessionHasNoPlayOrPauseRow() {
        XCTAssertEqual(titles(info(playing: false, session: false)), ["Back to Tab", "Mute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: false, muted: true, session: false)), ["Back to Tab", "Unmute", "—", "Close Mini Player"])
    }

    func testTheMiniSidebarsIconSaysWhatAClickDoes() {
        XCTAssertEqual(info(playing: true).miniBadge, "speaker.wave.2.fill")
        XCTAssertEqual(info(playing: true).miniClickHelp, "Click to pause")
        XCTAssertEqual(info(playing: true, muted: true).miniBadge, "speaker.slash.fill")
        XCTAssertEqual(info(playing: false).miniBadge, "pause.fill")
        XCTAssertEqual(info(playing: false).miniClickHelp, "Click to play")
        // Sound alone: the click mutes, and the badge is never the pause that nothing can undo.
        XCTAssertEqual(info(playing: false, session: false).miniBadge, "speaker.wave.2.fill")
        XCTAssertEqual(info(playing: false, session: false).miniClickHelp, "Click to mute")
        XCTAssertEqual(info(playing: false, muted: true, session: false).miniBadge, "speaker.slash.fill")
        XCTAssertEqual(info(playing: false, muted: true, session: false).miniClickHelp, "Click to unmute")
    }

    func testTheTrackRowsAreThereOnlyWhenThePageOffersThem() {
        XCTAssertEqual(titles(info(previous: true, next: true)),
                       ["Back to Tab", "Pause", "Previous Track", "Next Track", "Mute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(previous: true)), ["Back to Tab", "Pause", "Previous Track", "Mute", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: false, next: true)), ["Back to Tab", "Play", "Next Track", "Mute", "—", "Close Mini Player"])
    }

    func testTheVideoMovesAreAGroupOfTheirOwnInTheSettingsOrder() {
        XCTAssertEqual(titles(info(moves: [.pictureInPicture])),
                       ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(moves: [.pictureInPicture, .sidebar])),
                       ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "Show in Sidebar", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(moves: [.pictureInPicture, .controlsOnly])),
                       ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "Hide Video", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(moves: [.sidebar, .controlsOnly])),
                       ["Back to Tab", "Pause", "Mute", "—", "Show in Sidebar", "Hide Video", "—", "Close Mini Player"])
        XCTAssertEqual(titles(info(playing: false, muted: true, previous: true, next: true, moves: [.controlsOnly])),
                       ["Back to Tab", "Play", "Previous Track", "Next Track", "Unmute", "—", "Hide Video", "—", "Close Mini Player"])
    }

    /// The menu leaves out what cannot apply; nothing in it is ever off, checked or marked.
    func testEveryRowCanBeChosen() {
        let model = VideoFixture(.controlsOnly).model
        for moves in [[VideoLeaveMode](), [.pictureInPicture, .sidebar], [.controlsOnly]] {
            let items = MediaStripMenu.items(for: info(previous: true, next: true, moves: moves), model: model)
            for item in items where !item.isSeparator {
                XCTAssertTrue(item.isEnabled, item.title)
                XCTAssertFalse(item.isChecked, item.title)
                XCTAssertNil(item.systemImage, item.title)
            }
        }
    }

    /// The model's own strips, through its own `mediaStripInfo`, in each place a video can be.
    func testTheRowsFollowTheModelsMediaState() throws {
        // Controls only, on an engine with sidebar video: both places to show it.
        var f = VideoFixture(.controlsOnly, sidebarVideo: true)
        f.leave()
        XCTAssertEqual(titles(try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))),
                       ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "Show in Sidebar", "—", "Close Mini Player"])
        // In the engine's own Picture in Picture window: it can be hidden.
        f = VideoFixture(.pictureInPicture)
        f.leave()
        f.enterReported(live: false)
        XCTAssertEqual(titles(try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))),
                       ["Back to Tab", "Pause", "Mute", "—", "Hide Video", "—", "Close Mini Player"])
        // In the sidebar, paused, with a next track.
        f = VideoFixture(.sidebar, sidebarVideo: true)
        f.leave()
        let video = try XCTUnwrap(f.enterReported(live: true))
        video.isPlaying = false
        video.canSkipTracks = (false, true)
        XCTAssertEqual(titles(try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))),
                       ["Back to Tab", "Play", "Next Track", "Mute", "—", "Pop Out", "Hide Video", "—", "Close Mini Player"])
        // Muted by the person.
        f.model.toggleMute(f.video.id)
        XCTAssertEqual(titles(try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id)))[3], "Unmute")
    }

    // MARK: What each row does

    func testEachRowRunsItsCommand() throws {
        let f = VideoFixture(.sidebar, sidebarVideo: true)
        f.leave()
        let video = try XCTUnwrap(f.enterReported(live: true))
        video.canSkipTracks = (true, true)
        func pick(_ title: String) throws {
            let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
            try DarniMenuTesting.item(title, in: MediaStripMenu.items(for: info, model: f.model)).action()
        }
        try pick("Pause")
        XCTAssertEqual(video.actions, [.togglePlayPause])
        try pick("Previous Track")
        try pick("Next Track")
        XCTAssertEqual(video.actions, [.togglePlayPause, .previousTrack, .nextTrack])
        try pick("Mute")
        XCTAssertTrue(f.model.isUserMuted(f.video.id))
        try pick("Unmute")
        XCTAssertFalse(f.model.isUserMuted(f.video.id))
        try pick("Hide Video")
        XCTAssertEqual(f.model.livePlacements[f.video.id], .minimized)
        try pick("Show in Sidebar")
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)
        try pick("Pop Out")
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel)
        try pick("Back to Tab")
        XCTAssertEqual(f.model.store.selectedTabID, f.video.id)
        XCTAssertEqual(video.actions.last, .backToTab)
    }

    func testCloseMiniPlayerClosesTheStrip() throws {
        let f = VideoFixture(.controlsOnly)
        f.leave()
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
        try DarniMenuTesting.item("Close Mini Player", in: MediaStripMenu.items(for: info, model: f.model)).action()
        XCTAssertEqual(f.model.mediaStrips(in: nil), [])
    }

    // MARK: The strip, the card and the mini sidebar's icon open it

    /// A fixture whose video stays as the test set it while the run loop
    /// turns. The model made an engine of its own for the selected tab before
    /// the fixture gave it a `VideoEngine`, and that first engine's report (no
    /// media) is still on the main queue: it lands here, before the video
    /// plays, and not over the video's state once a view is drawn.
    private func settledFixture(_ mode: VideoLeaveMode = .controlsOnly, sidebarVideo: Bool = false) -> VideoFixture {
        let f = VideoFixture(mode, sidebarVideo: sidebarVideo, plays: false)
        TestWait.forMainQueue(turns: 2)
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        return f
    }

    /// The video is off screen, with its strip.
    private func stripFixture() -> VideoFixture {
        let f = settledFixture()
        f.leave()
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])
        return f
    }

    func testARightClickOnTheStripOpensItsDarniMenuAndTheKeysWorkIt() throws {
        let f = stripFixture()
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
        let host = DarniMenuTesting.mount(MediaStripCard(model: f.model, info: info, isExpanded: true, isAlone: true).frame(width: 240),
                                          size: NSSize(width: 240, height: 90), test: self)
        let areas = DarniMenuTesting.menuHosts(in: host)
        XCTAssertEqual(areas.count, 1, "one menu area over the strip")
        let window = try XCTUnwrap(host.window)
        areas[0].rightMouseDown(with: DarniMenuTesting.click(.rightMouseDown, at: NSPoint(x: 100, y: 40), in: window))
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(menu.label, "Menu for Video")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "—", "Close Mini Player"])
        XCTAssertNil(menu.highlighted)
        // ↑ from no highlight is the last row; Return chooses it.
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.up, in: panel))
        XCTAssertEqual(menu.highlighted, 6)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip is there until the choice")
        panel.sendEvent(T.key(T.returnKey, "\r", in: panel))
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [], "Close Mini Player ran")
    }

    func testVoiceOverKeepsTheStripsLabelAndOpensItsMenu() throws {
        let f = stripFixture()
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
        let host = DarniMenuTesting.mount(MediaStripCard(model: f.model, info: info, isExpanded: true, isAlone: true).frame(width: 240),
                                          size: NSSize(width: 240, height: 90), test: self)
        let card = try XCTUnwrap(AccessibilityTree.element(labelled: "Media controls for Video, in \(info.location)", in: host, maxDepth: 24),
                                 "the strip keeps its label")
        for label in ["Go to Video", "Pause", "Mute", "Close Mini Player"] {
            XCTAssertNotNil(AccessibilityTree.element(labelled: label, in: host, maxDepth: 24), "the strip's own \"\(label)\" button")
        }
        XCTAssertTrue((card.accessibilityPerformShowMenu?() as Bool?) ?? false, "the strip takes Show Menu")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "—", "Close Mini Player"])
        XCTAssertEqual(menu.highlighted, 0, "VoiceOver's menu starts on its first row")
    }

    func testTheLiveVideoCardHasTheSameMenuOverThePictureToo() throws {
        let f = settledFixture(.sidebar, sidebarVideo: true)
        f.leave()
        f.enterReported(live: true)
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
        let host = DarniMenuTesting.mount(LivePlayerCard(model: f.model, info: info).frame(width: 240),
                                          size: NSSize(width: 240, height: 260), test: self)
        let areas = DarniMenuTesting.menuHosts(in: host)
        XCTAssertEqual(areas.count, 1)
        let area = areas[0]
        XCTAssertGreaterThan(area.frame.height, 150, "the area covers the picture and the strip row")
        XCTAssertEqual(area.frame.width, 240, accuracy: 1)
        let window = try XCTUnwrap(host.window)
        area.rightMouseDown(with: DarniMenuTesting.click(.rightMouseDown, at: NSPoint(x: 120, y: 200), in: window))
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items),
                       ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "Hide Video", "—", "Close Mini Player"])
        DarniMenuPresenter.shared.close()
        let card = try XCTUnwrap(AccessibilityTree.element(labelled: "Video from Video", in: host, maxDepth: 24), "the card keeps its label")
        XCTAssertTrue((card.accessibilityPerformShowMenu?() as Bool?) ?? false)
        DarniMenuTesting.settle(host)
        XCTAssertEqual(DarniMenuPresenter.shared.state?.label, "Menu for Video")
    }

    func testTheMiniSidebarsIconsOpenDarniMenus() throws {
        let f = settledFixture()
        let meet = f.model.store.addTab(kind: .today, title: "Meet", url: URL(string: "https://meet.test")!)
        f.model.captureStateByTab[meet.id] = MediaCaptureState(isCapturingVideo: true, isCapturingAudio: true)
        f.leave()
        XCTAssertEqual(f.model.callCards(in: nil), [meet.id])
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])
        let host = DarniMenuTesting.mount(MiniMediaColumn(model: f.model).frame(width: 60), size: NSSize(width: 60, height: 120), test: self)
        let areas = DarniMenuTesting.menuHosts(in: host)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip is still there once the column is drawn")
        XCTAssertEqual(areas.count, 2, "the call's icon and the strip's")
        var menus: [String: [String]] = [:]
        for area in areas {
            area.openFromKeyboard()
            let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
            menus[menu.label] = DarniMenuTesting.titles(menu.items)
        }
        XCTAssertEqual(menus["Menu for Video"], ["Back to Tab", "Pause", "Mute", "—", "Pop Out", "—", "Close Mini Player"])
        XCTAssertEqual(menus["Menu for Meet"]?.first, "Back to Tab")
        XCTAssertEqual(menus["Menu for Meet"]?.count, f.model.callEndAction(for: meet.id) == nil ? 1 : 2)
    }

    // MARK: No stock menu is left

    func testTheRuleReadsStockMenusAndNotDarnis() {
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: "enum MediaStripMenu {\n    .darniMenu(label) { items }\n    DarniPopUpButton(label: x)"), [])
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: "        .contextMenu { Button(\"x\") {} }").count, 1)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: "        Menu {\n            Picker(label, selection: $selection) {").count, 2)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: "Menu(\"Move to Folder\") {").count, 1)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: "let menu = NSMenu()").count, 1)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: ".darniContextMenu { NSMenu.darniContextMenu() }").count, 2)
    }

    func testTheMediaStripAndTheLiveVideoCardHaveNoStockMenu() throws {
        for path in ["ReArc/Sidebar/MediaControlsStackView.swift", "ReArc/Sidebar/LivePlayerView.swift"] {
            let text = try DarniMenuTesting.code(path)
            XCTAssertEqual(DarniMenuTesting.stockMenus(in: text), [], path)
            XCTAssertTrue(text.contains(".darniMenu(MediaStripMenu.label(for: info))"), "\(path) opens the strip's Darni menu")
        }
        // The mini sidebar's media column and its icon, up to the next view in the file.
        let mini = try DarniMenuTesting.code("ReArc/Sidebar/MiniSidebarViews.swift")
        let start = try XCTUnwrap(mini.range(of: "struct MiniMediaColumn"))
        let end = try XCTUnwrap(mini.range(of: "struct MiniBottomBar"))
        let column = String(mini[start.lowerBound ..< end.lowerBound])
        XCTAssertTrue(column.contains("struct MiniMediaTile"), "the icon is in the part read")
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: column), [], "the mini sidebar's media icons")
        XCTAssertTrue(column.contains(".darniMenu(menuLabel, items: menu)"))
    }

    /// The old SwiftUI menu's rows are gone from the whole shell: one list of rows, `MediaStripMenu`.
    func testTheStockMenusRowsAreGoneFromTheShell() throws {
        var mentions: [String] = []
        var scanned = 0
        let files = try XCTUnwrap(FileManager.default.enumerator(at: DarniMenuTesting.sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            scanned += 1
            if try String(contentsOf: file, encoding: .utf8).contains("MediaStripMenuItems") { mentions.append(file.lastPathComponent) }
        }
        XCTAssertGreaterThan(scanned, 300, "the reader found the shell's sources")
        XCTAssertEqual(mentions, [])
    }

    /// The component itself draws its rows: no stock menu, pop-up or popover inside it.
    func testTheDarniMenuIsBuiltOnNoStockMenu() throws {
        let folder = DarniMenuTesting.sources.appendingPathComponent("ReArc/DarniMenu")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThanOrEqual(files.count, 3)
        for file in files {
            let text = try DarniMenuTesting.code("ReArc/DarniMenu/\(file.lastPathComponent)")
                // The one mention: the view answers AppKit's request for a stock menu with none.
                .replacingOccurrences(of: "override func menu(for event: NSEvent) -> NSMenu? { nil }", with: "")
            XCTAssertEqual(DarniMenuTesting.stockMenus(in: text), [], file.lastPathComponent)
            for word in ["NSPopover", ".popover("] { XCTAssertFalse(text.contains(word), "\(file.lastPathComponent) has \(word)") }
        }
    }

    // MARK: The look

    func testTheStripsMenuIsDrawnInLightAndDark() throws {
        let model = VideoFixture(.controlsOnly).model
        let cases: [(String, MediaStripInfo, Int?)] = [
            ("playing-with-video-moves", info(previous: true, next: true, moves: [.pictureInPicture, .sidebar]), 1),
            ("paused-sound-alone", info(playing: false, muted: true), nil),
            ("in-the-sidebar", info(moves: [.pictureInPicture, .controlsOnly]), 5),
        ]
        for (name, info, highlighted) in cases {
            for dark in [false, true] {
                let menu = DarniMenuState(label: MediaStripMenu.label(for: info), items: MediaStripMenu.items(for: info, model: model),
                                          highlighted: highlighted)
                let rep = try DarniMenuTesting.picture(of: menu, dark: dark)
                try DarniMenuTesting.keep(rep, "media-strip-\(name)-\(dark ? "dark" : "light")")
                XCTAssertGreaterThan(rep.size.height, CGFloat(menu.items.filter { !$0.isSeparator }.count) * DarniMenuMetrics.rowHeight)
            }
        }
    }
}
