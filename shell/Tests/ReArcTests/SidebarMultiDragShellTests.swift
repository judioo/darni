import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A drag of several selected rows and ⌃⇧-click's deselect (owner,
/// 2026-12-02, after Finder). Everything here runs with no screen: sidebars
/// are laid out in windows that are never on screen, drags are offered to
/// the real drop targets directly (`SidebarDropHarness`), and a click is an
/// event handed to the list, never posted.
@MainActor
final class SidebarMultiDragShellTests: XCTestCase, SidebarDropHarness {
    private func url(_ host: String) -> URL { URL(string: "https://\(host).test/")! }

    var pasteboards: [NSPasteboard] = []

    override func tearDown() {
        pasteboards.forEach { $0.releaseGlobally() }
        pasteboards = []
        super.tearDown()
    }

    private struct Fixture {
        let model: BrowserViewModel
        let store: SidebarStore
        /// The key window, on Engage: drags begin here.
        let right = SidebarWindowID()
        /// The other window, on Personal.
        let left = SidebarWindowID()
        let engage: Space.ID
        let personal: Space.ID
        /// Engage's Today, top to bottom: Maps, Docs, Mail, Notes. Maps is on show.
        let maps: SidebarModel.Tab, docs: SidebarModel.Tab, mail: SidebarModel.Tab, notes: SidebarModel.Tab
        /// Personal's Today: Welcome, News.
        let welcome: SidebarModel.Tab, news: SidebarModel.Tab
    }

