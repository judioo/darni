import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The owner's drag (2026-12-03, Darni Preview 1953): a split's row dropped
/// onto the folder "foo" in Pinned snapped back, where a tab went in. These
/// drive the sidebar's real drop targets with no screen (`SidebarDropHarness`):
/// onto the folder's row, beside a row inside it, and the commands around it
/// (Move to Folder, Close This Folder, the list's rows and the keyboard's stops).
@MainActor
final class SplitInFolderShellTests: XCTestCase, SidebarDropHarness {
    private func url(_ host: String) -> URL { URL(string: "https://\(host).test/")! }

    var pasteboards: [NSPasteboard] = []

    override func tearDown() {
        pasteboards.forEach { $0.releaseGlobally() }
        pasteboards = []
        super.tearDown()
    }

    /// Pinned: the folder "foo" holding Kept (open). Today: Maps, then a
    /// split of A, B and C. Maps is on show.
    private struct Fixture {
        let model: BrowserViewModel
        let store: SidebarStore
        let window = SidebarWindowID()
        let space: Space.ID
        let kept: SidebarModel.Tab, maps: SidebarModel.Tab
        let a: SidebarModel.Tab, b: SidebarModel.Tab, c: SidebarModel.Tab
        let folder: SidebarFolder
        let split: SplitViewItem
        var inFolder: [UUID] { store.folder(withID: folder.id)?.children.map(\.id) ?? [] }
        var today: [UUID] { store.outline(for: space).today.map(\.id) }
        var pinned: [UUID] { store.outline(for: space).pinned.map(\.id) }
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        let kept = store.addTab(kind: .pinned, title: "Kept", url: url("kept"))
        let folder = try XCTUnwrap(store.createFolder(title: "foo", containing: [kept.id]))
        let c = store.addTab(kind: .today, title: "C", url: url("c"))
        let b = store.addTab(kind: .today, title: "B", url: url("b"))
        let a = store.addTab(kind: .today, title: "A", url: url("a"))
        let maps = store.addTab(kind: .today, title: "Maps", url: url("maps"))
        let split = try XCTUnwrap(store.split(selection: [a.id, b.id, c.id]))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-split-in-folder-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-split-in-folder-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-split-in-folder-links-\(UUID().uuidString)")!
        model.sidebarWidth = 228
        let f = Fixture(model: model, store: store, space: space, kept: kept, maps: maps, a: a, b: b, c: c, folder: folder, split: split)
        store.registerWindow(f.window, spaceID: space)
        store.windowBecameKey(f.window)
        model.selectTab(maps.id)
        XCTAssertEqual(f.pinned, [folder.id])
        XCTAssertEqual(f.inFolder, [kept.id])
        XCTAssertEqual(f.today, [maps.id, split.id])
        XCTAssertEqual(split.tabs.map(\.id), [a.id, b.id, c.id])
        return f
    }

