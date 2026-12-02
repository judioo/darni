import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security PRE-video-leave-modes-tab-118.md §3 and §5: what holds for a
/// page's video that Darni draws outside the page. The floating panel names
/// the page's host on a line of its own, outside the picture; the picture is
/// cut to its host view; the panel never activates Darni or takes the
/// keyboard; and the player ends with its tab, its page's crash, or the
/// page's move to another site. No window here is ever put on screen.
@MainActor
final class LiveVideoHostingRulesTests: XCTestCase {

    private func window(_ content: some View, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return window
    }

    /// A fixture whose video plays in a shell view at `placement`.
    private func hosted(_ mode: VideoLeaveMode) -> (VideoFixture, FakeLiveVideo) {
        let f = VideoFixture(mode, sidebarVideo: true)
        f.leave()
        let video = f.enterReported(live: true)!
        return (f, video)
    }

    // MARK: The source line

    func testThePanelShowsThePagesHostOnALineOutsideThePicture() throws {
        let (f, video) = hosted(.pictureInPicture)
        XCTAssertEqual(f.model.videoSourceLabel(for: f.video.id).text, "video.test")
        let size = LiveVideoPanelLayout.size(width: 320, aspect: 16.0 / 9.0)
        XCTAssertEqual(size, NSSize(width: 320, height: 180 + LiveVideoPanelLayout.sourceLineHeight))
        let window = window(LiveVideoPanelContent(model: f.model, tabID: f.video.id, video: video, onDrag: { _ in }), size: size)
        let content = try XCTUnwrap(window.contentView)
        XCTAssertNotNil(video.view.window, "the panel hosts the engine's view")
        // The picture's view in the window: the top 180 points, and nothing of it in the line's 22.
        let picture = video.view.convert(video.view.bounds, to: nil)
        let line = NSRect(x: 0, y: 0, width: size.width, height: LiveVideoPanelLayout.sourceLineHeight)
        XCTAssertEqual(picture, NSRect(x: 0, y: LiveVideoPanelLayout.sourceLineHeight, width: 320, height: 180))
        XCTAssertTrue(picture.intersection(line).isEmpty, "the line is Darni's own: no part of the picture lies over it")
        // And whatever the engine draws past its view is cut by the host around it.
        let host = try XCTUnwrap(video.view.superview as? LiveVideoContainerView)
        XCTAssertEqual(host.layer?.masksToBounds, true)
        XCTAssertTrue(host.convert(host.bounds, to: nil).intersection(line).isEmpty)
        _ = content
    }

    func testTheLineIsThePagesCommittedHostNotItsTitleOrItsSession() {
        let (f, _) = hosted(.pictureInPicture)
        f.engine.pageTitle = "accounts.google.com — Sign in"
        f.model.store.updateTab(f.video.id, title: "accounts.google.com — Sign in", url: f.video.url)
        f.model.mediaStateByTab[f.video.id]?.title = "bank.example"
        XCTAssertEqual(f.model.videoSourceLabel(for: f.video.id).text, "video.test")
        // The page the engine shows is what counts, should the sidebar's record lag behind it.
        f.engine.currentURL = URL(string: "https://video.test/next")
        XCTAssertEqual(f.model.videoSourceLabel(for: f.video.id).text, "video.test")
    }