    private func makeFixture() -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        let engage = store.activeSpaceID
        let personal = store.addSpace(name: "Personal").id
        func tabs(_ titles: [String], in space: Space.ID) -> [SidebarModel.Tab] {
            let added = titles.map { store.addTab(kind: .today, title: $0, url: url("tab-\(UUID().uuidString.prefix(8))"), in: space) }
            let order = store.outlineOrder(in: space)
            let sorted = added.sorted { order.firstIndex(of: $0.id)! < order.firstIndex(of: $1.id)! }
            for (tab, title) in zip(sorted, titles) { store.updateTab(tab.id, title: title) }
            return sorted.map { store.tab(withID: $0.id)! }
        }
        let e = tabs(["Maps", "Docs", "Mail", "Notes"], in: engage)
        let p = tabs(["Welcome", "News"], in: personal)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-multidrag-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-multidrag-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-multidrag-links-\(UUID().uuidString)")!
        model.sidebarWidth = 228
        let f = Fixture(model: model, store: store, engage: engage, personal: personal,
                        maps: e[0], docs: e[1], mail: e[2], notes: e[3], welcome: p[0], news: p[1])
        store.registerWindow(f.right, spaceID: engage)
        store.registerWindow(f.left, spaceID: personal)
        store.windowBecameKey(f.right)
        model.selectTab(f.maps.id)
        return f
    }

    private func today(_ f: Fixture, _ space: Space.ID) -> [UUID] { f.store.outline(for: space).today.map(\.id) }
    private func pinned(_ f: Fixture, _ space: Space.ID) -> [UUID] { f.store.outline(for: space).pinned.map(\.id) }

    /// Maps (on show) and Mail selected, Docs between them unselected.
    private func selectMapsAndMail(_ f: Fixture) {
        XCTAssertTrue(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: .command))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
    }

    // MARK: - Clicks: ⌃⇧ deselects, ⌘ toggles, a plain click clears

    func testControlShiftClickDeselectsOneRowKeepsTheRestAndShowsNoPage() {
        let f = makeFixture()
        // The owner's recording: three rows selected, the middle one taken out.
        XCTAssertTrue(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: .shift))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.docs.id, f.mail.id])
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: [.control, .shift]))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
        XCTAssertEqual(f.store.selectedItemID(in: f.right), f.maps.id, "no page shown")

        // A row outside the selection: nothing changes, and the click is still not a plain one.
        XCTAssertTrue(f.model.handleSelectionClick(on: f.notes.id, in: f.right, modifiers: [.control, .shift]))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id], "not cleared")
        XCTAssertEqual(f.store.selectedItemID(in: f.right), f.maps.id)
        // The active row is the page on show: it stays, as with ⌘-click.
        XCTAssertTrue(f.model.handleSelectionClick(on: f.maps.id, in: f.right, modifiers: [.control, .shift]))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
        // The last other row out: no selection is left.
        XCTAssertTrue(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: [.control, .shift]))
        XCTAssertNil(f.store.multiSelection(in: f.right))
        XCTAssertFalse(f.model.handleControlShiftClick(on: f.mail.id, in: f.right), "no selection: ⌃⇧ is the ⌃-click it was (the row's menu)")
    }

    func testCommandClickStillTogglesAndAPlainClickStillClears() {
        let f = makeFixture()
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: .command))
        XCTAssertTrue(f.model.handleSelectionClick(on: f.notes.id, in: f.right, modifiers: .command))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.docs.id, f.notes.id])
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: .command))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.notes.id], "⌘ toggles a row out")
        XCTAssertFalse(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: []), "a plain click is the row's own")
        XCTAssertNil(f.store.multiSelection(in: f.right), "and it drops the selection")
        XCTAssertFalse(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: .control), "⌃ alone is a plain click here")
    }

    // MARK: - What a drag carries

    func testADragOfASelectedRowCarriesTheSelectionInSidebarOrder() {
        let f = makeFixture()
        // Selected bottom-up: Notes, then Docs.
        XCTAssertTrue(f.model.handleSelectionClick(on: f.notes.id, in: f.right, modifiers: .command))
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: .command))
        f.model.beginSidebarDrag(f.notes.id, in: f.right)
        XCTAssertEqual(f.model.sidebarDrag?.itemIDs, [f.maps.id, f.docs.id, f.notes.id], "sidebar order, not the order of the clicks")
        XCTAssertEqual(f.model.draggedSelection(f.notes.id), [f.maps.id, f.docs.id, f.notes.id])

        // The selection ends on the way (a held drag over another space's icon switches spaces): the drag keeps its rows.
        f.store.clearMultiSelection(in: f.right)
        XCTAssertEqual(f.model.draggedSelection(f.notes.id), [f.maps.id, f.docs.id, f.notes.id])
        f.model.endSidebarDrag()
        XCTAssertNil(f.model.draggedSelection(f.notes.id))
    }

    func testADragOfARowOutsideTheSelectionDropsItAndGoesAlone() {
        let f = makeFixture()
        selectMapsAndMail(f)
        f.model.beginSidebarDrag(f.docs.id, in: f.right)
        XCTAssertEqual(f.model.sidebarDrag?.itemIDs, [f.docs.id])
        XCTAssertNil(f.model.draggedSelection(f.docs.id))
        XCTAssertNil(f.store.multiSelection(in: f.right), "as in Finder: the row dragged is the one that counts")
        XCTAssertEqual(f.store.selectedItemID(in: f.right), f.maps.id, "no page changed")
    }

    func testThePagesSplitZonesAreOnlyForOneRow() {
        let f = makeFixture()
        f.model.beginSidebarDrag(f.docs.id, in: f.right)
        XCTAssertTrue(f.model.canDropToSplit(f.docs.id, in: f.right), "one tab: the page's edges split, as before")
        f.model.endSidebarDrag()
        selectMapsAndMail(f)
        f.model.beginSidebarDrag(f.mail.id, in: f.right)
        XCTAssertFalse(f.model.canDropToSplit(f.mail.id, in: f.right), "several rows: an edge takes one pane, so none is offered")
    }

    // MARK: - The drag's items (its picture) and the formation

    func testTheItemsStartAtEachRowWithTheDraggedRowFirst() {
        let leader = UUID(), above = UUID(), below = UUID(), unseen = UUID()
        let leaderFrame = CGRect(x: 0, y: 40, width: 200, height: 30)
        let frames = [above: CGRect(x: 0, y: 0, width: 200, height: 30), below: CGRect(x: 0, y: 120, width: 200, height: 30)]
        let items = SidebarMultiDragLayout.items(carrying: [above, leader, below, unseen], leader: leader, leaderFrame: leaderFrame, rowFrames: frames)
        XCTAssertEqual(items.map(\.id), [leader, above, below, unseen], "the dragged row first (the pasteboard's first item), then sidebar order")
        XCTAssertEqual(items.map(\.isLeader), [true, false, false, false])
        XCTAssertEqual(items.map(\.frame), [leaderFrame, frames[above]!, frames[below]!, leaderFrame],
                       "each from its own place; a row not laid out from the dragged row's")
        XCTAssertTrue(SidebarMultiDragLayout.items(carrying: [leader], leader: leader, leaderFrame: leaderFrame, rowFrames: [:]).isEmpty,
                      "one row: SwiftUI's own drag")
        XCTAssertTrue(SidebarMultiDragLayout.items(carrying: [above, below], leader: leader, leaderFrame: leaderFrame, rowFrames: frames).isEmpty)
        XCTAssertEqual(SidebarMultiDragLayout.formation, .stack)
    }

    func testTheListBuildsOneItemPerSelectedRowFromWhereItIs() throws {
        let f = makeFixture()
        selectMapsAndMail(f)
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.right), size: NSSize(width: 228, height: 700)) { host, _ in
            let (table, controller) = try list(in: host, space: f.engage)
            f.model.beginSidebarDrag(f.mail.id, in: f.right)
            settle(host)
            let mailRow = try XCTUnwrap(controller.rows.firstIndex { $0.id == .item(f.mail.id) })
            let mapsRow = try XCTUnwrap(controller.rows.firstIndex { $0.id == .item(f.maps.id) })
            let mailCell = try XCTUnwrap(table.view(atColumn: 0, row: mailRow, makeIfNecessary: false))
            // SwiftUI's own item for the row under the pointer.
            let original = NSDraggingItem(pasteboardWriter: SidebarDragPayload.pasteboardItem(for: f.mail.id))
            original.draggingFrame = mailCell.bounds
            let items = try XCTUnwrap(controller.multiDragItems(in: mailCell, original: [original]))
            XCTAssertEqual(items.count, 2, "one item per selected row: the count AppKit badges")
            XCTAssertTrue(items[0] === original, "the dragged row's item is SwiftUI's own, first")
            XCTAssertEqual(items[1].draggingFrame, mailCell.convert(table.rect(ofRow: mapsRow), from: table),
                           "Maps starts at its own row, two rows above")
            XCTAssertNotNil(items[1].imageComponents?.first?.contents, "with the row's picture")
            let writer = try XCTUnwrap(items[1].item as? NSPasteboardItem)
            XCTAssertEqual(writer.data(forType: SidebarDragPayload.pasteboardType), Data(f.maps.id.uuidString.utf8))
            XCTAssertNil(writer.string(forType: .string), "no row ids as text for other apps")

            f.model.endSidebarDrag()
            settle(host)
            f.model.beginSidebarDrag(f.docs.id, in: f.right)
            XCTAssertNil(controller.multiDragItems(in: mailCell, original: [original]), "one row: SwiftUI's items as they are")
        }
    }

    func testARowsPictureIsDrawnTheRightWayUp() throws {
        let view = FlippedView(frame: NSRect(x: 0, y: 0, width: 20, height: 10))
        view.wantsLayer = true
        let top = CALayer()
        top.backgroundColor = NSColor.red.cgColor
        top.frame = CGRect(x: 0, y: 0, width: 20, height: 5)
        view.layer?.addSublayer(top)
        let image = try XCTUnwrap(SidebarRowSnapshot.image(of: view))
        let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        let topPixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 1))
        let bottomPixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh - 2))
        XCTAssertGreaterThan(topPixel.alphaComponent, 0.9, "the red half is the view's top, and the picture's")
        XCTAssertLessThan(bottomPixel.alphaComponent, 0.1)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    // MARK: - ⌃⇧-click reaches the list before the row's menu

    func testControlShiftClickOnTheListIsTakenOnlyWithASelection() throws {
        let f = makeFixture()
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.right), size: NSSize(width: 228, height: 700)) { host, window in
            let (_, controller) = try list(in: host, space: f.engage)
            @MainActor func click(_ id: UUID, _ flags: NSEvent.ModifierFlags) throws -> Bool {
                let rect = try frame(of: .item(id), in: host, space: f.engage)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
                                                            modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                XCTAssertTrue(event.window === window)
                return controller.takesControlShiftClick(event)
            }
            XCTAssertFalse(try click(f.docs.id, [.control, .shift]), "no selection: the click goes on to the row's menu")
            XCTAssertTrue(f.model.handleSelectionClick(on: f.mail.id, in: f.right, modifiers: .shift))
            settle(host)
            XCTAssertTrue(try click(f.docs.id, [.control, .shift]), "taken: the row's menu does not open")
            XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
            XCTAssertTrue(try click(f.notes.id, [.control, .shift]), "a row outside: taken, and nothing changes")
            XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
            XCTAssertFalse(try click(f.mail.id, .control), "⌃ alone is the row's menu, as before")
            XCTAssertFalse(try click(f.mail.id, [.control, .shift, .command]))
            XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [f.maps.id, f.mail.id])
            XCTAssertEqual(f.store.selectedItemID(in: f.right), f.maps.id)
        }
    }

    // MARK: - The real drop targets

    private func withBothSidebars(_ f: Fixture, _ body: (_ right: NSView, _ rightWindow: NSWindow, _ left: NSView, _ leftWindow: NSWindow) throws -> Void) throws {
        let size = NSSize(width: 228, height: 700)
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.right), size: size) { right, rightWindow in
            try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.left), size: size) { left, leftWindow in
                try body(right, rightWindow, left, leftWindow)
            }
        }
    }

    func testRowsApartDroppedInAnotherWindowLandTogether() throws {
        let f = makeFixture()
        selectMapsAndMail(f)
        try withBothSidebars(f) { right, _, left, leftWindow in
            f.model.sidebarDragBinding(in: f.right).wrappedValue = f.mail.id
            settle(right)
            let board = sidebarDrag(of: [f.mail.id, f.maps.id])
            let place = point(.after, of: try frame(of: .item(f.welcome.id), in: left, space: f.personal))
            try enter(board, at: place, host: left, window: leftWindow)
            let result = try drop(board, at: point(.after, of: try frame(of: .item(f.welcome.id), in: left, space: f.personal)),
                                  host: left, window: leftWindow)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f, f.personal), [f.welcome.id, f.maps.id, f.mail.id, f.news.id], "adjacent now, in sidebar order")
            XCTAssertEqual(today(f, f.engage), [f.docs.id, f.notes.id])
            XCTAssertNil(f.model.sidebarDrag)
        }
    }

    /// The on-screen script of 2026-12-03 (`rseq.sh`) on the real drop
    /// targets: three rows go from the right window into the left one, one
    /// at a time, then eight drops inside the left window, each on a row's
    /// upper or lower edge. On screen three of the eight landed a row off or
    /// at the end of the section: `LexoRank.between` had given two rows one
    /// rank, and a drop between them went below both.
    func testSingleRowsDroppedOneAfterAnotherAcrossAndInsideAWindowEachLandWhereAimed() throws {
        let f = makeFixture()
        try withBothSidebars(f) { right, _, left, leftWindow in
            @MainActor func title(_ id: UUID) -> String { f.store.tab(withID: id)?.title ?? "?" }
            @MainActor func order() -> [String] { today(f, f.personal).map(title) }
            let ids = Dictionary(uniqueKeysWithValues: [f.maps, f.docs, f.mail, f.notes, f.welcome, f.news].map { ($0.title, $0.id) })
            @MainActor func profile(of name: String) -> Profile.ID? {
                f.store.spaceContaining(entryID: ids[name]!).flatMap { f.store.space(withID: $0)?.profileID }
            }
            @MainActor func dropRow(_ name: String, _ part: SidebarDropPart, of target: String, fromRight: Bool, _ label: String) throws {
                var want = order().filter { $0 != name }
                let index = try XCTUnwrap(want.firstIndex(of: target), label)
                want.insert(name, at: part == .after ? index + 1 : index)
                // Where the drop was checked for: the target's container and its profile (security, 2026-12-03).
                let container = try XCTUnwrap(f.store.parent(of: ids[target]!), label)
                let owner = try XCTUnwrap(profile(of: target), label)
                f.model.sidebarDragBinding(in: fromRight ? f.right : f.left).wrappedValue = ids[name]
                settle(fromRight ? right : left)
                let board = sidebarDrag(of: [ids[name]!])
                let place = point(part, of: try frame(of: .item(ids[target]!), in: left, space: f.personal))
                if fromRight { try enter(board, at: place, host: left, window: leftWindow) }
                let result = try drop(board, at: point(part, of: try frame(of: .item(ids[target]!), in: left, space: f.personal)),
                                      host: left, window: leftWindow)
                XCTAssertTrue(result.performed, label)
                XCTAssertEqual(order(), want, "\(label): \(name) \(part == .after ? "below" : "above") \(target)")
                XCTAssertNil(f.model.sidebarDrag, label)
                // Wherever in the list a rank puts the row, it is the list the drop was aimed at, in that profile.
                XCTAssertEqual(f.store.parent(of: ids[name]!), container, "\(label): \(name) is in the container of \(target)")
                XCTAssertEqual(f.store.parent(of: ids[target]!), container, "\(label): \(target) stayed where it was")
                XCTAssertEqual(profile(of: name), owner, "\(label): \(name) is in the profile of \(target)")
                let ranks = f.store.content(for: f.personal).today.map(f.store.rank(of:))
                XCTAssertEqual(Set(ranks).count, ranks.count, "\(label): no two rows share a rank \(ranks)")
            }
            try dropRow("Docs", .after, of: "Welcome", fromRight: true, "X1")
            try dropRow("Mail", .after, of: "Docs", fromRight: true, "X2")
            try dropRow("Notes", .after, of: "Mail", fromRight: true, "X3")
            XCTAssertEqual(order(), ["Welcome", "Docs", "Mail", "Notes", "News"])
            XCTAssertEqual(today(f, f.engage), [f.maps.id])
            // The script's own picks: the n-th row onto the m-th, a negative place counted from the end.
            let steps: [(Int, Int, SidebarDropPart)] = [(3, 5, .after), (-1, -2, .before), (2, 3, .after), (2, 4, .after),
                                                        (-1, 2, .before), (1, 3, .after), (4, 2, .before), (2, -1, .before)]
            for (number, step) in steps.enumerated() {
                let rows = order()
                func at(_ place: Int) -> String { place > 0 ? rows[place - 1] : rows[rows.count + place] }
                try dropRow(at(step.0), step.2, of: at(step.1), fromRight: false, "P\(number + 1)")
            }
        }
    }

    func testRowsDroppedBesideOneOfThemComeTogetherThere() throws {
        let f = makeFixture()
        selectMapsAndMail(f)
        try withBothSidebars(f) { right, rightWindow, _, _ in
            // Maps dragged down onto Mail, the other selected row: Maps comes down to it.
            f.model.sidebarDragBinding(in: f.right).wrappedValue = f.maps.id
            settle(right)
            let board = sidebarDrag(of: [f.maps.id, f.mail.id])
            let result = try drop(board, at: point(.after, of: try frame(of: .item(f.mail.id), in: right, space: f.engage)),
                                  host: right, window: rightWindow)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f, f.engage), [f.docs.id, f.maps.id, f.mail.id, f.notes.id])
        }
    }

    /// A split goes into a folder with the tabs dragged with it since 2026-12-03
    /// (the owner's report on Darni Preview 1953); before, it stayed in Today.
    func testAMixedSelectionDroppedIntoAFolderTakesItsSplit() throws {
        let f = makeFixture()
        let folder = try XCTUnwrap(f.store.createFolder(title: "Work", in: f.engage))
        let split = try XCTUnwrap(f.store.split(selection: [f.mail.id, f.notes.id]))
        f.model.selectTab(f.maps.id)
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: .command))
        XCTAssertTrue(f.model.handleSelectionClick(on: split.id, in: f.right, modifiers: .command))
        try withBothSidebars(f) { right, rightWindow, _, _ in
            f.model.sidebarDragBinding(in: f.right).wrappedValue = f.docs.id
            settle(right)
            let board = sidebarDrag(of: [f.docs.id, f.maps.id, split.id])
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(folder.id), in: right, space: f.engage)),
                                  host: right, window: rightWindow)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.store.folder(withID: folder.id)?.children.map(\.id), [f.maps.id, f.docs.id, split.id],
                           "the tabs and the split went in, in sidebar order")
            XCTAssertEqual(today(f, f.engage), [], "nothing snapped back")
            XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.id), [f.mail.id, f.notes.id])
            XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.kind), [.pinned, .pinned])
        }
    }

    /// The same selection dropped beside a row that is inside a folder lands in the folder, whole.
    func testAMixedSelectionDroppedBesideARowInAFolderTakesItsSplit() throws {
        let f = makeFixture()
        let kept = f.store.addTab(kind: .pinned, title: "Kept", url: url("kept"), in: f.engage)
        let folder = try XCTUnwrap(f.store.createFolder(title: "Work", in: f.engage, containing: [kept.id]))
        let split = try XCTUnwrap(f.store.split(selection: [f.mail.id, f.notes.id]))
        f.model.selectTab(f.maps.id)
        XCTAssertTrue(f.model.handleSelectionClick(on: split.id, in: f.right, modifiers: .command))
        try withBothSidebars(f) { right, rightWindow, _, _ in
            f.model.sidebarDragBinding(in: f.right).wrappedValue = split.id
            settle(right)
            let board = sidebarDrag(of: [split.id, f.maps.id])
            let result = try drop(board, at: point(.after, of: try frame(of: .item(kept.id), in: right, space: f.engage)),
                                  host: right, window: rightWindow)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.store.folder(withID: folder.id)?.children.map(\.id), [kept.id, f.maps.id, split.id])
            XCTAssertEqual(today(f, f.engage), [f.docs.id])
        }
    }

    func testAnotherWindowsFavoritesTakeOnlyTheSelectionsTabs() throws {
        let f = makeFixture()
        let profile = try XCTUnwrap(f.store.space(withID: f.personal)?.profileID)
        let split = try XCTUnwrap(f.store.split(selection: [f.mail.id, f.notes.id]))
        f.model.selectTab(f.maps.id)
        XCTAssertTrue(f.model.handleSelectionClick(on: split.id, in: f.right, modifiers: .command))
        XCTAssertTrue(f.model.handleSelectionClick(on: f.docs.id, in: f.right, modifiers: .command))
        try withBothSidebars(f) { _, _, left, leftWindow in
            f.model.beginSidebarDrag(f.docs.id, in: f.right)
            let board = sidebarDrag(of: [f.docs.id, f.maps.id, split.id])
            try enter(board, at: point(.middle, of: try frame(of: .item(f.welcome.id), in: left, space: f.personal)), host: left, window: leftWindow)
            let strip = try XCTUnwrap(try targets(in: left, space: f.personal, above: true).max { $0.width * $0.height < $1.width * $1.height })
            let result = try drop(board, at: NSPoint(x: strip.midX, y: strip.midY), host: left, window: leftWindow)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.store.favorites(in: profile).map(\.id), [f.maps.id, f.docs.id])
            XCTAssertEqual(today(f, f.engage), [split.id], "the split stayed where it was")
        }
    }

    func testFavoritesRefuseASelectionWithNoPlainTab() throws {
        let f = makeFixture()
        let profile = try XCTUnwrap(f.store.space(withID: f.personal)?.profileID)
        let folder = try XCTUnwrap(f.store.createFolder(title: "Work", in: f.engage))
        let split = try XCTUnwrap(f.store.split(selection: [f.mail.id, f.notes.id]))
        f.model.selectSplit(split.id)
        XCTAssertTrue(f.model.handleSelectionClick(on: folder.id, in: f.right, modifiers: .command))
        XCTAssertEqual(f.store.multiSelectedIDs(in: f.right), [folder.id, split.id])
        try withBothSidebars(f) { _, _, left, leftWindow in
            f.model.beginSidebarDrag(split.id, in: f.right)
            XCTAssertFalse(f.model.canDropOnFavorites(split.id, of: profile))
            let board = sidebarDrag(of: [split.id, folder.id])
            try enter(board, at: point(.middle, of: try frame(of: .item(f.welcome.id), in: left, space: f.personal)), host: left, window: leftWindow)
            let strip = try XCTUnwrap(try targets(in: left, space: f.personal, above: true).max { $0.width * $0.height < $1.width * $1.height })
            let result = try drop(board, at: NSPoint(x: strip.midX, y: strip.midY), host: left, window: leftWindow)
            XCTAssertFalse(result.performed, "refused, not accepted and then dropped")
            XCTAssertTrue(f.store.favorites(in: profile).isEmpty)
            XCTAssertEqual(pinned(f, f.engage), [folder.id])
        }
    }

    func testASelectionDroppedOnASpaceIconMovesThere() throws {
        let f = makeFixture()
        selectMapsAndMail(f)
        try withBothSidebars(f) { _, _, left, leftWindow in
            let icons = try targets(in: left, space: f.personal, above: false)
            let personalIcon = try XCTUnwrap(icons.last)
            f.model.beginSidebarDrag(f.mail.id, in: f.right)
            let result = try drop(sidebarDrag(of: [f.mail.id, f.maps.id]), at: NSPoint(x: personalIcon.midX, y: personalIcon.midY),
                                  host: left, window: leftWindow)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f, f.personal), [f.maps.id, f.mail.id, f.welcome.id, f.news.id], "together, in order, at the top of Today")
            XCTAssertEqual(today(f, f.engage), [f.docs.id, f.notes.id])
        }
    }

    func testSeveralTabsHeldOnATabsMiddleStackIntoASplit() throws {
        let f = makeFixture()
        selectMapsAndMail(f)
        try withBothSidebars(f) { right, rightWindow, _, _ in
            f.model.sidebarDragBinding(in: f.right).wrappedValue = f.mail.id
            settle(right)
            let board = sidebarDrag(of: [f.mail.id, f.maps.id])
            let middle = point(.middle, of: try frame(of: .item(f.notes.id), in: right, space: f.engage))
            try enter(board, at: middle, host: right, window: rightWindow)
            // Stacking waits for the pointer to rest on the row's middle (`SidebarGroupingDwell`).
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.notes.id), in: right, space: f.engage)),
                                  host: right, window: rightWindow)
            XCTAssertTrue(result.performed)
            let split = try XCTUnwrap(f.store.splitContaining(tabID: f.notes.id)?.split)
            XCTAssertEqual(split.tabs.map(\.id), [f.notes.id, f.maps.id, f.mail.id], "the tab first, then the rows in sidebar order")
            XCTAssertEqual(today(f, f.engage), [f.docs.id, split.id])
        }
    }
}
