import XCTest
@testable import ReArc
@testable import SidebarModel

/// Where PK-01 meets tab/118 (security, 12-02, before the 12-03 RC): a page that goes away behind
/// the shell's back (its own `window.close()`, reason 1, or an unrequested reason 0 such as an
/// extension's `tabs.remove`) while its video plays outside it, in the floating panel or in the
/// sidebar. Whatever becomes of the row (a pinned tab keeps it, unloaded; a private tab's goes),
/// the video's placement goes with the page, no picture is left on screen, and the closed engine
/// is never asked for Picture in Picture or a load again.
@MainActor
final class ClosedPageLiveVideoTests: XCTestCase {
    private let closes = [PageClose(reason: 1, requestedByShell: false), PageClose(reason: 0, requestedByShell: false)]

    /// A pinned tab whose video the person left playing, in `place`: the shell's panel or the sidebar.
    private func pinnedTabPlaying(in place: LiveVideoPlacement) throws -> VideoFixture {
        let f = VideoFixture(place == .sidebar ? .sidebar : .pictureInPicture, sidebarVideo: true)
        XCTAssertTrue(f.model.store.pinTab(f.video.id))
        XCTAssertFalse(f.model.rowGoesWithItsPage(f.video.id), "a pinned tab keeps its row")
        f.leave()
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], place, "set up: the video plays in the \(place)")
        if place == .panel {
            XCTAssertEqual(f.model.resolveLivePanelTarget(), .tab(f.video.id))
        } else {
            XCTAssertEqual(f.model.sidebarLiveVideoTabID(in: nil), f.video.id)
        }
        return f
    }

    func testAPinnedTabsPageThatClosesTakesItsVideoOutOfThePanelAndTheSidebar() throws {
        for place in [LiveVideoPlacement.panel, .sidebar] {
            for close in closes {
                let f = try pinnedTabPlaying(in: place)
                let pipAsked = f.engine.pipRequests
                f.engine.closedPage = close

                XCTAssertEqual(f.model.pageClosed(f.engine, close), .tabUnloaded, "\(place), \(close.who)")

                XCTAssertNotNil(f.model.store.tab(withID: f.video.id), "\(place), \(close.who): the pinned row stays")
                XCTAssertNil(f.model.livePlacements[f.video.id], "\(place), \(close.who): the placement went with the page")
                XCTAssertNil(f.model.livePlacementRequests[f.video.id], "\(place), \(close.who): no request left for a later video")
                XCTAssertNil(f.model.resolveLivePanelTarget(), "\(place), \(close.who): nothing in the panel")
                XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(place), \(close.who): nothing in the sidebar")
                XCTAssertEqual(f.model.mediaStrips(in: nil), [], "\(place), \(close.who): no strip for a page that is gone")
                XCTAssertNil(f.model.mediaStateByTab[f.video.id], "\(place), \(close.who): its media went with its engine")
                XCTAssertFalse(f.model.autoPiPEnteredTabIDs.contains(f.video.id), "\(place), \(close.who)")
                let row = try XCTUnwrap(f.model.store.tab(withID: f.video.id))
                let held = f.model.engineHost.engine(forTabID: row.id, profileID: f.model.profileID(for: row))
                XCTAssertFalse(held === f.engine, "\(place), \(close.who): the closed engine is dropped")

                // Nothing the shell does next reaches the closed engine: no Picture in Picture, no load.
                f.comeBack()
                f.model.applyAutoPiPOnTabSwitch()
                XCTAssertEqual(f.engine.pipRequests, pipAsked, "\(place), \(close.who): no setPictureInPicture on the closed engine")
                XCTAssertEqual(f.engine.loads, [], "\(place), \(close.who): the closed page is never loaded again by itself")
            }
        }
    }

    func testAPrivateTabsPageThatClosesTakesItsRowAndItsPanelVideo() {
        for close in closes {
            let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
            let normal = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
            store.selectTab(normal.id)
            let model = VideoFixture.makeModel(store, name: "closed-private-video")
            model.engineHost.liveVideoSupportOverride = true
            model.videoLeaveMode = .sidebar
            let playing = VideoEngine(url: URL(string: "https://secret.test/watch")!)
            let other = VideoEngine(url: URL(string: "https://secret.test/other")!)
            playing.liveVideo = FakeLiveVideo(overlayID: 7)
            let window = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, engine: playing)
            model.privateWindows[window.id] = window
            let second = model.openPrivateTab(in: window, engine: other, select: false)
            let tab = window.selectedTab
            XCTAssertEqual(model.resolveLivePanelTarget(), .privateTab(window: window.id, tab: tab.id), "set up: in the panel")
            let pipAsked = playing.pipRequests
            playing.closedPage = close

            XCTAssertEqual(model.pageClosed(playing, close), .privateRowRemoved, close.who)

            XCTAssertNil(window.tab(withID: tab.id), "\(close.who): the private row went")
            XCTAssertNotNil(window.tab(withID: second.id), "\(close.who): the window and its other tab stay")
            XCTAssertNil(model.resolveLivePanelTarget(), "\(close.who): nothing in the panel")
            XCTAssertTrue(model.livePlacements.isEmpty, "\(close.who): no placement anywhere")
            XCTAssertNil(model.sidebarLiveVideoTabID(in: nil), close.who)
            XCTAssertEqual(model.mediaStrips(in: nil), [], close.who)
            XCTAssertEqual(playing.pipRequests, pipAsked, "\(close.who): no setPictureInPicture on the closed engine")
            XCTAssertEqual(playing.loads, [], "\(close.who): no load on the closed engine")
        }
    }
}
