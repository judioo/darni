import Foundation
import Testing
import SidebarModel
@testable import ReArc

/// The engine's side of a new page from Little Darni (owner bug 12-15): which Little
/// Darni window made the contents, and the expansion as the engine's paths drive it
/// (`adoptChromiumTab` makes the new page's tab through `forNewPage`; the link-open
/// requests too). `LittleDarniNewPageExpandsTests` drives it through the page menu.
@MainActor
struct LittleDarniNewPageSourceTests {
    private struct Fixture {
        let store: SidebarStore
        let model: BrowserViewModel
        let presenter: RecordingWindowPresenter
        let window: SidebarWindowID
        let personal: Profile.ID
        let solo: Profile.ID
    }

    private func fixture() -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home")])
        let personal = store.activeProfileID
        let solo = store.addProfile(name: "Solo").id
        let window = SidebarWindowID()
        store.registerWindow(window)
        store.windowBecameKey(window)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("little-new-page-source-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file))
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        return Fixture(store: store, model: model, presenter: presenter, window: window, personal: personal, solo: solo)
    }

    @Test func theOpenerNamedByTheEngineSaysWhichLittleDarniMadeTheContents() {
        let f = fixture()
        let first = f.model.openLittleArc(url: URL(string: "https://one.test/")!)
        let second = f.model.openLittleArc(url: URL(string: "https://two.test/")!)
        let firstEngine = f.model.littleArcEngine(for: first.id)
        let secondEngine = f.model.littleArcEngine(for: second.id)
        f.model.keyLittleArcID = second.id
        #expect(f.model.littleArcWindowOpening(opener: firstEngine, namesOpener: true, profileID: f.personal) == first.id)
        #expect(f.model.littleArcWindowOpening(opener: secondEngine, namesOpener: true, profileID: f.personal) == second.id)
        // A browser tab's page named as the opener: not a Little Darni's, whichever window is key.
        let tab = f.store.addTab(kind: .today, title: "Tab", url: URL(string: "https://tab.test/")!)
        let tabEngine = f.model.engineHost.engine(for: tab, profileID: f.personal)
        #expect(f.model.littleArcWindowOpening(opener: tabEngine, namesOpener: true, profileID: f.personal) == nil)
        // An opener the shell does not know: not the key Little Darni's either.
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: true, profileID: f.personal) == nil)
    }

    @Test func noopenerContentsAreTheKeyLittleDarnisWhenItIsOfTheirProfile() {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://one.test/")!)
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileID: f.personal) == nil,
                "no Little Darni is key: the click was in a browser window")
        f.model.keyLittleArcID = little.id
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileID: f.personal) == little.id)
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileID: f.solo) == nil,
                "contents of another profile are not that window's")
        f.model.closeLittleArcWindow(little.id)
        f.model.keyLittleArcID = little.id
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileID: f.personal) == nil,
                "a closed window made nothing")
    }

    /// As `adoptChromiumTab` does it: the engine's contents become the new page's tab.
    @Test func contentsTheEngineMadeOpenSelectedInTheExpandedWindow() throws {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        let engine = f.model.littleArcEngine(for: little.id)
        f.model.keyLittleArcID = little.id
        let popup = URL(string: "https://api.whatsapp.test/send")!
        var asked: (space: Space.ID, opener: Tab.ID)?

        let expansion = try #require(f.model.expandLittleArc(little.id) { space, opener in
            asked = (space, opener)
            return f.model.addPageOpenedTab(title: "Share on WhatsApp", url: popup, in: space, opener: opener)
        })

        let newTab = try #require(expansion.newTab)
        #expect(asked?.space == expansion.space)
        #expect(asked?.opener == little.id)
        #expect(expansion.pageTab == little.id)
        #expect(f.store.selectedTab?.id == newTab.id)
        #expect(f.store.spaceContaining(tabID: newTab.id) == f.store.activeSpaceID)
        #expect(f.store.spaceContaining(tabID: little.id) == f.store.activeSpaceID)
        #expect(f.model.engineHost.engine(forTabID: little.id, profileID: f.personal) === engine)
        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        #expect(f.presenter.focused == [f.window])
        #expect(f.model.tabOpeners.opener(of: newTab.id) == little.id)
    }

    /// The engine could not make the new page's tab: the window has still expanded (its
    /// page is a tab, in front), and the caller declines the contents.
    @Test func whenTheNewPagesTabCannotBeMadeThePageStillMovesIntoTheWindow() throws {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        let expansion = try #require(f.model.expandLittleArc(little.id) { _, _ in nil })
        #expect(expansion.newTab == nil)
        #expect(f.store.selectedTab?.id == little.id)
        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        #expect(f.presenter.focused == [f.window])
    }

    /// A window that is gone, or a profile with no space: nothing expands and nothing is made.
    @Test func nothingExpandsForAWindowThatIsGone() {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        f.model.closeLittleArcWindow(little.id)
        var made = false
        #expect(f.model.expandLittleArc(little.id) { _, _ in made = true; return nil } == nil)
        #expect(!made)
        #expect(f.presenter.focused.isEmpty)
        #expect(f.store.tab(withID: little.id) == nil)
    }

    /// Which link opens expand a Little Darni (`handleLinkOpen`): the tab placements. A
    /// Little Darni placement is the person's ask for another Little Darni.
    @Test func theTabPlacementsOpenATabAndALittleDarniPlacementDoesNot() {
        #expect(LinkOpenPlacement.backgroundTab.opensTab)
        #expect(LinkOpenPlacement.foregroundTab.opensTab)
        #expect(LinkOpenPlacement.split(with: UUID()).opensTab)
        #expect(!LinkOpenPlacement.littleArc.opensTab)
        #expect(!LinkOpenPlacement.decline("unsupported").opensTab)
        // ⇧-click and the menu's Open Link in Little Darni (new window), and ⌥⌘ held.
        #expect(!LinkOpenPlacement.resolve(disposition: 4, littleArcKeysHeld: false, sourceTab: nil).opensTab)
        #expect(!LinkOpenPlacement.resolve(disposition: 2, littleArcKeysHeld: true, sourceTab: nil).opensTab)
        // ⌘-click and ⇧⌘-click from a Little Darni's page (no sidebar tab to split with).
        #expect(LinkOpenPlacement.resolve(disposition: 2, littleArcKeysHeld: false, sourceTab: nil).opensTab)
        #expect(LinkOpenPlacement.resolve(disposition: 1, littleArcKeysHeld: false, sourceTab: nil).opensTab)
        #expect(LinkOpenPlacement.resolve(disposition: 5, littleArcKeysHeld: false, sourceTab: nil).opensTab)
    }
}
