import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// "Keep from Auto-Archive" shows its clock mark on the row at rest (1615 clips,
/// point 1): the plain AppKit row draws it, not only the SwiftUI row that is
/// live while the pointer is over it.
@MainActor
final class KeepMarkPlainRowTests: XCTestCase {
    private func url(_ host: String) -> URL { URL(string: "https://\(host).test")! }

    private func makeController(isMini: Bool = false) -> (SidebarStore, BrowserViewModel, SidebarListController, NSTableView) {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID().uuidString).json")))
        let context = SidebarListCellContext(
            chrome: ThemeChromeColors(theme: .default, dark: false), window: nil, pager: nil, colorScheme: .light, tint: .blue)
        context.isMini = isMini
        let controller = SidebarListController(model: model, spaceID: store.activeSpaceID, context: context)
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 228, height: 600)
        let table = scroll.documentView as! NSTableView
        return (store, model, controller, table)
    }

    private func drain(file: StaticString = #filePath, line: UInt = #line) {
        TestWait.forMainQueue(turns: 3, file: file, line: line)
    }

    private func cell(_ controller: SidebarListController, _ table: NSTableView, _ id: UUID) throws -> SidebarPlainRowCell {
        let index = try XCTUnwrap(controller.rows.firstIndex { $0.id == .item(id) })
        let cell = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: index) as? SidebarPlainRowCell)
        cell.frame = NSRect(x: 0, y: 0, width: 228, height: SidebarMetrics.rowPitch)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func hosted(_ cell: SidebarPlainRowCell) -> Bool {
        cell.subviews.contains { $0 is NSHostingView<SidebarHostedRow> }
    }

    func testAKeptTabShowsTheMarkAtRestAndAnOrdinaryTabDoesNot() throws {
        let (store, _, controller, table) = makeController()
        let kept = store.addTab(kind: .today, title: "Kept", url: url("kept"))
        let plain = store.addTab(kind: .today, title: "Plain", url: url("plain"))
        store.setKeptFromAutoArchive(true, for: [kept.id])
        drain()
        let keptRow = try cell(controller, table, kept.id)
        XCTAssertFalse(hosted(keptRow), "the mark needs no live SwiftUI row")
        XCTAssertTrue(keptRow.showsKeepMarkForTesting)
        XCTAssertEqual(keptRow.accessibilityLabel(), "Kept, Kept from Auto-Archive")
        let plainRow = try cell(controller, table, plain.id)
        XCTAssertFalse(plainRow.showsKeepMarkForTesting)
        XCTAssertEqual(plainRow.accessibilityLabel(), "Plain")
    }

    func testTheMarkFollowsTheChoice() throws {
        let (store, _, controller, table) = makeController()
        let tab = store.addTab(kind: .today, title: "Tab", url: url("tab"))
        drain()
        let row = try cell(controller, table, tab.id)
        XCTAssertFalse(row.showsKeepMarkForTesting)
        store.setKeptFromAutoArchive(true, for: [tab.id])
        drain()
        XCTAssertTrue(row.showsKeepMarkForTesting)
        store.setKeptFromAutoArchive(false, for: [tab.id])
        drain()
        XCTAssertFalse(row.showsKeepMarkForTesting)
    }

    /// The mark is small, inside the row's highlight at its trailing edge, and a
    /// long title ends before it.
    func testTheMarkIsSmallAndALongTitleEndsBeforeIt() throws {
        let (store, _, controller, table) = makeController()
        let tab = store.addTab(kind: .today, title: String(repeating: "A very long title ", count: 8), url: url("long"))
        drain()
        let before = try cell(controller, table, tab.id).titleFrameForTesting
        store.setKeptFromAutoArchive(true, for: [tab.id])
        drain()
        let row = try cell(controller, table, tab.id)
        let mark = row.keepMarkFrameForTesting, title = row.titleFrameForTesting
        XCTAssertTrue(row.showsKeepMarkForTesting)
        XCTAssertGreaterThan(mark.width, 0)
        XCTAssertLessThanOrEqual(mark.width, 16)
        XCTAssertLessThanOrEqual(mark.height, 16)
        XCTAssertEqual(mark.maxX, 228 - SidebarMetrics.rowInset - 8, accuracy: 0.5, "8 pt inside the highlight, as the live row")
        XCTAssertEqual(mark.midY, SidebarMetrics.rowPitch / 2, accuracy: 1)
        XCTAssertLessThanOrEqual(title.maxX + SidebarMetrics.iconToText, mark.minX + 0.5)
        XCTAssertLessThan(title.width, before.width, "the title gave the mark its room")
    }

    /// The mark's ink is the row's quiet secondary text, lighter still.
    func testTheMarkIsQuiet() {
        XCTAssertLessThanOrEqual(AutoArchiveKeepMark.pointSize, 10)
        XCTAssertLessThan(AutoArchiveKeepMark.opacity, 1)
        XCTAssertNotNil(AutoArchiveKeepMark.image, "the symbol exists on this macOS")
        XCTAssertEqual(AutoArchiveKeepMark.image?.isTemplate, true)
    }

    /// A pinned tab cannot be kept, so a stale flag draws nothing.
    func testOnlyATodayTabShowsTheMark() throws {
        let (store, _, controller, table) = makeController()
        let tab = store.addTab(kind: .today, title: "Tab", url: url("tab"))
        store.setKeptFromAutoArchive(true, for: [tab.id])
        drain()
        XCTAssertTrue(PlainRowState.read(id: tab.id, model: controller.model, spaceID: store.activeSpaceID,
                                         chrome: controller.context.chrome).showsKeepMark)
        XCTAssertFalse(PlainRowState.read(id: tab.id, model: controller.model, spaceID: store.activeSpaceID,
                                          chrome: controller.context.chrome, isMini: true).showsKeepMark,
                       "the mini column is the icon alone")
        _ = table
    }

    /// While the row is live the SwiftUI row draws the mark, not both.
    func testTheLiveRowDrawsItsOwnMark() throws {
        let (store, _, controller, table) = makeController()
        let tab = store.addTab(kind: .today, title: "Tab", url: url("tab"))
        store.setKeptFromAutoArchive(true, for: [tab.id])
        drain()
        table.layoutSubtreeIfNeeded()
        controller.update(spaceID: store.activeSpaceID, isDragging: true)
        let row = try cell(controller, table, tab.id)
        XCTAssertTrue(hosted(row))
        XCTAssertFalse(row.showsKeepMarkForTesting, "the plain drawing is hidden under the live row")
        controller.update(spaceID: store.activeSpaceID, isDragging: false)
        XCTAssertTrue(try cell(controller, table, tab.id).showsKeepMarkForTesting)
    }
}
