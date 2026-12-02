import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security PRE-video-leave-modes-tab-118.md §4: a private tab's video is
/// only ever in its own page or in the floating panel, marked Private. It
/// never has a place in a browser window's sidebar, it goes with its window,
/// and nothing about it is kept.
@MainActor
final class PrivateVideoRulesTests: XCTestCase {

    private struct Fixture {
        let model: BrowserViewModel
        let window: PrivateWindowModel
        let tab: PrivateTab
        let engine: VideoEngine
        let normal: SidebarModel.Tab
    }

    /// A browser window on a normal tab, and a private window whose tab plays a video in a shell view.
    private func makeFixture(_ mode: VideoLeaveMode = .sidebar) -> (Fixture, FakeLiveVideo) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let normal = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
        store.selectTab(normal.id)
        let model = VideoFixture.makeModel(store, name: "private-video")
        model.engineHost.liveVideoSupportOverride = true
        model.videoLeaveMode = mode
        let engine = VideoEngine(url: URL(string: "https://secret.test/watch")!)
        let video = FakeLiveVideo(overlayID: 7)
        engine.liveVideo = video
        let window = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, engine: engine)
        model.privateWindows[window.id] = window
        return (Fixture(model: model, window: window, tab: window.selectedTab, engine: engine, normal: normal), video)
    }

    func testAPrivateTabsVideoIsOnlyEverInThePanel() {
        for mode in VideoLeaveMode.allCases {
            let (f, _) = makeFixture(mode)
            XCTAssertEqual(f.model.resolveLivePanelTarget(), .privateTab(window: f.window.id, tab: f.tab.id), "\(mode)")
            XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(mode): no browser window's sidebar shows it")
            for window in f.model.store.focusedSpaceByWindow.keys {
                XCTAssertNil(f.model.sidebarLiveVideoTabID(in: window))
            }
            XCTAssertTrue(f.model.livePlacements.isEmpty, "\(mode): a private tab never has a placement, the sidebar's included")
            XCTAssertEqual(f.model.mediaStrips(in: nil), [], "\(mode): nor a strip in a browser window")
            XCTAssertTrue(f.model.mediaStateByTab.isEmpty)
        }
    }

    func testItIsMarkedPrivateWithItsPagesHost() {
        let (f, _) = makeFixture()
        XCTAssertEqual(f.model.videoSourceLabel(for: f.tab), VideoSourceLabel(url: f.engine.currentURL, context: .privateWindow))
        XCTAssertEqual(f.model.videoSourceLabel(for: f.tab).text, "Private · secret.test")
        f.engine.pageTitle = "news.test"
        XCTAssertEqual(f.model.videoSourceLabel(for: f.tab).text, "Private · secret.test", "never the page's own words")
    }

    func testANormalTabsVideoComesFirstAndNeverTakesThePrivateOnesPlace() {
        // Chromium keeps one Picture in Picture session; should both ever report one, the panel is one tab's alone.
        let (f, _) = makeFixture(.pictureInPicture)
        let engine = VideoEngine(url: f.normal.url)
        f.model.engineHost.adopt(engine, for: f.normal, profileID: f.model.profileID(for: f.normal))
        engine.liveVideo = FakeLiveVideo(overlayID: 8)
        f.model.mediaStateByTab[f.normal.id] = VideoMedia.inShellView
        XCTAssertEqual(f.model.resolveLivePanelTarget(), .tab(f.normal.id))
        f.model.dockLiveVideo(f.normal.id)
        XCTAssertEqual(f.model.sidebarLiveVideoTabID(in: nil), f.normal.id, "the sidebar holds the normal tab's video")
        XCTAssertEqual(f.model.resolveLivePanelTarget(), .privateTab(window: f.window.id, tab: f.tab.id), "and the panel the private one's")
    }

    func testThePanelClosesWithThePrivateWindow() {
        let (f, _) = makeFixture()
        XCTAssertNotNil(f.model.resolveLivePanelTarget())
        f.model.closePrivateWindow(f.window)
        XCTAssertNil(f.model.privateWindows[f.window.id])
        XCTAssertNil(f.model.resolveLivePanelTarget(), "nothing of the window is left to show")
        XCTAssertNil(f.model.privateLiveVideo)
        XCTAssertTrue(f.model.videoOrigins.isEmpty, "nor remembered")
    }

    func testThePanelClosesWithThePrivateTab() {
        let (f, _) = makeFixture()
        let second = PrivateTab(engine: VideoEngine(url: URL(string: "https://other.test")!))
        f.window.add(second, select: true)
        XCTAssertNotNil(f.model.resolveLivePanelTarget())
        f.model.closePrivateTab(f.tab.id, in: f.window)
        XCTAssertNil(f.model.resolveLivePanelTarget())
        XCTAssertTrue(f.model.videoOrigins.isEmpty)
    }

    func testThePanelClosesWhenThePrivatePageCrashesOrMovesToAnotherOrigin() {
        let (crashed, _) = makeFixture()
        crashed.engine.isCrashed = true
        XCTAssertNil(crashed.model.resolveLivePanelTarget())

        let (moved, video) = makeFixture()
        XCTAssertNotNil(moved.model.resolveLivePanelTarget())
        moved.engine.currentURL = URL(string: "https://secret.test/next")
        XCTAssertNotNil(moved.model.resolveLivePanelTarget(), "another page of the same site")
        XCTAssertEqual(video.actions, [])
        moved.engine.currentURL = URL(string: "https://elsewhere.test/")
        XCTAssertNil(moved.model.resolveLivePanelTarget(), "another site: no player")
        XCTAssertEqual(video.actions, [.close], "and its session is ended")
    }

    func testNothingAboutItIsPersisted() throws {
        let (f, _) = makeFixture()
        let settings = f.model.externalLinkDefaults
        let suite = try XCTUnwrap(settings.dictionaryRepresentation().keys.first.map { _ in settings })
        func stored() -> [String: String] {
            // What this suite itself holds (not the global domains every suite also shows).
            Dictionary(uniqueKeysWithValues: suite.dictionaryRepresentation()
                .filter { $0.key.hasPrefix("ReArc") || $0.key.contains("secret") || "\($0.value)".contains("secret.test") }
                .map { ($0.key, "\($0.value)") })
        }
        let before = stored()
        let tabs = f.model.store.displayTabs().map(\.id)
        let history = f.model.visitHistory
        _ = f.model.resolveLivePanelTarget()
        _ = f.model.videoSourceLabel(for: f.tab)
        f.model.showPrivateTab(f.tab.id, in: f.window)
        f.model.persistence.flush()
        XCTAssertEqual(stored(), before, "no setting names it")
        XCTAssertFalse(stored().values.contains { $0.contains("secret.test") })
        XCTAssertEqual(f.model.store.displayTabs().map(\.id), tabs, "the sidebar's store never hears of it")
        XCTAssertEqual(f.model.visitHistory, history, "nor does history")
        let saved = try String(contentsOf: f.model.persistence.fileURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("secret.test"), "nor the sidebar's file")
        f.model.closePrivateWindow(f.window)
        XCTAssertTrue(f.model.videoOrigins.isEmpty, "what was kept in memory for it is gone with the window")
    }

    func testTheSettingAppliesToPrivateWindowsButNeverMovesTheirVideoByItself() {
        // The choice is the person's preference, not private state; a private tab is in no sidebar, so
        // nothing "leaves" it: its video goes out only by the person's command or the page's own button.
        let (f, _) = makeFixture(.sidebar)
        f.engine.liveVideo = nil
        f.model.noteUserInput()
        f.model.selectTab(f.normal.id)
        f.model.loadSelectedIfNeeded()
        XCTAssertEqual(f.engine.pipRequests, [], "no automatic move for a private tab")
        XCTAssertNil(f.model.resolveLivePanelTarget())
    }
}
