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
        #expect(f.model.littleArcWindowOpening(opener: firstEngine, namesOpener: true, profileKey: .persistent(f.personal)) == first.id)
        #expect(f.model.littleArcWindowOpening(opener: secondEngine, namesOpener: true, profileKey: .persistent(f.personal)) == second.id)
        // A browser tab's page named as the opener: not a Little Darni's, whichever window is key.
        let tab = f.store.addTab(kind: .today, title: "Tab", url: URL(string: "https://tab.test/")!)
        let tabEngine = f.model.engineHost.engine(for: tab, profileID: f.personal)
        #expect(f.model.littleArcWindowOpening(opener: tabEngine, namesOpener: true, profileKey: .persistent(f.personal)) == nil)
        // An opener the shell does not know: not the key Little Darni's either.
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: true, profileKey: .persistent(f.personal)) == nil)
    }

    @Test func noopenerContentsAreTheKeyLittleDarnisWhenItIsOfTheirProfile() {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://one.test/")!)
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: .persistent(f.personal)) == nil,
                "no Little Darni is key: the click was in a browser window")
        f.model.keyLittleArcID = little.id
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: .persistent(f.personal)) == little.id)
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: .persistent(f.solo)) == nil,
                "contents of another profile are not that window's")
        f.model.closeLittleArcWindow(little.id)
        f.model.keyLittleArcID = little.id
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: .persistent(f.personal)) == nil,
                "a closed window made nothing")
    }

    /// Security's condition (MERGE-561c4c611..4ce9bbbed): contents of a private session are
    /// never a Little Darni's and never expand one, even with a Little Darni of the private
    /// session's own profile (its parent, the same `Profile.ID`) key. A Little Darni is never
    /// private; a private page's new page stays in its private session.
    @Test func privateContentsAreNeverALittleDarnisAndNeverExpandOne() throws {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        let littleEngine = f.model.littleArcEngine(for: little.id)
        f.model.keyLittleArcID = little.id
        f.model.focusedLittleArcID = little.id
        #expect(little.profileID == f.personal)
        let session = UUID()
        let offTheRecord = ChromiumProfileKey.offTheRecord(session: session, parent: f.personal)

        // The engine's contents: noopener with the Little Darni key, and with an opener named,
        // the Little Darni's page itself or a private page.
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: .persistent(f.personal)) == little.id,
                "the same contents of the persistent profile are the key Little Darni's")
        #expect(f.model.littleArcWindowOpening(opener: nil, namesOpener: false, profileKey: offTheRecord) == nil)
        #expect(f.model.littleArcWindowOpening(opener: littleEngine, namesOpener: true, profileKey: offTheRecord) == nil)
        let privateWindow = f.model.openPrivateWindow(session: session, parentProfileID: f.personal)
        #expect(privateWindow.engine.pagePrompts.privateSession == session)
        #expect(privateWindow.engine.pagePrompts.profileID == f.personal)
        #expect(f.model.littleArcWindowOpening(opener: privateWindow.engine, namesOpener: true, profileKey: offTheRecord) == nil)
        #expect(f.model.littleArcWindowOpening(opener: privateWindow.engine, namesOpener: true, profileKey: .persistent(f.personal)) == nil)

        // The page menu's new tab from the private page: its own private session, as before.
        #expect(f.model.littleArcWindow(prompting: privateWindow.engine.pagePrompts) == nil)
        let tabsBefore = f.store.displayTabs().map(\.id)
        let privateWindowsBefore = f.presenter.privateWindows.count
        f.model.openLinkInNewTab(URL(string: "https://api.whatsapp.test/send")!, from: privateWindow.engine.pagePrompts)
        #expect(f.presenter.privateWindows.count == privateWindowsBefore + 1, "the link opened in a private window of its session")
        #expect(f.presenter.privateWindows.last?.session == session)

        // The Little Darni did not expand: its window, engine and key place are as they were.
        let record = try #require(f.store.littleArcWindow(withID: little.id))
        #expect(record.url == URL(string: "https://rentals.test/")!)
        #expect(f.model.keyLittleArcID == little.id)
        #expect(f.model.focusedLittleArcID == little.id)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) === littleEngine)
        #expect(littleEngine.pagePrompts.role == .littleArc)
        #expect(f.store.tab(withID: little.id) == nil)
        #expect(f.store.displayTabs().map(\.id) == tabsBefore, "no sidebar tab was added")
        #expect(f.presenter.focused.isEmpty)
        #expect(f.presenter.dismissed.isEmpty)
        #expect(f.presenter.browserWindows == 0)
    }

    /// Every way a Little Darni leaves for a tab clears the same things (consistency should 2):
    /// Open in (a move, which loads the page again) and a new page's expansion both leave no
    /// key or focused window, no Open in question, no keyboard ask and no link arrival behind.
    @Test(arguments: ["open in", "new page"])
    func leavingForATabClearsEverythingTheWindowHad(_ way: String) throws {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        let other = f.model.openLittleArc(url: URL(string: "https://other.test/")!)
        f.model.keyLittleArcID = little.id
        f.model.focusedLittleArcID = little.id
        f.model.littleDarniKeyboardAsks[little.id] = 2
        f.model.littleDarniKeyboardAsks[other.id] = 1
        f.model.littleDarniLinkArrivals[little.id] = LittleDarniLinkArrival(at: 1)
        f.model.littleDarniLinkArrivals[other.id] = LittleDarniLinkArrival(at: 1)
        let question = LittleArcOpenInMenu.Question(windowID: little.id, spaceID: f.store.activeSpaceID,
                                                    url: URL(string: "https://rentals.test/")!, host: "rentals.test")
        f.model.pendingLittleArcOpenIn = question

        if way == "open in" {
            f.model.promoteLittleArcWindow(little.id)
        } else {
            _ = try #require(f.model.expandLittleArc(little.id) { space, opener in
                f.model.addPageOpenedTab(title: "New", url: URL(string: "https://new.test/")!, in: space, opener: opener)
            })
        }

        #expect(f.store.littleArcWindow(withID: little.id) == nil)
        #expect(f.store.tab(withID: little.id) != nil || way == "open in")
        #expect(f.model.keyLittleArcID == nil)
        #expect(f.model.focusedLittleArcID == nil)
        #expect(f.model.pendingLittleArcOpenIn == nil)
        #expect(f.model.littleDarniKeyboardAsks[little.id] == nil)
        #expect(f.model.littleDarniLinkArrivals[little.id] == nil)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) == nil)
        #expect(f.presenter.focused == [f.window])
        // The other window keeps what it had.
        #expect(f.store.littleArcWindow(withID: other.id) != nil)
        #expect(f.model.littleDarniKeyboardAsks[other.id] == 1)
        #expect(f.model.littleDarniLinkArrivals[other.id] != nil)
    }

    /// The live page moves through `EngineHost.promoteLittleArc`, which takes it only for a
    /// tab with the window's id, as `promoteEphemeral` does for a Peek.
    @Test func theEngineMovesOnlyToATabWithTheWindowsID() throws {
        let f = fixture()
        let little = f.model.openLittleArc(url: URL(string: "https://rentals.test/")!)
        let engine = f.model.littleArcEngine(for: little.id)
        let stranger = f.store.addTab(kind: .today, title: "Other", url: URL(string: "https://other.test/")!)
        #expect(f.model.engineHost.promoteLittleArc(id: little.id, profileID: f.personal, to: stranger) == nil)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) === engine)
        #expect(f.model.engineHost.engine(forTabID: stranger.id, profileID: f.personal) == nil)
        let own = f.store.addTab(kind: .today, title: "Own", url: URL(string: "https://rentals.test/")!, tabID: little.id)
        #expect(f.model.engineHost.promoteLittleArc(id: little.id, profileID: f.personal, to: own) === engine)
        #expect(f.model.engineHost.existingLittleArcEngine(little.id, profileID: f.personal) == nil)
        #expect(f.model.engineHost.engine(forTabID: own.id, profileID: f.personal) === engine)
        #expect(engine.pagePrompts.role == .tab)
        #expect(engine.pagePrompts.ownerTabID == own.id)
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