    private func withSidebar(_ f: Fixture, _ body: (_ host: NSView, _ window: NSWindow) throws -> Void) throws {
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.window), size: NSSize(width: 228, height: 700)) { host, window in
            try body(host, window)
        }
    }

    // MARK: - The drag

    /// The report: the split's row onto the folder's row.
    func testASplitDroppedOnAFoldersRowGoesIntoIt() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            let board = sidebarDrag(of: f.split.id)
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.folder.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id], "the split snapped back (Darni Preview 1953)")
            XCTAssertEqual(f.today, [f.maps.id])
            XCTAssertEqual(f.pinned, [f.folder.id], "in the folder, not beside it")
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id, f.c.id])
            XCTAssertTrue(f.store.isFolderExpanded(f.folder.id))
            XCTAssertNil(f.model.sidebarDrag, "the drop ends the drag")
            XCTAssertNil(f.model.pendingProfileMove)

            // The list shows it as the folder's second row, one level in.
            settle(host)
            let rows = try list(in: host, space: f.space).controller.rows.map(\.id)
            let folderAt = try XCTUnwrap(rows.firstIndex(of: .item(f.folder.id)))
            XCTAssertEqual(Array(rows[folderAt ... folderAt + 2]), [.item(f.folder.id), .item(f.kept.id), .item(f.split.id)])
        }
    }

    /// A closed folder takes it too, and opens to show it (as for a tab).
    func testASplitDroppedOnAClosedFoldersRowGoesIntoIt() throws {
        let f = try makeFixture()
        f.store.setFolderExpanded(f.folder.id, false)
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            let result = try drop(sidebarDrag(of: f.split.id), at: point(.middle, of: try frame(of: .item(f.folder.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id])
            XCTAssertTrue(f.store.isFolderExpanded(f.folder.id))
        }
    }

    func testASplitDroppedAfterARowInAFolderLandsInTheFolder() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            let result = try drop(sidebarDrag(of: f.split.id), at: point(.after, of: try frame(of: .item(f.kept.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id])
            XCTAssertEqual(f.today, [f.maps.id])
        }
    }

    func testASplitDroppedBeforeARowInAFolderLandsBeforeIt() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            let result = try drop(sidebarDrag(of: f.split.id), at: point(.before, of: try frame(of: .item(f.kept.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.inFolder, [f.split.id, f.kept.id])
            XCTAssertEqual(f.pinned, [f.folder.id])
        }
    }

    /// A tab dropped on the middle of the folder's row still goes in, as before.
    func testATabDroppedOnAFoldersRowStillGoesIntoIt() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.maps.id
            settle(host)
            let result = try drop(sidebarDrag(of: f.maps.id), at: point(.middle, of: try frame(of: .item(f.folder.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.inFolder, [f.kept.id, f.maps.id])
        }
    }

    /// A tab group's row over a folder's middle is not taken in: it lands beside the folder.
    func testATabGroupsRowDroppedOnAFoldersRowStaysOutOfIt() throws {
        let f = try makeFixture()
        let row = try XCTUnwrap(f.store.createTabGroup(name: "Trip", in: f.space, containing: [f.maps.id]))
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = row.id
            settle(host)
            _ = try drop(sidebarDrag(of: row.id), at: point(.middle, of: try frame(of: .item(f.folder.id), in: host, space: f.space)),
                         host: host, window: window)
            XCTAssertEqual(f.inFolder, [f.kept.id], "a group's row never goes into a folder")
            XCTAssertNotNil(f.store.tabGroupReference(withID: row.id))
        }
    }

    // MARK: - A split made in a folder

    /// Wiki and News join Kept in "foo": Kept, Wiki, News.
    private func fillFolder(_ f: Fixture) -> (wiki: SidebarModel.Tab, news: SidebarModel.Tab) {
        let wiki = f.store.addTab(kind: .pinned, title: "Wiki", url: url("wiki"))
        let news = f.store.addTab(kind: .pinned, title: "News", url: url("news"))
        XCTAssertTrue(f.store.moveItem(wiki.id, to: .folder(f.folder.id), index: 1))
        XCTAssertTrue(f.store.moveItem(news.id, to: .folder(f.folder.id), index: 2))
        XCTAssertEqual(f.inFolder, [f.kept.id, wiki.id, news.id])
        return (wiki, news)
    }

    /// A tab of the folder held on the middle of another tab of the folder: they stack, in the folder.
    func testATabHeldOnATabInAFolderMakesASplitInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = t.news.id
            settle(host)
            let board = sidebarDrag(of: t.news.id)
            let middle = point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space))
            try enter(board, at: middle, host: host, window: window)
            // Stacking waits for the pointer to rest on the row's middle (`SidebarGroupingDwell`).
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            let split = try XCTUnwrap(f.store.splitContaining(tabID: f.kept.id)?.split, "the drop made no split (it only moved the row)")
            XCTAssertEqual(split.tabs.map(\.id), [f.kept.id, t.news.id])
            XCTAssertEqual(f.inFolder, [split.id, t.wiki.id], "in the folder, where Kept was")
            XCTAssertEqual(f.pinned, [f.folder.id])
            XCTAssertEqual(f.store.selectedItemID(in: f.window), split.id)

            // The list shows the split as the folder's first row, one level in.
            settle(host)
            let stops = try list(in: host, space: f.space).controller.keyboardStops()
            XCTAssertEqual(stops.rows.first { $0.id == split.id }?.depth, 1)
            XCTAssertEqual(stops.step(.down, from: f.folder.id), .move(split.id))
        }
    }

    /// A Today tab held on the middle of a tab in a folder: the split is made in the folder.
    func testATodayTabHeldOnATabInAFolderMakesTheSplitInTheFolder() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.maps.id
            settle(host)
            let board = sidebarDrag(of: f.maps.id)
            try enter(board, at: point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space)), host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            let split = try XCTUnwrap(f.store.splitContaining(tabID: f.kept.id)?.split)
            XCTAssertEqual(split.tabs.map(\.id), [f.kept.id, f.maps.id])
            XCTAssertEqual(split.tabs.map(\.kind), [.pinned, .pinned])
            XCTAssertEqual(f.inFolder, [split.id])
            XCTAssertEqual(f.today, [f.split.id], "Maps left Today for the folder's split")
        }
    }

    /// A quick pass over the middle of a folder's tab still only moves the row beside it.
    func testATabDroppedOnATabInAFolderWithoutRestingThereOnlyMoves() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = t.news.id
            settle(host)
            let result = try drop(sidebarDrag(of: t.news.id), at: point(.before, of: try frame(of: .item(f.kept.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertNil(f.store.splitContaining(tabID: f.kept.id))
            XCTAssertEqual(f.inFolder, [t.news.id, f.kept.id, t.wiki.id])
        }
    }

    /// New Split (⌃⇧=) with a folder's tab on show: the split is made in the folder, a blank pane beside the tab.
    func testAddSplitViewOnATabInAFolderMakesTheSplitInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        f.model.selectTab(t.wiki.id)
        f.model.addSplitView(orientation: .horizontal)
        let split = try XCTUnwrap(f.store.splitContaining(tabID: t.wiki.id)?.split, "no split was made (the blank tab was closed again)")
        XCTAssertEqual(split.tabs.count, 2)
        XCTAssertEqual(split.tabs.first?.id, t.wiki.id)
        XCTAssertEqual(split.tabs.last?.url.absoluteString, "about:blank")
        XCTAssertEqual(f.inFolder, [f.kept.id, split.id, t.news.id], "in the folder, where Wiki was")
        XCTAssertEqual(f.pinned, [f.folder.id], "no blank tab left at the end of Pinned")
        XCTAssertEqual(f.store.selectedItemID(in: f.window), split.id)
        XCTAssertEqual(split.orientation, .horizontal)
    }

    /// The selection's Open in Split View, and a tab's Split with Current Tab.
    func testTheSplitMenusMakeASplitInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        XCTAssertTrue(f.model.canOpenInSplitView([f.kept.id, t.news.id]))
        f.model.openInSplitView([f.kept.id, t.news.id])
        let opened = try XCTUnwrap(f.store.splitContaining(tabID: f.kept.id)?.split)
        XCTAssertEqual(opened.tabs.map(\.id), [f.kept.id, t.news.id])
        XCTAssertEqual(f.inFolder, [opened.id, t.wiki.id])
        XCTAssertEqual(f.store.selectedItemID(in: f.window), opened.id)

        // Wiki is on show in the folder; Maps (Today) is split with it from its menu.
        f.model.selectTab(t.wiki.id)
        XCTAssertTrue(f.model.canSplitWithSelectedTab(f.maps.id))
        f.model.splitWithSelectedTab(f.maps.id)
        let made = try XCTUnwrap(f.store.splitContaining(tabID: t.wiki.id)?.split)
        XCTAssertEqual(made.tabs.map(\.id), [t.wiki.id, f.maps.id])
        XCTAssertEqual(f.inFolder, [opened.id, made.id])
        XCTAssertEqual(f.pinned, [f.folder.id])
        XCTAssertEqual(f.today, [f.split.id])
    }

    /// Close Pane and Separate All Tabs on a split made in a folder: the tabs stay in the folder.
    func testClosingAPaneAndSeparatingLeaveTheTabsInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        f.model.openInSplitView([t.wiki.id, t.news.id])
        let first = try XCTUnwrap(f.store.splitContaining(tabID: t.wiki.id)?.split)
        XCTAssertEqual(f.inFolder, [f.kept.id, first.id])
        f.model.unsplit(first.id)
        XCTAssertNil(f.store.split(withID: first.id))
        XCTAssertEqual(f.inFolder, [f.kept.id, t.wiki.id, t.news.id], "both tabs in the folder again")
        XCTAssertEqual(f.pinned, [f.folder.id])

        f.model.openInSplitView([f.kept.id, t.wiki.id])
        let second = try XCTUnwrap(f.store.splitContaining(tabID: f.kept.id)?.split)
        f.model.closeTab(t.wiki.id)
        XCTAssertNil(f.store.split(withID: second.id))
        XCTAssertEqual(f.inFolder, [f.kept.id, t.news.id], "the tab left is in the folder, not at the top of Pinned")
        XCTAssertEqual(f.pinned, [f.folder.id])
        XCTAssertNil(f.store.tab(withID: t.wiki.id))
    }

    // MARK: - Security: one profile per split, no private tab

    /// Security, 2026-12-03 (condition 1). A tab of another profile held on the middle of a tab in a
    /// folder makes no split: the drop is a move beside the row, and that asks first, as Move to Space does.
    func testAnotherProfilesTabHeldOnATabInAFolderAsksAndMakesNoSplit() throws {
        let f = try makeFixture()
        let home = try XCTUnwrap(f.store.space(withID: f.space)?.profileID)
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let workWindow = SidebarWindowID()
        f.store.registerWindow(workWindow, spaceID: workSpace)
        try withSidebar(f) { host, window in
            f.model.beginSidebarDrag(report.id, in: workWindow)
            let board = sidebarDrag(of: report.id)
            try enter(board, at: point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space)), host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            _ = try drop(board, at: point(.middle, of: try frame(of: .item(f.kept.id), in: host, space: f.space)), host: host, window: window)

            XCTAssertNil(f.store.splitContaining(tabID: f.kept.id), "no split with another profile's tab")
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
            XCTAssertEqual(f.store.spaceContaining(tabID: report.id), workSpace, "nothing moves before the answer")
            XCTAssertEqual(f.inFolder, [f.kept.id])
            let pending = try XCTUnwrap(f.model.pendingProfileMove, "another profile: asked first")
            XCTAssertEqual(pending.ids, [report.id])
            XCTAssertEqual(pending.spaceID, f.space)
            guard case .beside(f.kept.id, _)? = pending.placement else { return XCTFail("\(String(describing: pending.placement))") }

            // Said yes: it is a tab of the folder, in this profile now, and still no pane.
            f.model.confirmProfileMove()
            XCTAssertEqual(f.store.parent(of: report.id), .folder(f.folder.id))
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
            XCTAssertNil(f.store.splitContaining(tabID: f.kept.id))
            XCTAssertEqual(f.store.profileID(ofTab: report.id), home)
        }
    }

    /// The same drag onto a split that sits in a folder: the split takes no pane from another profile.
    func testAnotherProfilesTabHeldOnASplitInAFolderJoinsNoSplit() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let workWindow = SidebarWindowID()
        f.store.registerWindow(workWindow, spaceID: workSpace)
        try withSidebar(f) { host, window in
            f.model.beginSidebarDrag(report.id, in: workWindow)
            let board = sidebarDrag(of: report.id)
            try enter(board, at: point(.middle, of: try frame(of: .item(f.split.id), in: host, space: f.space)), host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            _ = try drop(board, at: point(.middle, of: try frame(of: .item(f.split.id), in: host, space: f.space)), host: host, window: window)
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id, f.c.id], "its panes are as they were")
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
            XCTAssertEqual(f.store.spaceContaining(tabID: report.id), workSpace)
            XCTAssertNotNil(f.model.pendingProfileMove, "a move beside the split, asked first")
        }
        f.model.pendingProfileMove = nil
        // The commands refuse it outright.
        f.model.combineIntoSplit(report.id, onto: f.split.id)
        f.model.addTabs([report.id], toSplit: f.split.id)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.count, 3)
        f.model.selectSplit(f.split.id)
        XCTAssertFalse(f.model.canSplitWithSelectedTab(report.id))
        f.model.splitWithSelectedTab(report.id)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.count, 3)
        XCTAssertEqual(f.store.spaceContaining(tabID: report.id), workSpace)
    }

    /// A split dropped into a folder of another profile's space asks first; said yes, every pane is that profile's.
    func testASplitMovedIntoAnotherProfilesFolderAsksAndGoesWhole() throws {
        let f = try makeFixture()
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let workFolder = try XCTUnwrap(f.store.createFolder(title: "Reports", in: workSpace))
        f.model.moveItem(f.split.id, intoFolder: workFolder.id)
        XCTAssertEqual(f.model.pendingProfileMove, SidebarProfileMove(ids: [f.split.id], spaceID: workSpace, placement: .intoFolder(workFolder.id)))
        XCTAssertEqual(f.today, [f.maps.id, f.split.id], "nothing moves before the answer")
        f.model.confirmProfileMove()
        XCTAssertEqual(f.store.folder(withID: workFolder.id)?.children.map(\.id), [f.split.id])
        XCTAssertEqual(Set([f.a, f.b, f.c].map { f.store.profileID(ofTab: $0.id) }), [work.id], "one profile, every pane")
    }

    /// Security, 2026-12-03 (condition 2). A private window's tab is no row of the sidebar: a drag that
    /// carries its id makes no split and no row, on a folder's tab, on a folder's split or on the folder.
    func testAPrivateTabNeverBecomesAPane() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        let privateWindow = f.model.openPrivateWindow()
        let privateTab = try XCTUnwrap(privateWindow.tabs.first).id
        XCTAssertNil(f.store.tab(withID: privateTab), "a private tab is not in the sidebar's store")
        let before = f.store.makeSnapshot()

        try withSidebar(f) { host, window in
            for target in [f.kept.id, f.folder.id, t.wiki.id] {
                let board = sidebarDrag(of: privateTab)
                let middle = point(.middle, of: try frame(of: .item(target), in: host, space: f.space))
                if let view = destination(in: host, at: middle, for: board) {
                    _ = view.draggingEntered(OfferedDrag(pasteboard: board, location: middle, window: window))
                    RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
                    _ = try drop(board, at: point(.middle, of: try frame(of: .item(target), in: host, space: f.space)), host: host, window: window)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                settle(host)
            }
        }
        // The commands, with the private tab's id.
        f.model.combineIntoSplit(privateTab, onto: f.kept.id)
        f.model.combineIntoSplit(privateTab, onto: f.split.id)
        f.model.addTabs([privateTab], toSplit: f.split.id)
        f.model.openInSplitView([f.kept.id, privateTab])
        f.model.stackDraggedRows([privateTab, t.news.id], onto: f.kept.id)
        f.model.moveItem(privateTab, intoFolder: f.folder.id)
        f.model.selectTab(f.kept.id)
        XCTAssertFalse(f.model.canSplitWithSelectedTab(privateTab))
        f.model.splitWithSelectedTab(privateTab)

        let after = f.store.makeSnapshot()
        XCTAssertEqual(after.splitsByID, before.splitsByID, "no split was made or changed")
        XCTAssertEqual(after.foldersByID, before.foldersByID)
        XCTAssertEqual(after.spaceContainers, before.spaceContainers)
        XCTAssertNil(f.store.tab(withID: privateTab))
        XCTAssertNil(f.store.splitContaining(tabID: privateTab))
        XCTAssertEqual(privateWindow.tabs.map(\.id), [privateTab], "and the private window keeps its tab")
    }

    /// Add Split View while a private window has the keys never takes the private tab as a pane.
    func testAddSplitViewWithAPrivateWindowKeyTakesNoPrivateTab() throws {
        let f = try makeFixture()
        f.model.selectTab(f.kept.id)
        let privateWindow = f.model.openPrivateWindow()
        let privateTabs = privateWindow.tabs.map(\.id)
        f.model.privateWindowBecameKey(privateWindow.id)
        f.model.addSplitView(orientation: .horizontal)
        XCTAssertEqual(privateWindow.tabs.map(\.id), privateTabs, "the private window's tabs are as they were")
        let panes = f.store.makeSnapshot().splitsByID.values.flatMap { $0.tabs.map(\.id) }
        XCTAssertTrue(Set(panes).isDisjoint(with: privateTabs), "no pane is a private tab")
    }

    // MARK: - The commands

    /// Move to Folder ▸ foo on the split's row, with the folder closed.
    func testMoveToFolderTakesASplit() throws {
        let f = try makeFixture()
        f.store.setFolderExpanded(f.folder.id, false)
        f.model.selectSplit(f.split.id, focusTabID: f.b.id)
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id])
        XCTAssertTrue(f.store.isFolderExpanded(f.folder.id), "the folder opens")
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id, "the split on show stays on show")
        XCTAssertEqual(f.store.selectedTabID, f.b.id)
        XCTAssertNil(f.model.pendingProfileMove)

        // Out of Folder: the end of Pinned. Unpin: the top of Today.
        f.model.moveItem(f.split.id, to: .section(spaceID: f.space, section: .pinned), index: f.store.content(for: f.space).pinned.count)
        XCTAssertEqual(f.pinned, [f.folder.id, f.split.id])
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.model.moveItem(f.split.id, to: .section(spaceID: f.space, section: .unpinned), index: 0)
        XCTAssertEqual(f.today, [f.split.id, f.maps.id])
        XCTAssertEqual(f.inFolder, [f.kept.id])
    }

    /// The selection's Move to Folder: a split with a tab.
    func testMoveToFolderTakesASelectionWithASplit() throws {
        let f = try makeFixture()
        f.model.moveItems([f.maps.id, f.split.id], intoFolder: f.folder.id)
        XCTAssertEqual(f.inFolder, [f.kept.id, f.maps.id, f.split.id])
        XCTAssertEqual(f.today, [])
    }

    /// The pages of a split in a folder are on show, both panes, when the split is selected.
    func testASplitInAFolderShowsItsPanes() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.model.selectSplit(f.split.id, focusTabID: f.c.id)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        XCTAssertEqual(f.store.selectedTabID, f.c.id)
        let profile = try XCTUnwrap(f.store.space(withID: f.space)?.profileID)
        for pane in [f.a, f.b, f.c] {
            XCTAssertNotNil(f.model.engineHost.engine(forTabID: pane.id, profileID: profile), "\(pane.title) has its page")
        }
    }

    /// Add Tab to Split View on a split in a folder: the new pane joins it there.
    func testAddTabToSplitViewAddsAPaneToASplitInAFolder() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.model.addBlankPane(to: f.split.id)
        let split = try XCTUnwrap(f.store.split(withID: f.split.id))
        XCTAssertEqual(split.tabs.count, 4)
        XCTAssertEqual(Array(split.tabs.map(\.id).prefix(3)), [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id], "the split stayed in the folder, with the new pane in it")
        XCTAssertEqual(f.pinned, [f.folder.id], "no stray tab at the end of Pinned")
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        XCTAssertEqual(f.store.selectedTabID, split.tabs.last?.id, "the new pane has the focus")
    }

    /// Close This Folder: the split's pages go, as the folder's tabs' do, and the split stays in the folder.
    func testCloseThisFolderUnloadsItsSplitsPanes() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.model.selectTab(f.kept.id)
        f.model.selectSplit(f.split.id)
        XCTAssertTrue(f.model.canUnloadTab(f.a.id))
        XCTAssertTrue(f.model.folderHoldsOpenTab(f.folder.id))

        f.model.closeFolderTabs(f.folder.id)
        for tab in [f.kept, f.a, f.b, f.c] {
            XCTAssertFalse(f.model.canUnloadTab(tab.id), "\(tab.title) has no page left")
        }
        XCTAssertFalse(f.model.folderHoldsOpenTab(f.folder.id), "nothing left to close: the folder's dots go")
        XCTAssertEqual(f.inFolder, [f.kept.id, f.split.id], "the rows stay")
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id, f.c.id])
        XCTAssertTrue(f.model.canUnloadTab(f.maps.id) || f.store.selectedTabID != f.maps.id, "a tab outside the folder is left alone")
    }

    /// Delete Folder (and its tabs): the split's pages are released with the others.
    func testDeletingTheFolderReleasesItsSplitsPages() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.model.selectSplit(f.split.id)
        let profile = try XCTUnwrap(f.store.space(withID: f.space)?.profileID)
        XCTAssertNotNil(f.model.engineHost.engine(forTabID: f.a.id, profileID: profile))
        f.model.pendingDeletion = .folderAndContents(f.folder.id)
        XCTAssertEqual(f.model.pendingDeletionMessage.message, "4 tabs move to the Archive.", "the folder's tab and the split's three panes")
        f.model.pendingDeletion = nil
        f.model.deleteFolder(f.folder.id, keepingChildren: false)
        for pane in [f.a, f.b, f.c] {
            XCTAssertNil(f.model.engineHost.engine(forTabID: pane.id, profileID: profile))
            XCTAssertNil(f.store.tab(withID: pane.id))
        }
        XCTAssertEqual(f.pinned, [])
    }

    // MARK: - The list and the keyboard

    func testTheKeyboardStopsOnASplitInsideAnOpenFolder() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        try withSidebar(f) { host, _ in
            let controller = try list(in: host, space: f.space).controller
            let stops = controller.keyboardStops()
            let row = try XCTUnwrap(stops.rows.first { $0.id == f.split.id }, "the split's row is a stop")
            XCTAssertEqual(row.depth, 1)
            XCTAssertNil(row.isExpanded, "a split does not open")
            XCTAssertEqual(stops.step(.down, from: f.kept.id), .move(f.split.id))
            XCTAssertEqual(stops.step(.up, from: f.split.id), .move(f.kept.id))
            XCTAssertEqual(stops.step(.left, from: f.split.id), .move(f.folder.id))
            XCTAssertEqual(stops.step(.down, from: f.split.id), .move(f.maps.id), "then on to Today")

            // Return on it shows the split.
            f.model.openSidebarRow(f.split.id)
            XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        }
    }

    /// A closed folder shows its split only while the split is on show, as it shows a selected tab.
    func testAClosedFolderShowsItsSplitOnlyWhileItIsOnShow() throws {
        let f = try makeFixture()
        f.model.moveItem(f.split.id, intoFolder: f.folder.id)
        f.store.setFolderExpanded(f.folder.id, false)
        try withSidebar(f) { host, _ in
            XCTAssertEqual(f.store.selectedItemID(in: f.window), f.maps.id)
            XCTAssertFalse(try list(in: host, space: f.space).controller.rows.contains { $0.id == .item(f.split.id) })

            f.model.selectSplit(f.split.id)
            f.store.setFolderExpanded(f.folder.id, false)
            settle(host)
            let rows = try list(in: host, space: f.space).controller.rows.map(\.id)
            let folderAt = try XCTUnwrap(rows.firstIndex(of: .item(f.folder.id)))
            XCTAssertEqual(rows[folderAt + 1], .item(f.split.id), "under its closed folder")
            XCTAssertFalse(rows.contains(.item(f.kept.id)))
        }
    }
}
