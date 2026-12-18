import Foundation
import Testing
import SidebarModel
@testable import ReArc

/// A link in Little Darni that opens a new page or tab (owner bug 12-15, build 2701:
/// WhatsApp's target=_blank button on a site in Little Darni did nothing there and put a
/// "Share on WhatsApp" tab, one per click, in the sidebar of the browser window behind
/// it). The window expands into the last focused browser window, as Open in does: its
/// page becomes a tab there, live (the same engine, so a popup keeps its opener), the new
/// page opens below it, selected, and that window comes to the front. No other window
/// gains a tab. A link that navigates the Little Darni page stays in Little Darni.
@MainActor
struct LittleDarniNewPageExpandsTests {
    private typealias Presenter = RecordingWindowPresenter

    /// Two browser windows of one profile ("front" was focused last, "behind" shows
    /// another space) and a second profile with one space.
    private struct Fixture {
        let store: SidebarStore
        let model: BrowserViewModel
        let presenter: Presenter
        let front: SidebarWindowID
        let behind: SidebarWindowID
        let home: Space
        let work: Space
        let personal: Profile.ID
        let solo: Profile.ID
        let soloSpace: Space
    }

    private func fixture(windows: Bool = true) -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home")])
        let personal = store.activeProfileID
        let home = store.activeSpace
        let work = store.addSpace(name: "Work", profileID: personal)
        let solo = store.addProfile(name: "Solo")
        let soloSpace = store.spaces(in: solo.id)[0]
        let front = SidebarWindowID(), behind = SidebarWindowID()
        store.selectSpace(home.id)
        if windows {
            store.registerWindow(behind, spaceID: work.id)
            store.registerWindow(front, spaceID: home.id)
            store.windowBecameKey(behind)
            store.windowBecameKey(front)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("little-new-page-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file))
        let presenter = Presenter()
        model.windowPresenter = presenter
        return Fixture(store: store, model: model, presenter: presenter, front: front, behind: behind, home: home, work: work,
                       personal: personal, solo: solo.id, soloSpace: soloSpace)
    }

    /// A Little Darni window in front, its page moved on from the address it opened with.
    private func openLittleDarni(_ f: Fixture, profile: Profile.ID? = nil) -> (LittleArcWindow, any WebEngine, URL) {
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!, profileID: profile)
        let engine = f.model.littleArcEngine(for: little.id)
        let live = URL(string: "https://rentals.test/cars/7")!
        engine.load(live)
        f.model.keyLittleArcID = little.id
        f.model.focusedLittleArcID = little.id
        return (little, engine, live)
    }

    private func todayIDs(_ f: Fixture, _ space: Space) -> [Tab.ID] {
        f.store.content(for: space.id).today.map(\.id)
    }

    private let share = URL(string: "https://api.whatsapp.test/send?text=hello")!

    // MARK: A new tab from Little Darni

    /// "Open Link in New Tab" from the page menu (the router's path; WebKit's and the
    /// shell's own menu items): a background tab in the old code, behind the window.
    @Test func aNewTabFromALittleDarniExpandsItAndTheNewPageIsSelectedInTheWindowInFront() throws {
        let f = fixture()
        let (little, engine, live) = openLittleDarni(f)
        let workBefore = todayIDs(f, f.work)

        f.model.openLinkInNewTab(share, from: engine.pagePrompts)

        // Little Darni expanded: its window is gone, and nothing points at it any more.
        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        #expect(!f.store.littleArcArchivedWindows.contains { $0.id == little.id })
        #expect(f.model.keyLittleArcID == nil)
        #expect(f.model.focusedLittleArcID == nil)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) == nil)

        // The new page is selected in the browser window that comes to the front.
        let selected = try #require(f.store.selectedTab)
        #expect(selected.url == share)
        #expect(f.store.spaceContaining(tabID: selected.id) == f.home.id)
        #expect(f.store.activeSpaceID == f.home.id)
        #expect(f.store.focusedSpaceID(in: f.front) == f.home.id)
        #expect(f.store.keyWindowID == f.front)
        #expect(f.presenter.focused == [f.front])
        #expect(f.presenter.browserWindows == 0)

        // The Little Darni page is a tab of that window, with its page live: the same engine.
        let page = try #require(f.store.tab(withID: little.id))
        #expect(page.url == live)
        #expect(f.store.spaceContaining(tabID: page.id) == f.home.id)
        let pageEngine = try #require(f.model.engineHost.engine(forTabID: page.id, profileID: f.personal))
        #expect(pageEngine === engine)
        #expect(engine.pagePrompts.role == .tab)
        #expect(engine.pagePrompts.ownerTabID == page.id)
        // Back with nothing behind the new page returns to the Little Darni page.
        #expect(f.model.tabOpeners.opener(of: selected.id) == page.id)
        #expect(Set(todayIDs(f, f.home)) == [page.id, selected.id])

        // No other window gained a tab.
        #expect(todayIDs(f, f.work) == workBefore)
        #expect(f.store.focusedSpaceID(in: f.behind) == f.work.id)
    }

