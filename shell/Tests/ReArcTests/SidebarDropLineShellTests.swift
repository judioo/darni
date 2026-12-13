import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The sidebar's drop line (owner, 2026-12-13): a dragged row lands where
/// the line is, the line is where the pointer is among the rows, and the
/// first and the last place of a section are easy to hit. Everything runs
/// with no screen: the sidebar is laid out in a window that is never on
/// screen and drags are offered to its real drop targets
/// (`SidebarDropHarness`), the list's own drop area among them.
@MainActor
final class SidebarDropLineShellTests: XCTestCase, SidebarDropHarness {
    private func url(_ host: String) -> URL { URL(string: "https://\(host).test/")! }

    var pasteboards: [NSPasteboard] = []

    override func tearDown() {
        pasteboards.forEach { $0.releaseGlobally() }
        pasteboards = []
        MainActor.assumeIsolated { _ = SidebarGroupingDwell.isReady(over: nil) }
        super.tearDown()
    }

    // MARK: - A sidebar

    private struct Fixture {
        let model: BrowserViewModel
        let store: SidebarStore
        /// The key window, on Engage: drags begin here.
        let window = SidebarWindowID()
        let engage: Space.ID
        /// Engage's Pinned, top to bottom: Pin, the folder Work holding Kept and Spare.
        let pin: SidebarModel.Tab, folder: SidebarFolder, kept: SidebarModel.Tab, spare: SidebarModel.Tab
        /// Engage's Today, top to bottom: Maps, Docs, Mail, Notes. Maps is on show.
        let maps: SidebarModel.Tab, docs: SidebarModel.Tab, mail: SidebarModel.Tab, notes: SidebarModel.Tab
    }

    private func makeFixture(pinned: Bool = true, newTabs: NewTabPosition = .top) throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        let engage = store.activeSpaceID
        func tabs(_ titles: [String]) -> [SidebarModel.Tab] {
            let added = titles.map { store.addTab(kind: .today, title: $0, url: url("tab-\(UUID().uuidString.prefix(8))"), in: engage) }
            let order = store.outlineOrder(in: engage)
            let sorted = added.sorted { order.firstIndex(of: $0.id)! < order.firstIndex(of: $1.id)! }
            for (tab, title) in zip(sorted, titles) { store.updateTab(tab.id, title: title) }
            return sorted.map { store.tab(withID: $0.id)! }
        }
        let today = tabs(["Maps", "Docs", "Mail", "Notes"])
        // With `pinned` false the Pinned section is empty: these rows are then not in the store.
        var pin = SidebarModel.Tab(kind: .pinned, title: "Pin", url: url("pin"))
        var kept = SidebarModel.Tab(kind: .pinned, title: "Kept", url: url("kept"))
        var spare = SidebarModel.Tab(kind: .pinned, title: "Spare", url: url("spare"))
        var folder = SidebarFolder(title: "Work")
        if pinned {
            pin = store.addTab(kind: .pinned, title: "Pin", url: url("pin"), in: engage)
            kept = store.addTab(kind: .pinned, title: "Kept", url: url("kept"), in: engage)
            spare = store.addTab(kind: .pinned, title: "Spare", url: url("spare"), in: engage)
            folder = try XCTUnwrap(store.createFolder(title: "Work", in: engage, containing: [kept.id, spare.id]))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-dropline-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-dropline-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-dropline-links-\(UUID().uuidString)")!
        model.sidebarWidth = 228
        // Set here, whatever this Mac's own setting is; the fixture's own defaults keep it.
        model.newTabPosition = newTabs
        let f = Fixture(model: model, store: store, engage: engage, pin: pin, folder: folder, kept: kept, spare: spare,
                        maps: today[0], docs: today[1], mail: today[2], notes: today[3])
        store.registerWindow(f.window, spaceID: engage)
        store.windowBecameKey(f.window)
        model.selectTab(f.maps.id)
        if pinned {
            XCTAssertEqual(self.pinned(f), [pin.id, folder.id])
            XCTAssertEqual(store.entries(in: .folder(folder.id)).map(\.id), [kept.id, spare.id])
            XCTAssertTrue(store.isFolderExpanded(folder.id))
        } else {
            XCTAssertEqual(self.pinned(f), [])
        }
        XCTAssertEqual(self.today(f), today.map(\.id))
        return f
    }

    private func today(_ f: Fixture) -> [UUID] { f.store.outline(for: f.engage).today.map(\.id) }
    private func pinned(_ f: Fixture) -> [UUID] { f.store.outline(for: f.engage).pinned.map(\.id) }
    private func inFolder(_ f: Fixture) -> [UUID] { f.store.entries(in: .folder(f.folder.id)).map(\.id) }

    /// The hosted sidebar of the fixture's window, with its list.
    private struct Hosted {
        let host: NSView
        let window: NSWindow
        let table: NSTableView
        let controller: SidebarListController
    }