    func testAContainersVideoKeepsItsContainersName() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let mail = store.addSpace(name: "Mail")
        let container = try XCTUnwrap(store.createContainer(forSpace: mail.id))
        XCTAssertTrue(store.isContainer(container.id))
        let tab = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test/watch")!, in: mail.id)
        let plain = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test/watch")!, in: store.spaces[0].id)
        let model = VideoFixture.makeModel(store)
        XCTAssertEqual(model.videoSourceLabel(for: tab.id), VideoSourceLabel(url: tab.url, context: .container("Mail")))
        XCTAssertEqual(model.videoSourceLabel(for: tab.id).text, "Mail · video.test", "in the panel and in the sidebar card alike")
        XCTAssertEqual(model.videoSourceLabel(for: plain.id).text, "video.test", "the profile's own tabs have no session to name")
    }

    func testTheSidebarCardCarriesTheSameLine() throws {
        let (f, video) = hosted(.sidebar)
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.video.id))
        let card = LivePlayerCard(model: f.model, info: info).frame(width: 220)
        let window = window(card, size: NSSize(width: 220, height: 400))
        XCTAssertNotNil(video.view.window, "the card hosts the engine's view")
        let host = try XCTUnwrap(video.view.superview as? LiveVideoContainerView)
        XCTAssertEqual(host.layer?.masksToBounds, true)
        // The card is the picture, then Darni's 18 pt line, then the 33 pt strip row: the picture's host is the first only.
        let picture = CGFloat(LiveVideoLayout.videoHeight(sidebarWidth: Double(f.model.sidebarWidth), naturalSize: (320, 180)))
        XCTAssertEqual(host.bounds.height, picture, accuracy: 0.5)
        XCTAssertEqual(NSHostingView(rootView: card).fittingSize.height, picture + 18 + MediaStripMetrics.height, accuracy: 0.5,
                       "the line and the controls lie outside the picture's host")
        _ = window
    }

    func testThePrivatePanelHasItsLineOutsideThePictureToo() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = VideoFixture.makeModel(store)
        let engine = VideoEngine(url: URL(string: "https://secret.test/watch")!)
        let video = FakeLiveVideo()
        engine.liveVideo = video
        let privateWindow = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, engine: engine)
        model.privateWindows[privateWindow.id] = privateWindow
        let size = LiveVideoPanelLayout.size(width: 320, aspect: 16.0 / 9.0)
        let window = window(PrivateLiveVideoPanelContent(model: model, window: privateWindow, tab: privateWindow.selectedTab,
                                                         video: video, onDrag: { _ in }), size: size)
        XCTAssertEqual(video.view.convert(video.view.bounds, to: nil), NSRect(x: 0, y: LiveVideoPanelLayout.sourceLineHeight, width: 320, height: 180))
        XCTAssertEqual((video.view.superview as? LiveVideoContainerView)?.layer?.masksToBounds, true)
        _ = window
    }

    // MARK: Clipping

    func testTheHostViewCutsWhateverTheEngineDrawsPastIt() throws {
        let host = LiveVideoContainerView(owner: .sidebar)
        XCTAssertEqual(host.layer?.masksToBounds, true, "from the start")
        XCTAssertTrue(host.clipsToBounds)

        // The engine's view as tab/118 makes it: the picture is inside the host.
        let fixed = EngineLayerView(flipped: false)
        _ = try fixed.presentRemoteLayer()
        let good = window(LiveVideoHostView(video: FakeLiveVideo(view: fixed), owner: .sidebar).frame(width: 320, height: 180),
                          size: NSSize(width: 400, height: 300))
        XCTAssertEqual((fixed.superview as? LiveVideoContainerView)?.layer?.masksToBounds, true, "in a window too")
        XCTAssertEqual(LiveVideoPresentation.pictureFrame(in: fixed), fixed.bounds)
        XCTAssertEqual(LiveVideoPresentation.containment(of: fixed), .clippedInsideHost)

        // The engine's view as it shipped (flipped): the picture lies below the host, where the host cuts it.
        let shipped = EngineLayerView(flipped: true)
        _ = try shipped.presentRemoteLayer()
        let bad = window(LiveVideoHostView(video: FakeLiveVideo(view: shipped), owner: .panel).frame(width: 320, height: 180),
                         size: NSSize(width: 400, height: 300))
        XCTAssertEqual(LiveVideoPresentation.pictureFrame(in: shipped), CGRect(x: 0, y: 180, width: 320, height: 180))
        guard case .outsideHost(let picture, let bounds) = LiveVideoPresentation.containment(of: shipped) else {
            return XCTFail("\(LiveVideoPresentation.containment(of: shipped))")
        }
        XCTAssertFalse(bounds.intersects(picture.insetBy(dx: 1, dy: 1)), "wholly outside: \(picture) against \(bounds)")
        _ = (good, bad)
    }

    func testAHostThatDoesNotCutIsReported() throws {
        let view = EngineLayerView(flipped: false)
        _ = try view.presentRemoteLayer()
        XCTAssertEqual(LiveVideoPresentation.containment(of: view), .noHost)
        let loose = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        loose.wantsLayer = true
        loose.layer?.masksToBounds = false
        loose.addSubview(view)
        XCTAssertEqual(LiveVideoPresentation.containment(of: view), .hostDoesNotClip)
        let bare = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let host = LiveVideoContainerView(owner: .panel)
        host.addSubview(bare)
        XCTAssertEqual(LiveVideoPresentation.containment(of: bare), .noRemoteLayer)
    }

    // MARK: No activation, no keyboard

    func testThePanelNeverBecomesKeyOrMainAndDoesNotActivateDarni() {
        let active = NSApp?.isActive
        let panel = LiveVideoPanelController.makePanel()
        XCTAssertTrue(panel is LiveVideoPanel)
        XCTAssertFalse(panel.canBecomeKey, "it cannot take the keyboard")
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "a click on it does not activate Darni")
        XCTAssertTrue(panel.isFloatingPanel)
        XCTAssertFalse(panel.hidesOnDeactivate, "it stays while the person is in another app")
        XCTAssertFalse(panel.isVisible, "made, not shown")
        // Asked to take the keyboard anyway, it does not.
        panel.makeKey()
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertEqual(NSApp?.isActive, active)
    }

    func testResizingKeepsThePictureOverTheLine() {
        let sizer = LiveVideoPanelSizer()
        sizer.aspect = 4.0 / 3.0
        let panel = LiveVideoPanelController.makePanel()
        XCTAssertEqual(sizer.windowWillResize(panel, to: NSSize(width: 400, height: 999)),
                       NSSize(width: 400, height: 300 + LiveVideoPanelLayout.sourceLineHeight))
        XCTAssertEqual(sizer.windowWillResize(panel, to: NSSize(width: 50, height: 10)).width, LiveVideoPanelLayout.minimumWidth,
                       "never too small for the line")
    }

    // MARK: The player ends with its page

    func testThePlayerGoesWhenItsTabCloses() {
        for mode in [VideoLeaveMode.pictureInPicture, .sidebar] {
            let (f, _) = hosted(mode)
            XCTAssertTrue(f.model.resolveLivePanelTarget() != nil || f.model.sidebarLiveVideoTabID(in: nil) != nil)
            f.model.closeTab(f.video.id)
            XCTAssertNil(f.model.resolveLivePanelTarget(), "\(mode)")
            XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(mode)")
            XCTAssertNil(f.model.livePlacements[f.video.id], "\(mode)")
        }
    }

    func testThePlayerGoesWhenItsPageCrashes() {
        for mode in [VideoLeaveMode.pictureInPicture, .sidebar] {
            let (f, _) = hosted(mode)
            f.engine.isCrashed = true
            XCTAssertNil(f.model.effectiveLivePlacement(for: f.video.id), "\(mode)")
            XCTAssertNil(f.model.resolveLivePanelTarget(), "\(mode): no panel for a page that is gone")
            XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(mode): no card either")
            XCTAssertNotEqual(f.model.videoPlace(of: f.video.id), .sidebar, "\(mode): the strip offers no card that is not there")
            // The engine reports the crash's end of the session: back to the strip alone.
            f.engine.liveVideo = nil
            f.model.mediaStateByTab[f.video.id] = WebMediaState(isPaused: true)
            XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
            XCTAssertNil(f.model.livePlacements[f.video.id])
        }
    }

    func testThePlayerGoesWhenItsPageMovesToAnotherOrigin() {
        for mode in [VideoLeaveMode.pictureInPicture, .sidebar] {
            let (f, video) = hosted(mode)
            XCTAssertEqual(f.model.videoOrigins[f.video.id], "https://video.test")

            // Another page of the same site (the next video): the player stays.
            f.model.handleTabNavigationCommit(tabID: f.video.id, url: URL(string: "https://video.test/watch?v=2")!, title: "Next")
            XCTAssertNotNil(f.model.livePlacements[f.video.id], "\(mode): same origin")
            XCTAssertEqual(video.actions, [])

            // Another site: closed at once, without waiting for the engine, and not brought back while the old session lingers.
            f.model.handleTabNavigationCommit(tabID: f.video.id, url: URL(string: "https://elsewhere.test/")!, title: "Elsewhere")
            XCTAssertEqual(video.actions, [.close], "\(mode): the session was ended")
            XCTAssertNil(f.model.livePlacements[f.video.id], "\(mode)")
            XCTAssertNil(f.model.resolveLivePanelTarget(), "\(mode)")
            XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(mode)")
            XCTAssertFalse(f.model.autoPiPEnteredTabIDs.contains(f.video.id))
            f.model.mediaStateByTab[f.video.id]?.title = "still reported"
            XCTAssertNil(f.model.livePlacements[f.video.id], "\(mode): the engine's late report does not put it back")
            XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture, "what the engine still says, with no player of Darni's")

            // The engine reports the session over; a later video of the new page starts clean.
            f.engine.liveVideo = nil
            f.model.mediaStateByTab[f.video.id] = WebMediaState(isPaused: true)
            XCTAssertTrue(f.model.revokedLiveVideos.isEmpty)
            XCTAssertNil(f.model.videoOrigins[f.video.id])
        }
    }

    func testTheEnginesOwnWindowClosesOnAnotherOriginToo() {
        let f = VideoFixture(.pictureInPicture)
        f.leave()
        f.enterReported(live: false)
        f.model.handleTabNavigationCommit(tabID: f.video.id, url: URL(string: "http://video.test/")!, title: nil)
        XCTAssertEqual(f.engine.pipRequests, [true, false], "http is another origin than https")
    }

    // MARK: The override key (§5)

    /// A shipped build hosts live video only on an engine that names the fix. Nothing in the
    /// app, its bundle or its scripts turns `ReArcHostsLiveVideo` on: only a person's own
    /// `defaults write` does.
    func testNothingShippedTurnsTheOverrideOn() throws {
        let key = "ReArcHostsLiveVideo"
        XCTAssertNil(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[key], "no registered default")
        XCTAssertNil(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key], "not a launch argument here")

        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var mentions: [String: [String]] = [:]
        var scanned = 0
        for folder in ["Sources", "scripts", "Resources"] {
            let root = shell.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                scanned += 1
                let lines = text.components(separatedBy: "\n").filter { $0.contains(key) || $0.contains("hostsLiveVideo =") }
                if !lines.isEmpty { mentions[file.lastPathComponent] = lines }
            }
        }
        XCTAssertGreaterThan(scanned, 300, "the reader found the shell's sources and scripts")
        XCTAssertEqual(Array(mentions.keys), ["ChromiumCapabilities.swift"], "one place names the key: \(mentions)")
        let lines = try XCTUnwrap(mentions["ChromiumCapabilities.swift"])
        let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }
        XCTAssertEqual(code.count, 1, "one line of code: \(code)")
        XCTAssertTrue(code[0].contains("UserDefaults.standard.object(forKey: \"ReArcHostsLiveVideo\") as? Bool"), "a read, not a write: \(code[0])")
        // Unset, the engine decides; and an engine without the fix never hosts live video.
        let saved = ChromiumCapabilities.hostsLiveVideo
        defer { ChromiumCapabilities.hostsLiveVideo = saved }
        ChromiumCapabilities.hostsLiveVideo = nil
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: { $0 != ChromiumCapabilities.pipEmbeddedInViewFeature }).pipEmbedded)
    }

    /// The self-test's stand-in for sound and the person's start is written by the self-test alone.
    func testOnlyTheSelfTestVouchesForAVideo() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var writers: Set<String> = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("vouchedVideos.insert") || text.contains("vouchedVideos =") || text.contains("vouchedVideos.formUnion") {
                writers.insert(file.lastPathComponent)
            }
        }
        XCTAssertEqual(writers, ["ChromiumSelfTest.swift"])
    }
}