    /// The owner's case, as many clicks: each click's page opens in the window in front,
    /// and a second click (from the page that is a tab now) adds no Little Darni or window.
    @Test func aSecondClickAfterTheExpansionOpensItsPageInTheSameWindow() throws {
        let f = fixture()
        let (little, engine, _) = openLittleDarni(f)
        f.model.openLinkInNewTab(share, from: engine.pagePrompts)
        let first = try #require(f.store.selectedTab)
        f.model.keyLittleArcID = nil

        // The page is the tab's now: its link opens as the page's of a tab, as before.
        f.model.openLinkInNewTab(share, from: engine.pagePrompts)
        #expect(f.store.littleArcLiveWindows.isEmpty)
        #expect(f.presenter.focused == [f.front])
        #expect(f.store.content(for: f.home.id).today.count == 3)
        #expect(f.store.tab(withID: little.id) != nil)
        #expect(f.store.tab(withID: first.id) != nil)
        #expect(f.store.content(for: f.work.id).today.isEmpty)
    }

    /// A Little Darni of another profile while the window in front shows a space of the
    /// first: both pages go to a space of the window's own profile, on its session.
    @Test func aLittleDarniOfAnotherProfileExpandsIntoASpaceOfItsOwnProfile() throws {
        let f = fixture()
        let (little, engine, live) = openLittleDarni(f, profile: f.solo)
        #expect(little.profileID == f.solo)
        #expect(f.store.activeSpace.profileID == f.personal)
        let homeBefore = todayIDs(f, f.home), workBefore = todayIDs(f, f.work)

        f.model.openLinkInNewTab(share, from: engine.pagePrompts)

        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        let selected = try #require(f.store.selectedTab)
        #expect(selected.url == share)
        #expect(f.store.spaceContaining(tabID: selected.id) == f.soloSpace.id)
        #expect(f.model.profileID(for: selected) == f.solo)
        #expect(f.store.activeSpaceID == f.soloSpace.id)
        #expect(f.store.focusedSpaceID(in: f.front) == f.soloSpace.id)
        #expect(f.presenter.focused == [f.front])
        let page = try #require(f.store.tab(withID: little.id))
        #expect(page.url == live)
        #expect(f.store.spaceContaining(tabID: page.id) == f.soloSpace.id)
        // The page kept its session: the same engine, in the window's own profile.
        #expect(f.model.engineHost.engine(forTabID: page.id, profileID: f.solo) === engine)
        #expect(f.model.engineHost.engine(forTabID: page.id, profileID: f.personal) == nil)
        #expect(engine.pagePrompts.profileID == f.solo)
        let newEngine = try #require(f.model.engineHost.engine(forTabID: selected.id, profileID: f.solo))
        #expect(newEngine.pagePrompts.profileID == f.solo)
        #expect(todayIDs(f, f.home) == homeBefore)
        #expect(todayIDs(f, f.work) == workBefore)
    }

    /// No browser window open (all closed, a Little Darni from the hotkey): one opens for the pages.
    @Test func withNoBrowserWindowOpenTheExpansionOpensOne() throws {
        let f = fixture(windows: false)
        let (little, engine, _) = openLittleDarni(f)
        #expect(f.store.keyWindowID == nil)

        f.model.openLinkInNewTab(share, from: engine.pagePrompts)

        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        #expect(f.store.selectedTab?.url == share)
        #expect(f.presenter.browserWindows == 1)
        #expect(f.presenter.focused.isEmpty)
    }

    // MARK: The same page stays

    /// A link that navigates the Little Darni page (a plain link, the address field, Back):
    /// the window stays as it is, with no tab and no browser window brought forward.
    @Test func aLinkThatNavigatesTheLittleDarniPageDoesNotExpandIt() throws {
        let f = fixture()
        let (little, engine, _) = openLittleDarni(f)
        let homeBefore = todayIDs(f, f.home), workBefore = todayIDs(f, f.work)
        let next = URL(string: "https://rentals.test/cars/8")!

        engine.load(next)
        f.model.handleLittleArcNavigationCommit(windowID: little.id, url: next, title: "Car 8")
        #expect(f.store.littleArcWindow(withID: little.id)?.url == next)
        // The address field, too: the window takes the address it goes to.
        #expect(f.model.navigateLittleArc(little.id, to: "https://rentals.test/cars/9"))

        let record = try #require(f.store.littleArcWindow(withID: little.id))
        #expect(record.url == URL(string: "https://rentals.test/cars/9")!)
        #expect(f.model.keyLittleArcID == little.id)
        #expect(f.model.littleArcEngine(for: little.id) === engine)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) === engine)
        #expect(engine.pagePrompts.role == .littleArc)
        #expect(f.store.tab(withID: little.id) == nil)
        #expect(todayIDs(f, f.home) == homeBefore)
        #expect(todayIDs(f, f.work) == workBefore)
        #expect(f.presenter.focused.isEmpty)
        #expect(f.presenter.dismissed.isEmpty)
        #expect(f.presenter.browserWindows == 0)
    }

    /// A browser tab's own new tab is as before: no Little Darni is touched.
    @Test func aBrowserTabsNewTabLeavesAnOpenLittleDarniAlone() throws {
        let f = fixture()
        let (little, _, _) = openLittleDarni(f)
        f.model.keyLittleArcID = nil
        let tab = f.store.addTab(kind: .today, title: "Source", url: URL(string: "https://source.test/")!, in: f.home.id)
        let tabEngine = f.model.engineHost.engine(for: tab, profileID: f.personal)

        f.model.openLinkInNewTab(share, from: tabEngine.pagePrompts)

        #expect(f.store.littleArcWindow(withID: little.id) != nil)
        #expect(f.presenter.focused.isEmpty)
        #expect(f.store.displayTabs(in: f.home.id).contains { $0.url == share })
    }
}