    private func withSidebar(_ f: Fixture, _ body: (Hosted) throws -> Void) throws {
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.window), size: NSSize(width: 228, height: 700)) { host, window in
            let (table, controller) = try list(in: host, space: f.engage)
            try body(Hosted(host: host, window: window, table: table, controller: controller))
        }
    }

    /// A drag of `ids` begins on the first of them, in the fixture's window.
    private func beginDrag(_ ids: [UUID], _ f: Fixture, _ s: Hosted) -> NSPasteboard {
        _ = SidebarGroupingDwell.isReady(over: nil)
        f.model.sidebarDragBinding(in: f.window).wrappedValue = ids[0]
        settle(s.host)
        return ids.count == 1 ? sidebarDrag(of: ids[0]) : sidebarDrag(of: ids)
    }

    /// A point `fraction` of the way down a row (0 its top, 1 its bottom), in window coordinates.
    private func point(_ fraction: CGFloat, of row: SidebarListRow.ID, _ f: Fixture, _ s: Hosted) throws -> NSPoint {
        let rect = try frame(of: row, in: s.host, space: f.engage)
        return NSPoint(x: rect.midX, y: rect.maxY - rect.height * fraction)
    }

    /// The pointer comes to `point` and stays a moment: long enough for the
    /// line to follow, not long enough to stack tabs into a split (0.5 s).
    @discardableResult
    private func hover(_ board: NSPasteboard, at point: NSPoint, _ s: Hosted) throws -> NSDragOperation {
        let drag = OfferedDrag(pasteboard: board, location: point, window: s.window)
        let target = try XCTUnwrap(destination(in: s.host, at: point, for: board), "nothing takes a drag at \(point)")
        var operation = target.draggingEntered(drag)
        drag.lastOperation = operation
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        operation = target.draggingUpdated(drag)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        return operation
    }

    /// The pointer leaves what it was over at `point`.
    private func leave(_ board: NSPasteboard, at point: NSPoint, _ s: Hosted) throws {
        try XCTUnwrap(destination(in: s.host, at: point, for: board))
            .draggingExited(OfferedDrag(pasteboard: board, location: point, window: s.window))
    }

    private func index(_ row: SidebarListRow.ID, _ s: Hosted) throws -> Int {
        try XCTUnwrap(s.controller.rows.firstIndex { $0.id == row }, "no row \(row)")
    }

    /// The offset each row on show is drawn at, by row.
    private func offsets(_ s: Hosted) -> [SidebarListRow.ID: CGFloat] {
        var offsets: [SidebarListRow.ID: CGFloat] = [:]
        s.table.enumerateAvailableRowViews { rowView, index in
            guard let rowView = rowView as? SidebarTableRowView, s.controller.rows.indices.contains(index) else { return }
            offsets[s.controller.rows[index].id] = rowView.gapOffset
        }
        return offsets
    }

    /// The line is above row `boundary`, starting at `depth`'s indent, centred in the room the rows opened.
    private func assertLine(_ s: Hosted, above boundary: SidebarListRow.ID, depth: Int, section: ItemContainerKind.SpaceSection,
                            gap: CGFloat = SidebarDropLineMetrics.gap, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let row = try index(boundary, s)
        XCTAssertEqual(s.controller.dropLine, SidebarDropLine(boundary: row, depth: depth, section: section), message, file: file, line: line)
        let frame = try XCTUnwrap(s.controller.dropLineFrame, "no line on show \(message)", file: file, line: line)
        let top = s.table.rect(ofRow: row).minY
        XCTAssertEqual(frame.midY, top + gap / 2, accuracy: 0.01, "centred in the room above the row \(message)", file: file, line: line)
        XCTAssertEqual(frame.minX, SidebarMetrics.rowInset + SidebarMetrics.indent(depth: depth) + SidebarDropLineMetrics.inset, accuracy: 0.01,
                       "starts at the depth's indent \(message)", file: file, line: line)
        XCTAssertEqual(frame.maxX, s.table.bounds.width - SidebarMetrics.rowInset - SidebarDropLineMetrics.inset, accuracy: 0.01,
                       "runs to the rows' right edge \(message)", file: file, line: line)
        XCTAssertEqual(frame.height, SidebarDropLineMetrics.ringDiameter, file: file, line: line)
        XCTAssertFalse(s.controller.dropLineView.isHidden, file: file, line: line)
        XCTAssertTrue(s.controller.dropLineView.superview === s.table, "in the list, so it scrolls with the rows", file: file, line: line)
    }

    // MARK: - The line's look

    func testTheLineIsTwoPointsWithASmallHollowCircleAtItsLeftEnd() {
        XCTAssertEqual(SidebarDropLineMetrics.thickness, 2)
        XCTAssertTrue((6 ... 7).contains(SidebarDropLineMetrics.ringDiameter))
        XCTAssertLessThan(SidebarDropLineMetrics.ringWeight * 2, SidebarDropLineMetrics.ringDiameter, "hollow: the circle has a middle")
        let parts = SidebarDropLineView.parts(in: NSRect(x: 0, y: 0, width: 200, height: SidebarDropLineMetrics.ringDiameter))
        XCTAssertEqual(parts.ring, NSRect(x: 0, y: 0, width: 7, height: 7), "the circle at the left end")
        XCTAssertEqual(parts.line, NSRect(x: 7, y: 2.5, width: 193, height: 2), "the line from the circle to the right end, through its middle")
        // The room the rows open holds the circle with air on both sides; Reduce Motion opens none.
        XCTAssertGreaterThan(SidebarDropLineMetrics.gap + SidebarMetrics.rowPitch - SidebarMetrics.rowHeight, SidebarDropLineMetrics.ringDiameter)
        XCTAssertEqual(SidebarDropLineMetrics.gap(reduceMotion: true), 0)
        XCTAssertEqual(SidebarDropLineMetrics.gap(reduceMotion: false), SidebarDropLineMetrics.gap)
        // The sidebar's own spring: about a quarter of a second, no overshoot.
        XCTAssertEqual(SpacePaging.Spring.click.response, 0.25)
        let spring = SidebarMotion.caSpring(for: "position")
        XCTAssertEqual(spring.keyPath, "position")
        XCTAssertEqual(spring.damping * spring.damping, 4 * spring.stiffness * spring.mass, accuracy: 0.001, "critically damped")
        XCTAssertEqual(Double(spring.stiffness), pow(2 * Double.pi / SpacePaging.Spring.click.response, 2), accuracy: 0.001,
                       "the sidebar's own spring, from the one place that says it")
        XCTAssertEqual(spring.duration, spring.settlingDuration, "it runs until it has settled")
        let view = SidebarDropLineView()
        XCTAssertNil(view.hitTest(NSPoint(x: 1, y: 1)), "the line takes no click")
        XCTAssertTrue(view.registeredDraggedTypes.isEmpty, "and is no drop target")
    }

    // MARK: - The first place

    func testThePointerOverTheUpperHalfOfTheFirstRowLandsFirst() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertNil(s.controller.dropLine, "no line until the drag is aimed")
            // Anywhere in the row's upper half: the line is above the first row.
            for fraction in [0.05, 0.2, 0.45] as [CGFloat] {
                XCTAssertEqual(try hover(board, at: point(fraction, of: .item(f.maps.id), f, s), s), .move, "at \(fraction)")
                try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned, "at \(fraction)")
            }
            // Every Today row moved down to make room; New Tab, the divider and Pinned did not.
            let moved = offsets(s)
            for row in [f.maps, f.docs, f.mail, f.notes] { XCTAssertEqual(moved[.item(row.id)], SidebarDropLineMetrics.gap) }
            XCTAssertEqual(moved[.sectionEnd(.unpinned)], SidebarDropLineMetrics.gap)
            for row in [SidebarListRow.ID.header, .newTab, .todayDivider, .item(f.pin.id), .item(f.folder.id), .item(f.kept.id), .sectionEnd(.pinned)] {
                XCTAssertEqual(moved[row], 0, "\(row)")
            }
            // Let go there, just above the row's midpoint: index 0.
            _ = SidebarGroupingDwell.isReady(over: nil)
            let result = try drop(board, at: point(0.45, of: .item(f.maps.id), f, s), host: s.host, window: s.window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f), [f.notes.id, f.maps.id, f.docs.id, f.mail.id])
            XCTAssertNil(f.model.sidebarDrag)
            // The drag is over: no line, and every row back in its place.
            XCTAssertNil(s.controller.dropLine)
            XCTAssertNil(s.controller.dropLineFrame)
            XCTAssertTrue(s.controller.dropLineView.isHidden)
            XCTAssertEqual(Set(offsets(s).values), [0])
        }
    }

    func testTheRoomUnderNewTabLandsFirst() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            // New Tab is no row's drop target: the list's own drop area takes the drag, top to bottom.
            for fraction in [0.1, 0.5, 0.95] as [CGFloat] {
                let place = try point(fraction, of: .newTab, f, s)
                XCTAssertTrue(try XCTUnwrap(destination(in: s.host, at: place, for: board)) is NSScrollView, "the list itself, at \(fraction)")
                XCTAssertEqual(try hover(board, at: place, s), .move, "New Tab at \(fraction)")
                try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned, "New Tab at \(fraction)")
                XCTAssertEqual(s.controller.context.listAim, .sectionStart(.unpinned))
            }
            // The Today divider's lower half is the same place.
            XCTAssertEqual(try hover(board, at: point(0.8, of: .todayDivider, f, s), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned, "the divider's lower half")

            let result = try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f), [f.notes.id, f.maps.id, f.docs.id, f.mail.id], "index 0")
            XCTAssertNil(f.model.sidebarDrag, "the drag is over, as after a drop on a row")
            XCTAssertNil(s.controller.context.listAim)
            XCTAssertNil(s.controller.dropLine)
        }
    }

    func testTheFirstRowItselfCanGoNowhereFromTheFirstPlaceButTheLineStillSaysWhere() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            // Maps is first already: New Tab is still its first place, and a drop there leaves it first.
            let board = beginDrag([f.maps.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.5, of: .newTab, f, s), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned)
            XCTAssertTrue(try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
        }
    }

    func testJustBelowTheFirstRowsMidpointIsTheSecondPlace() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            for fraction in [0.55, 0.8, 0.98] as [CGFloat] {
                XCTAssertEqual(try hover(board, at: point(fraction, of: .item(f.maps.id), f, s), s), .move, "at \(fraction)")
                try assertLine(s, above: .item(f.docs.id), depth: 0, section: .unpinned, "at \(fraction)")
            }
            // The first row stays; the rows from the line on make room.
            let moved = offsets(s)
            XCTAssertEqual(moved[.item(f.maps.id)], 0)
            XCTAssertEqual(moved[.item(f.docs.id)], SidebarDropLineMetrics.gap)
            XCTAssertEqual(moved[.item(f.notes.id)], SidebarDropLineMetrics.gap)
            // The upper half of the next row is the same place: the line does not move.
            let before = s.controller.dropLineFrame
            XCTAssertEqual(try hover(board, at: point(0.3, of: .item(f.docs.id), f, s), s), .move)
            XCTAssertEqual(s.controller.dropLineFrame, before)

            _ = SidebarGroupingDwell.isReady(over: nil)
            let result = try drop(board, at: point(0.55, of: .item(f.maps.id), f, s), host: s.host, window: s.window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f), [f.maps.id, f.notes.id, f.docs.id, f.mail.id], "index 1")
        }
    }

    func testTheHeadersLowerHalfIsPinnedsFirstPlace() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.2, of: .header, f, s), s), [], "the space's name is no place to pin")
            XCTAssertNil(s.controller.dropLine)
            XCTAssertEqual(try hover(board, at: point(0.8, of: .header, f, s), s), .move)
            try assertLine(s, above: .item(f.pin.id), depth: 0, section: .pinned)
            let moved = offsets(s)
            XCTAssertEqual(moved[.item(f.pin.id)], SidebarDropLineMetrics.gap)
            XCTAssertEqual(moved[.item(f.kept.id)], SidebarDropLineMetrics.gap)
            XCTAssertEqual(moved[.item(f.maps.id)], 0, "Today stays")
            XCTAssertTrue(try drop(board, at: point(0.8, of: .header, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(pinned(f), [f.notes.id, f.pin.id, f.folder.id])
            XCTAssertEqual(f.store.tab(withID: f.notes.id)?.kind, .pinned)
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id])
        }
    }

    func testAnEmptyPinnedSectionTakesTheDropWithItsOwnRowAndNoLine() throws {
        let f = try makeFixture(pinned: false)
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.8, of: .header, f, s), s), .move)
            XCTAssertNil(s.controller.dropLine, "\"Drop here to pin\" says it")
            XCTAssertTrue(s.controller.context.sectionEndBinding(.pinned).wrappedValue, "and lights up")
            XCTAssertTrue(try drop(board, at: point(0.8, of: .header, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(pinned(f), [f.notes.id])
        }
    }

    // MARK: - The last place

    func testTheLowerHalfOfTheLastRowTheEndRowAndTheRoomUnderTheListAreTheLastPlace() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.maps.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.notes.id), f, s), s), .move)
            try assertLine(s, above: .sectionEnd(.unpinned), depth: 0, section: .unpinned, "the last row's lower half")
            let line = s.controller.dropLineFrame
            XCTAssertEqual(try XCTUnwrap(line).midY, s.table.rect(ofRow: try index(.item(f.notes.id), s)).maxY + SidebarDropLineMetrics.gap / 2,
                           accuracy: 0.01, "under the last row")
            // No row of Today moves: the line is under them all.
            for row in [f.maps, f.docs, f.mail, f.notes] { XCTAssertEqual(offsets(s)[.item(row.id)], 0) }

            // Today's end row.
            try leave(board, at: point(0.8, of: .item(f.notes.id), f, s), s)
            let endRow = try frame(of: .sectionEnd(.unpinned), in: s.host, space: f.engage)
            XCTAssertEqual(try hover(board, at: NSPoint(x: endRow.midX, y: endRow.minY + 1), s), .move)
            try assertLine(s, above: .sectionEnd(.unpinned), depth: 0, section: .unpinned, "the end row")
            XCTAssertEqual(s.controller.dropLineFrame, line, "the same place: the line does not move")

            // The room under the list.
            let under = NSPoint(x: endRow.midX, y: endRow.minY - 24)
            XCTAssertTrue(try XCTUnwrap(destination(in: s.host, at: under, for: board)) is NSScrollView)
            XCTAssertEqual(try hover(board, at: under, s), .move)
            try assertLine(s, above: .sectionEnd(.unpinned), depth: 0, section: .unpinned, "under the list")
            XCTAssertEqual(s.controller.dropLineFrame, line)

            let result = try drop(board, at: under, host: s.host, window: s.window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f), [f.docs.id, f.mail.id, f.notes.id, f.maps.id], "the last index")
        }
    }

    func testTheLowerHalfOfTheLastRowLandsLast() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.maps.id], f, s)
            _ = SidebarGroupingDwell.isReady(over: nil)
            XCTAssertTrue(try drop(board, at: point(0.55, of: .item(f.notes.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.docs.id, f.mail.id, f.notes.id, f.maps.id])
        }
    }

    func testTheDividersUpperHalfIsPinnedsLastPlace() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.2, of: .todayDivider, f, s), s), .move)
            // Under the folder's last row, at the section's own depth: after the folder, not inside it.
            try assertLine(s, above: .sectionEnd(.pinned), depth: 0, section: .pinned)
            XCTAssertTrue(try drop(board, at: point(0.2, of: .todayDivider, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(pinned(f), [f.pin.id, f.folder.id, f.notes.id])
            XCTAssertEqual(inFolder(f), [f.kept.id, f.spare.id])
        }
    }

    // MARK: - Inside a folder

    func testInsideAFolderTheLineFollowsTheIndent() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.mail.id], f, s)
            // Between the folder's two rows: one level in.
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.spare.id), f, s), s), .move)
            try assertLine(s, above: .item(f.spare.id), depth: 1, section: .pinned, "before the folder's second row")
            XCTAssertEqual(try XCTUnwrap(s.controller.dropLineFrame).minX, 8 + 14 + 2, "the folder's indent")
            XCTAssertEqual(offsets(s)[.item(f.kept.id)], 0)
            XCTAssertEqual(offsets(s)[.item(f.spare.id)], SidebarDropLineMetrics.gap)
            // The lower half of the row above is the same place.
            let between = s.controller.dropLineFrame
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.kept.id), f, s), s), .move)
            XCTAssertEqual(s.controller.dropLineFrame, between)

            // After the folder's last row: still inside it, under its last row.
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.spare.id), f, s), s), .move)
            try assertLine(s, above: .sectionEnd(.pinned), depth: 1, section: .pinned, "the folder's last place")

            XCTAssertTrue(try drop(board, at: point(0.2, of: .item(f.spare.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(inFolder(f), [f.kept.id, f.mail.id, f.spare.id])
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.notes.id])
        }
    }

    func testUnderAnOpenFoldersRowIsTheFirstPlaceInsideIt() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.mail.id], f, s)
            // The folder row's lower edge: the line is between the folder and its first row, one level in.
            XCTAssertEqual(try hover(board, at: point(0.9, of: .item(f.folder.id), f, s), s), .move)
            try assertLine(s, above: .item(f.kept.id), depth: 1, section: .pinned)
            XCTAssertEqual(s.controller.context.dropState, SidebarDropState(targetID: f.folder.id, position: .atStart))
            // The first row's upper half is the same place.
            let under = s.controller.dropLineFrame
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.kept.id), f, s), s), .move)
            XCTAssertEqual(s.controller.dropLineFrame, under)

            XCTAssertTrue(try drop(board, at: point(0.9, of: .item(f.folder.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(inFolder(f), [f.mail.id, f.kept.id, f.spare.id], "where the line was: first in the folder")
            XCTAssertEqual(pinned(f), [f.pin.id, f.folder.id])
        }
    }

    func testADropIntoAFolderKeepsItsHighlightAndShowsNoLine() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.mail.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.spare.id), f, s), s), .move)
            XCTAssertNotNil(s.controller.dropLine)
            // The folder's middle: into it. The row lights up, as before; the line goes.
            try leave(board, at: point(0.2, of: .item(f.spare.id), f, s), s)
            XCTAssertEqual(try hover(board, at: point(0.5, of: .item(f.folder.id), f, s), s), .move)
            XCTAssertEqual(s.controller.context.dropState, SidebarDropState(targetID: f.folder.id, position: .into))
            XCTAssertNil(s.controller.context.dropAim)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarDropLineMetrics.grace + 0.1))
            XCTAssertNil(s.controller.dropLine, "no line for a drop into the row")
            XCTAssertNil(s.controller.dropLineFrame)
            XCTAssertEqual(Set(offsets(s).values), [0], "and no room opened")
            XCTAssertTrue(try drop(board, at: point(0.5, of: .item(f.folder.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(inFolder(f), [f.kept.id, f.spare.id, f.mail.id], "into the folder, at its end, as before")

            // The folder's upper edge is the place before it, at its own depth.
            let again = beginDrag([f.docs.id], f, s)
            XCTAssertEqual(try hover(again, at: point(0.1, of: .item(f.folder.id), f, s), s), .move)
            try assertLine(s, above: .item(f.folder.id), depth: 0, section: .pinned)
        }
    }

    func testAfterAClosedFolderIsUnderItsRow() throws {
        let f = try makeFixture()
        f.store.setFolderExpanded(f.folder.id, false)
        try withSidebar(f) { s in
            let board = beginDrag([f.mail.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.9, of: .item(f.folder.id), f, s), s), .move)
            try assertLine(s, above: .sectionEnd(.pinned), depth: 0, section: .pinned)
            XCTAssertEqual(s.controller.context.dropState, SidebarDropState(targetID: f.folder.id, position: .after))
            XCTAssertTrue(try drop(board, at: point(0.9, of: .item(f.folder.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(pinned(f), [f.pin.id, f.folder.id, f.mail.id])
            XCTAssertEqual(inFolder(f), [f.kept.id, f.spare.id])
        }
    }

    // MARK: - New Tab under Today's rows (New tabs open › At the bottom)

    func testWithNewTabAtTheBottomADropOnItLandsLastAndTheLineStaysBesideIt() throws {
        let f = try makeFixture(newTabs: .bottom)
        try withSidebar(f) { s in
            let board = beginDrag([f.maps.id], f, s)
            // New Tab sits under Today's rows, under Today's end row while a drag is under way.
            XCTAssertEqual(Array(s.controller.rows.map(\.id).suffix(4)), [.item(f.mail.id), .item(f.notes.id), .sectionEnd(.unpinned), .newTab])
            XCTAssertTrue(SidebarListDropArea.newTabRowLast(in: s.controller.rows))
            // Anywhere on it: Today's last place. The line is right above it, under the last tab, not at the top of Today.
            for fraction in [0.1, 0.5, 0.95] as [CGFloat] {
                let place = try point(fraction, of: .newTab, f, s)
                XCTAssertTrue(try XCTUnwrap(destination(in: s.host, at: place, for: board)) is NSScrollView, "the list itself, at \(fraction)")
                XCTAssertEqual(try hover(board, at: place, s), .move, "New Tab at \(fraction)")
                try assertLine(s, above: .sectionEnd(.unpinned), depth: 0, section: .unpinned, "New Tab at \(fraction)")
                XCTAssertEqual(s.controller.context.listAim, .sectionEnd(.unpinned))
            }
            XCTAssertEqual(try XCTUnwrap(s.controller.dropLineFrame).midY,
                           s.table.rect(ofRow: try index(.item(f.notes.id), s)).maxY + SidebarDropLineMetrics.gap / 2, accuracy: 0.01, "under the last tab")
            // New Tab makes room for the line; no tab moves.
            let moved = offsets(s)
            XCTAssertEqual(moved[.newTab], SidebarDropLineMetrics.gap)
            for row in [f.maps, f.docs, f.mail, f.notes] { XCTAssertEqual(moved[.item(row.id)], 0) }
            // The last tab's lower half and the room under New Tab are the same place.
            let line = s.controller.dropLineFrame
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.notes.id), f, s), s), .move)
            XCTAssertEqual(s.controller.dropLineFrame, line)
            let newTab = try frame(of: .newTab, in: s.host, space: f.engage)
            XCTAssertEqual(try hover(board, at: NSPoint(x: newTab.midX, y: newTab.minY - 30), s), .move)
            XCTAssertEqual(s.controller.dropLineFrame, line)

            let result = try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(today(f), [f.docs.id, f.mail.id, f.notes.id, f.maps.id], "the last index, beside New Tab")
            XCTAssertNil(f.model.sidebarDrag)
            XCTAssertNil(s.controller.dropLine)

            // The first place is still there: the Today divider's lower half and the first tab's upper half.
            let again = beginDrag([f.maps.id], f, s)
            XCTAssertEqual(try hover(again, at: point(0.8, of: .todayDivider, f, s), s), .move)
            try assertLine(s, above: .item(f.docs.id), depth: 0, section: .unpinned, "the divider's lower half")
            // A line in Today moves the rows under it, New Tab with them.
            XCTAssertEqual(offsets(s)[.item(f.docs.id)], SidebarDropLineMetrics.gap)
            XCTAssertEqual(offsets(s)[.newTab], SidebarDropLineMetrics.gap)
            XCTAssertTrue(try drop(again, at: point(0.8, of: .todayDivider, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
        }
    }

    func testWithNewTabAtTheBottomALinkDroppedOnItOpensLast() throws {
        let f = try makeFixture(newTabs: .bottom)
        try withSidebar(f) { s in
            let board = NSPasteboard(name: NSPasteboard.Name("rearc-dropline-link-\(UUID().uuidString)"))
            board.clearContents()
            board.writeObjects([url("dropped") as NSURL])
            pasteboards.append(board)
            let place = try point(0.5, of: .newTab, f, s)
            XCTAssertEqual(try hover(board, at: place, s), .copy)
            // No end row for a link's drag: the line is right above New Tab, which makes room.
            try assertLine(s, above: .newTab, depth: 0, section: .unpinned)
            XCTAssertEqual(offsets(s)[.newTab], SidebarDropLineMetrics.gap)
            XCTAssertTrue(try drop(board, at: place, host: s.host, window: s.window).performed)
            let last = try XCTUnwrap(f.store.outline(for: f.engage).today.last)
            XCTAssertEqual(f.store.tab(withID: last.id)?.url, url("dropped"))
            XCTAssertEqual(Array(today(f).dropLast()), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
        }
    }

    // MARK: - Tab groups and splits

    func testInsideATabGroupTheLineFollowsTheIndentAndUnderItsRowIsItsFirstPlace() throws {
        let f = try makeFixture()
        // Today: Maps, the group Trip holding Docs and Mail, Notes.
        let group = try XCTUnwrap(f.store.createTabGroup(name: "Trip", color: .green, in: f.engage, containing: [f.docs.id, f.mail.id]))
        f.store.setTabGroupExpanded(group.id, true)
        func members() -> [UUID] { f.store.entries(in: .tabGroup(group.groupID)).map(\.id) }
        XCTAssertEqual(today(f), [f.maps.id, group.id, f.notes.id])
        XCTAssertEqual(members(), [f.docs.id, f.mail.id])
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            // Between the group's two tabs: one level in.
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.mail.id), f, s), s), .move)
            try assertLine(s, above: .item(f.mail.id), depth: 1, section: .unpinned, "between the group's tabs")
            XCTAssertEqual(offsets(s)[.item(f.docs.id)], 0)
            XCTAssertEqual(offsets(s)[.item(f.mail.id)], SidebarDropLineMetrics.gap)
            // The upper edge of the group's row: before the group, at its own depth. The group's row moves down with its tabs.
            XCTAssertEqual(try hover(board, at: point(0.1, of: .item(group.id), f, s), s), .move)
            try assertLine(s, above: .item(group.id), depth: 0, section: .unpinned, "before the group")
            XCTAssertEqual(offsets(s)[.item(group.id)], SidebarDropLineMetrics.gap)
            // The pointer goes on down the list, and the group's row is back in its place before it is
            // aimed at again. (While the line is above a row the row is drawn lower, and is judged where
            // it is drawn: 90% of the way down its place is then 70% of the way down the row, a drop into it.)
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.mail.id), f, s), s), .move)
            try assertLine(s, above: .item(f.notes.id), depth: 1, section: .unpinned, "the group's last place")
            XCTAssertEqual(offsets(s)[.item(group.id)], 0)
            // The lower edge of the group's row: its first place, between the row and its first tab.
            XCTAssertEqual(try hover(board, at: point(0.9, of: .item(group.id), f, s), s), .move)
            try assertLine(s, above: .item(f.docs.id), depth: 1, section: .unpinned, "under the group's row")
            XCTAssertEqual(s.controller.context.dropState, SidebarDropState(targetID: group.id, position: .atStart))
            XCTAssertEqual(offsets(s)[.item(group.id)], 0, "the group's row stays; its tabs make room")

            XCTAssertTrue(try drop(board, at: point(0.9, of: .item(group.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(members(), [f.notes.id, f.docs.id, f.mail.id], "where the line was: first in the group")
            XCTAssertEqual(today(f), [f.maps.id, group.id])

            // Closed, the group is one row: under it is after it.
            f.store.setTabGroupExpanded(group.id, false)
            settle(s.host)
            let again = beginDrag([f.maps.id], f, s)
            XCTAssertEqual(try hover(again, at: point(0.9, of: .item(group.id), f, s), s), .move)
            try assertLine(s, above: .sectionEnd(.unpinned), depth: 0, section: .unpinned, "after the closed group")
            XCTAssertEqual(s.controller.context.dropState, SidebarDropState(targetID: group.id, position: .after))
            XCTAssertTrue(try drop(again, at: point(0.9, of: .item(group.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [group.id, f.maps.id])
            XCTAssertEqual(members(), [f.notes.id, f.docs.id, f.mail.id])
        }
    }

    func testASplitsRowHasAPlaceBeforeAndAfterItAndMakesRoomLikeAnyRow() throws {
        let f = try makeFixture()
        // Today: Maps, the split of Docs and Mail, Notes.
        let split = try XCTUnwrap(f.store.split(selection: [f.docs.id, f.mail.id]))
        XCTAssertEqual(today(f), [f.maps.id, split.id, f.notes.id])
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.1, of: .item(split.id), f, s), s), .move)
            try assertLine(s, above: .item(split.id), depth: 0, section: .unpinned, "before the split")
            XCTAssertEqual(offsets(s)[.item(f.maps.id)], 0)
            XCTAssertEqual(offsets(s)[.item(split.id)], SidebarDropLineMetrics.gap, "the split's row makes room too")
            XCTAssertEqual(try hover(board, at: point(0.9, of: .item(split.id), f, s), s), .move)
            try assertLine(s, above: .item(f.notes.id), depth: 0, section: .unpinned, "after the split")
            XCTAssertEqual(offsets(s)[.item(split.id)], 0)
            XCTAssertTrue(try drop(board, at: point(0.1, of: .item(split.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.maps.id, f.notes.id, split.id])
            XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.id), [f.docs.id, f.mail.id], "the split is whole")

            // The split's own row dragged to the first place, under New Tab.
            let again = beginDrag([split.id], f, s)
            XCTAssertEqual(try hover(again, at: point(0.5, of: .newTab, f, s), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned)
            XCTAssertTrue(try drop(again, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [split.id, f.maps.id, f.notes.id])
            XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.id), [f.docs.id, f.mail.id])
        }
    }

    // MARK: - Ranks

    func testTiedRanksAtTheTopStillTakeADropAtTheFirstPlace() throws {
        let f = try makeFixture()
        // Maps and Docs with one rank, as rows from a build up to 1807 could have.
        var entries = f.store.sectionEntries(for: .unpinned, spaceID: f.engage)
        entries = [f.maps, f.docs, f.mail, f.notes].compactMap { tab in entries.first { $0.id == tab.id } }
        for (tab, rank) in zip([f.maps, f.docs, f.mail, f.notes], ["U", "U", "V", "W"]) { f.store.updateEntryRank(tab.id, in: &entries, newRank: rank) }
        f.store.setSectionEntries(entries, for: .unpinned, spaceID: f.engage)
        XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
        XCTAssertEqual(f.store.content(for: f.engage).today.map(f.store.rank(of:)), ["U", "U", "V", "W"])

        try withSidebar(f) { s in
            // Under New Tab.
            var board = beginDrag([f.notes.id], f, s)
            XCTAssertTrue(try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.notes.id, f.maps.id, f.docs.id, f.mail.id], "above both rows of the tie")
            var ranks = f.store.content(for: f.engage).today.map(f.store.rank(of:))
            XCTAssertLessThan(ranks[0], "U", "a rank before the first row's: \(ranks)")

            // On the first row's upper half, with the tie now second and third.
            board = beginDrag([f.mail.id], f, s)
            _ = SidebarGroupingDwell.isReady(over: nil)
            XCTAssertTrue(try drop(board, at: point(0.2, of: .item(f.notes.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.mail.id, f.notes.id, f.maps.id, f.docs.id])
            ranks = f.store.content(for: f.engage).today.map(f.store.rank(of:))
            XCTAssertLessThan(ranks[0], ranks[1], "\(ranks)")

            // Onto the tie's own first row: above both.
            board = beginDrag([f.docs.id], f, s)
            _ = SidebarGroupingDwell.isReady(over: nil)
            XCTAssertTrue(try drop(board, at: point(0.2, of: .item(f.maps.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.mail.id, f.notes.id, f.docs.id, f.maps.id], "between Notes and Maps, where it was aimed")
        }
    }

    // MARK: - Reduce Motion

    func testWithReduceMotionNoRowMovesAndTheLineSitsBetweenTheRows() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            s.controller.reduceMotionForTesting = true
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.maps.id), f, s), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned, gap: 0, "on the rows' own boundary")
            XCTAssertEqual(Set(offsets(s).values), [0], "no row moves")
            s.table.enumerateAvailableRowViews { rowView, _ in
                XCTAssertNil(rowView.view(atColumn: 0).flatMap { ($0 as? NSView)?.layer?.animation(forKey: SidebarDropSpring.key) })
            }
            XCTAssertNil(s.controller.dropLineView.layer?.animation(forKey: SidebarDropSpring.key))
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.docs.id), f, s), s), .move)
            try assertLine(s, above: .item(f.mail.id), depth: 0, section: .unpinned, gap: 0)
            XCTAssertNil(s.controller.dropLineView.layer?.animation(forKey: SidebarDropSpring.key), "the line is just there")
            XCTAssertTrue(try drop(board, at: point(0.8, of: .item(f.docs.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.notes.id, f.mail.id])
        }
    }

    func testTheRowsMakeRoomOnTheSidebarsSpringAndAreDrawnWhereTheirOffsetSays() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            s.controller.reduceMotionForTesting = false
            let board = beginDrag([f.notes.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.maps.id), f, s), s), .move)
            let docs = try XCTUnwrap(s.table.rowView(atRow: try index(.item(f.docs.id), s), makeIfNecessary: false) as? SidebarTableRowView)
            let maps = try XCTUnwrap(s.table.rowView(atRow: try index(.item(f.maps.id), s), makeIfNecessary: false) as? SidebarTableRowView)
            let moved = try XCTUnwrap(docs.view(atColumn: 0) as? NSView), still = try XCTUnwrap(maps.view(atColumn: 0) as? NSView)
            XCTAssertEqual(docs.gapOffset, SidebarDropLineMetrics.gap)
            XCTAssertEqual(abs(moved.frame.origin.y), SidebarDropLineMetrics.gap, "the cell is drawn lower in its row")
            XCTAssertEqual(moved.convert(moved.bounds, to: s.table).minY, s.table.rect(ofRow: try index(.item(f.docs.id), s)).minY + SidebarDropLineMetrics.gap,
                           accuracy: 0.01, "down, in the list")
            XCTAssertEqual(still.convert(still.bounds, to: s.table).minY, s.table.rect(ofRow: try index(.item(f.maps.id), s)).minY, accuracy: 0.01)
            XCTAssertFalse(docs.clipsToBounds, "and not cut off at the row's lower edge")
            XCTAssertNotNil(moved.layer?.animation(forKey: SidebarDropSpring.key) as? CASpringAnimation, "on a spring")
            XCTAssertEqual(still.frame.origin.y, 0)
            XCTAssertNil(still.layer?.animation(forKey: SidebarDropSpring.key))
            // The row views themselves stay where the table laid them: the pointer's place among the rows is unchanged.
            XCTAssertEqual(docs.frame, s.table.rect(ofRow: try index(.item(f.docs.id), s)))
            // A layout pass leaves the cell in its place beside the line.
            docs.needsLayout = true
            docs.layoutSubtreeIfNeeded()
            XCTAssertEqual(abs(moved.frame.origin.y), SidebarDropLineMetrics.gap)

            // The line moves on: the row it passed goes back.
            XCTAssertEqual(try hover(board, at: point(0.8, of: .item(f.docs.id), f, s), s), .move)
            XCTAssertEqual(docs.gapOffset, 0)
            XCTAssertEqual(moved.frame.origin.y, 0)
            XCTAssertNotNil(s.controller.dropLineView.layer?.animation(forKey: SidebarDropSpring.key), "the line glides to its new place")
        }
    }

    func testBetweenTwoDropTargetsTheLineStaysAndGoesOnceTheDragLeaves() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.notes.id], f, s)
            let place = try point(0.2, of: .item(f.docs.id), f, s)
            XCTAssertEqual(try hover(board, at: place, s), .move)
            try assertLine(s, above: .item(f.docs.id), depth: 0, section: .unpinned)
            // The pointer leaves the row's drop target: for a moment the drag is aimed at nothing, and the rows hold.
            try leave(board, at: place, s)
            XCTAssertNil(s.controller.context.dropAim)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertNotNil(s.controller.dropLine, "held for the moment between two targets")
            XCTAssertEqual(offsets(s)[.item(f.docs.id)], SidebarDropLineMetrics.gap)
            // It does not come back: the line goes and the rows close up.
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarDropLineMetrics.grace + 0.15))
            XCTAssertNil(s.controller.dropLine)
            XCTAssertNil(s.controller.dropLineFrame)
            XCTAssertEqual(Set(offsets(s).values), [0])

            // A drag that ends with no drop leaves no line either.
            XCTAssertEqual(try hover(board, at: place, s), .move)
            XCTAssertNotNil(s.controller.dropLine)
            f.model.sidebarDragBinding(in: f.window).wrappedValue = nil
            settle(s.host)
            XCTAssertNil(s.controller.dropLine)
            XCTAssertEqual(Set(offsets(s).values), [0])
            XCTAssertNil(s.controller.context.dropState, "and the next drag starts with no aim left over")
        }
    }

    // MARK: - Rows that have no place there

    func testARowWithNoPlaceThereGetsNoLineAndNoDrop() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            // Today holds no folders.
            let board = beginDrag([f.folder.id], f, s)
            XCTAssertEqual(try hover(board, at: point(0.5, of: .newTab, f, s), s), [], "no first place in Today for a folder")
            XCTAssertNil(s.controller.dropLine)
            XCTAssertFalse(try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window).performed)
            XCTAssertFalse(try drop(board, at: point(0.2, of: .item(f.maps.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertNil(s.controller.dropLine)
            XCTAssertEqual(pinned(f), [f.pin.id, f.folder.id])
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
            // In Pinned it has one: before Pin.
            XCTAssertEqual(try hover(board, at: point(0.2, of: .item(f.pin.id), f, s), s), .move)
            try assertLine(s, above: .item(f.pin.id), depth: 0, section: .pinned)
            // Not inside itself.
            XCTAssertFalse(try drop(board, at: point(0.2, of: .item(f.spare.id), f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(inFolder(f), [f.kept.id, f.spare.id])
        }
    }

    func testARowOverItsOwnMarginHasNoPlace() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = beginDrag([f.docs.id], f, s)
            let row = try frame(of: .item(f.docs.id), in: s.host, space: f.engage)
            // The margin beside the row's own drop target: the list's drop area, which aims by the row's midpoint.
            let margin = NSPoint(x: row.minX + 2, y: row.maxY - row.height * 0.2)
            XCTAssertEqual(try hover(board, at: margin, s), [], "its own place")
            XCTAssertNil(s.controller.dropLine)
            // Another row's margin is a place like the row.
            let other = try frame(of: .item(f.maps.id), in: s.host, space: f.engage)
            XCTAssertEqual(try hover(board, at: NSPoint(x: other.minX + 2, y: other.maxY - other.height * 0.2), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned)
            XCTAssertTrue(try drop(board, at: NSPoint(x: other.minX + 2, y: other.maxY - other.height * 0.2), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.docs.id, f.maps.id, f.mail.id, f.notes.id])
        }
    }

    // MARK: - Several rows, links, another profile

    func testASelectionDroppedUnderNewTabLandsFirstTogether() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.handleSelectionClick(on: f.mail.id, in: f.window, modifiers: .command))
        XCTAssertTrue(f.model.handleSelectionClick(on: f.notes.id, in: f.window, modifiers: .command))
        try withSidebar(f) { s in
            // Maps (on show), Mail and Notes; Docs, between them, is not selected.
            let carried = try XCTUnwrap(f.store.multiSelectedIDs(in: f.window))
            XCTAssertEqual(carried, [f.maps.id, f.mail.id, f.notes.id])
            let board = beginDrag([f.notes.id] + carried.filter { $0 != f.notes.id }, f, s)
            XCTAssertEqual(f.model.draggedSelection(f.notes.id), carried)
            XCTAssertEqual(try hover(board, at: point(0.5, of: .newTab, f, s), s), .move)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned)
            XCTAssertTrue(try drop(board, at: point(0.5, of: .newTab, f, s), host: s.host, window: s.window).performed)
            XCTAssertEqual(today(f), [f.maps.id, f.mail.id, f.notes.id, f.docs.id], "together, in sidebar order, from index 0")
            let ranks = f.store.content(for: f.engage).today.map(f.store.rank(of:))
            XCTAssertEqual(ranks, ranks.sorted())
            XCTAssertEqual(Set(ranks).count, ranks.count)
        }
    }

    func testALinkDroppedUnderNewTabOpensFirst() throws {
        let f = try makeFixture()
        try withSidebar(f) { s in
            let board = NSPasteboard(name: NSPasteboard.Name("rearc-dropline-link-\(UUID().uuidString)"))
            board.clearContents()
            board.writeObjects([url("dropped") as NSURL])
            pasteboards.append(board)
            XCTAssertNil(f.model.sidebarDrag)
            let place = try point(0.5, of: .newTab, f, s)
            XCTAssertEqual(try hover(board, at: place, s), .copy)
            try assertLine(s, above: .item(f.maps.id), depth: 0, section: .unpinned)
            let result = try drop(board, at: place, host: s.host, window: s.window)
            XCTAssertEqual(result.operation, .copy)
            XCTAssertTrue(result.performed)
            let first = try XCTUnwrap(f.store.outline(for: f.engage).today.first)
            XCTAssertEqual(f.store.tab(withID: first.id)?.url, url("dropped"))
            XCTAssertEqual(Array(today(f).dropFirst()), [f.maps.id, f.docs.id, f.mail.id, f.notes.id])
        }
    }

    /// The drop rules are those of the place the rows land in (security,
    /// 2026-12-03): the list's own drop area asks before a drop into another
    /// profile, as a row's drop target does, and the rows then land at the
    /// place that was asked about.
    func testADropAtAnotherProfilesFirstPlaceAsksFirst() throws {
        let f = try makeFixture()
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let other = SidebarWindowID()
        f.store.registerWindow(other, spaceID: workSpace)
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: other), size: NSSize(width: 228, height: 700)) { host, window in
            f.model.beginSidebarDrag(f.maps.id, in: f.window)
            let board = sidebarDrag(of: f.maps.id)
            @MainActor func newTab() throws -> NSPoint {
                let row = try frame(of: .newTab, in: host, space: workSpace)
                return NSPoint(x: row.midX, y: row.midY)
            }
            try enter(board, at: newTab(), host: host, window: window)
            let controller = try list(in: host, space: workSpace).controller
            XCTAssertEqual(controller.dropLine, SidebarDropLine(boundary: try XCTUnwrap(controller.rows.firstIndex { $0.id == .item(report.id) }),
                                                                depth: 0, section: .unpinned), "the line shows the place")
            // The drag has reached this window: its drop areas opened and the rows moved down. New Tab is where it is now.
            let result = try drop(board, at: newTab(), host: host, window: window)
            XCTAssertTrue(result.performed)
            let destination = SidebarStore.ItemDestination.section(spaceID: workSpace, section: .unpinned)
            XCTAssertEqual(f.model.pendingProfileMove, SidebarProfileMove(ids: [f.maps.id], spaceID: workSpace, placement: .at(destination, index: 0)),
                           "another profile: asked first")
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, f.mail.id, f.notes.id], "nothing moves before the answer")
            XCTAssertEqual(f.store.outline(for: workSpace).today.map(\.id), [report.id])
            f.model.confirmProfileMove()
            XCTAssertEqual(f.store.outline(for: workSpace).today.map(\.id), [f.maps.id, report.id], "then at the place that was asked about: first")
            XCTAssertEqual(today(f), [f.docs.id, f.mail.id, f.notes.id])
        }
    }

    /// A drag from another window reaches a plain row before that row's
    /// SwiftUI drop target is there: the row is part of the list's own drop
    /// area until it is, and aims the drag by its midpoint.
    func testAPlainRowAimsADragFromAnotherWindowByItsMidpoint() throws {
        let f = try makeFixture()
        let other = SidebarWindowID()
        let second = f.store.addSpace(name: "Second").id
        let lone = f.store.addTab(kind: .today, title: "Lone", url: url("lone"), in: second)
        f.store.registerWindow(other, spaceID: second)
        try withSidebar(f) { s in
            f.model.beginSidebarDrag(lone.id, in: other)
            let board = sidebarDrag(of: lone.id)
            let place = try point(0.8, of: .item(f.docs.id), f, s)
            let target = try XCTUnwrap(destination(in: s.host, at: place, for: board))
            XCTAssertTrue(target is SidebarPlainRowCell, "the row is plain until a drag reaches the list")
            XCTAssertEqual(target.draggingEntered(OfferedDrag(pasteboard: board, location: place, window: s.window)), .move)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(s.controller.dropLine, SidebarDropLine(boundary: try index(.item(f.mail.id), s), depth: 0, section: .unpinned))
            // The drag has reached this window: its drop areas open and the rows move down. The row
            // itself, in its margin beside its SwiftUI drop target, still takes the drop by its midpoint.
            settle(s.host)
            let row = try frame(of: .item(f.docs.id), in: s.host, space: f.engage)
            let margin = NSPoint(x: row.minX + 2, y: row.maxY - row.height * 0.8)
            let cell = try XCTUnwrap(destination(in: s.host, at: margin, for: board) as? SidebarPlainRowCell, "the row's margin is the plain row's")
            XCTAssertEqual(cell.rowID, f.docs.id)
            XCTAssertEqual(cell.draggingUpdated(OfferedDrag(pasteboard: board, location: margin, window: s.window)), .move)
            XCTAssertTrue(cell.prepareForDragOperation(OfferedDrag(pasteboard: board, location: margin, window: s.window)))
            XCTAssertTrue(cell.performDragOperation(OfferedDrag(pasteboard: board, location: margin, window: s.window)))
            settle(s.host)
            XCTAssertEqual(today(f), [f.maps.id, f.docs.id, lone.id, f.mail.id, f.notes.id], "after Docs, where the line was")
            XCTAssertNil(f.model.sidebarDrag)
            XCTAssertNil(s.controller.dropLine)
        }
    }
}
