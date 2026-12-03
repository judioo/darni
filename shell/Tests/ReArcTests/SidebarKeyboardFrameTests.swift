import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// QA, 2026-12-03 (check 8): with the keyboard on a favourite's tile the focused element
/// was named for the tile and had the frame `[x, y, 0, 0]`. The key view that stands for a
/// row with no cell of its own knew only the list's rows.
@MainActor
final class SidebarKeyboardFrameTests: XCTestCase {
    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let controller: SidebarListController
        let window: NSWindow
        let grid: NSView
        let favorites: [Tab]
        let tea: Tab
        let group: TabGroupReference

        var keys: SidebarRowKeyView { controller.rowKeys }

        /// What accessibility says has the keyboard in the window, and where it is on screen.
        func focused() throws -> (element: AnyObject, frame: NSRect) {
            let element = try XCTUnwrap(keys.accessibilityFocusedUIElement) as AnyObject
            return (element, try XCTUnwrap(element.accessibilityFrame?() as NSRect?))
        }

        func onScreen(_ view: NSView) -> NSRect { window.convertToScreen(view.convert(view.bounds, to: nil)) }
    }

    private static let sidebarWidth: CGFloat = 228

    /// A browser window's sidebar: three favourites in their grid above the list, as
    /// `SidebarView` lays them out; Today: Tea and the tab group Reading.
    private func make() throws -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-sidebar-frames-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        func tab(_ kind: Tab.Kind, _ title: String) -> Tab {
            store.addTab(kind: kind, title: title, url: URL(string: "https://\(title.lowercased()).test/")!)
        }
        let favorites = [tab(.favorite, "News"), tab(.favorite, "Music"), tab(.favorite, "Maps")]
        let tea = tab(.today, "Tea")
        model.engineHost.adopt(KeyboardTestEngine(url: tea.url), for: tea, profileID: model.profileID(for: tea))
        let grouped = tab(.today, "Grouped")
        let group = try XCTUnwrap(store.createTabGroup(name: "Reading", in: store.activeSpaceID, containing: [grouped.id]))
        model.selectTab(tea.id)

        let chrome = ThemeChromeColors(theme: .default, dark: false)
        let context = SidebarListCellContext(chrome: chrome, window: nil, pager: nil, colorScheme: .light, tint: .blue)
        let controller = SidebarListController(model: model, spaceID: store.activeSpaceID, context: context)
        controller.reduceMotion = true
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: 600)
        let tiles = FavoritesRowView(model: model, draggedTabID: .constant(nil), dropState: .constant(nil))
            .environment(\.themeChrome, chrome)
        let grid = NSHostingView(rootView: tiles)
        grid.frame = NSRect(x: SidebarMetrics.rowInset, y: 620, width: Self.sidebarWidth - 2 * SidebarMetrics.rowInset,
                            height: CGFloat(FavoritesGridLayout.tileHeight))
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 700),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(grid)
        addTeardownBlock { @MainActor in
            controller.invalidate()
            window.close()
        }
        scroll.layoutSubtreeIfNeeded()
        Build1164TestSupport.settle(grid)
        return Made(model: model, controller: controller, window: window, grid: grid, favorites: favorites, tea: tea, group: group)
    }

    func testAFavoritesTileWithTheKeyboardHasTheTilesFrameOnScreen() throws {
        let made = try make()
        // Three tiles in one line of the grid, 6 pt apart, 42 pt tall.
        let layout = FavoritesGridLayout(itemCount: 3, availableWidth: Double(made.grid.bounds.width))
        XCTAssertEqual(layout.columns, 3)
        let grid = made.onScreen(made.grid)
        var frames: [NSRect] = []
        for (index, favorite) in made.favorites.enumerated() {
            XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: favorite.id))
            let focused = try made.focused()
            XCTAssertTrue(focused.element === made.keys, "a tile has no cell: the key view stands for it")
            XCTAssertEqual(made.keys.accessibilityLabel(), favorite.displayTitle)
            let frame = focused.frame
            XCTAssertFalse(frame.isEmpty, "tile \(index) has a frame with a size: \(frame)")
            XCTAssertEqual(frame.width, layout.tileWidth, accuracy: 0.5, "the tile's width")
            XCTAssertEqual(frame.height, FavoritesGridLayout.tileHeight, accuracy: 0.5, "the tile's height")
            XCTAssertEqual(frame.minX, grid.minX + CGFloat(index) * (layout.tileWidth + FavoritesGridLayout.spacing), accuracy: 0.5,
                           "tile \(index)'s place in the line")
            XCTAssertEqual(frame.minY, grid.minY, accuracy: 0.5)
            XCTAssertTrue(grid.insetBy(dx: -0.5, dy: -0.5).contains(frame), "inside the favourites' grid on screen")
            XCTAssertEqual(made.model.sidebarRowScreenFrame(favorite.id, in: nil), frame, "the tile's own place, as its view has it")
            frames.append(frame)
        }
        XCTAssertEqual(Set(frames.map(\.minX)).count, 3, "each tile its own frame")

        // The arrow keys take the frame along.
        made.keys.keyDown(with: KeyboardTestKeys.event(KeyboardTestKeys.left))
        XCTAssertEqual(try made.focused().frame, frames[1])
    }

    func testAListRowWithTheKeyboardHasTheRowsFrameOnScreen() throws {
        let made = try make()
        let table = try XCTUnwrap(made.controller.tableView)
        func rowOnScreen(_ id: UUID) throws -> NSRect {
            let index = try XCTUnwrap(made.controller.rows.firstIndex { $0.id == .item(id) })
            return made.window.convertToScreen(table.convert(table.rect(ofRow: index), to: nil))
        }

        // A tab's row is its own cell.
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        TestWait.forMainQueue(turns: 3)
        var focused = try made.focused()
        XCTAssertTrue(focused.element is SidebarPlainRowCell)
        XCTAssertFalse(focused.frame.isEmpty, "the tab's row has a frame with a size: \(focused.frame)")
        XCTAssertEqual(focused.frame, try rowOnScreen(made.tea.id), "the row's place on screen")

        // A tab group's row has no cell of its own: the key view stands for it, at the row.
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.group.id))
        focused = try made.focused()
        XCTAssertTrue(focused.element === made.keys)
        XCTAssertFalse(focused.frame.isEmpty, "the group's row has a frame with a size: \(focused.frame)")
        XCTAssertEqual(focused.frame, try rowOnScreen(made.group.id))
        XCTAssertNotEqual(focused.frame, try rowOnScreen(made.tea.id))
        XCTAssertTrue(made.onScreen(table).contains(focused.frame))
    }

    func testAStopThatIsDrawnNowhereHasNoFrameOfItsOwn() throws {
        let made = try make()
        XCTAssertNil(made.model.sidebarRowScreenFrame(UUID(), in: nil))
        XCTAssertNil(made.model.sidebarRowScreenFrame(made.favorites[0].id, in: SidebarWindowID(UUID())), "another window's tile")
        // A grid that left takes its tiles' places with it.
        made.grid.removeFromSuperview()
        XCTAssertNil(made.model.sidebarRowScreenFrame(made.favorites[0].id, in: nil))
    }

    func testAPrivateWindowsRowWithTheKeyboardHasTheRowsFrameOnScreen() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-frames-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let engines = ["one", "two", "three"].map { (name: String) in KeyboardTestEngine(url: URL(string: "https://\(name).test/")!, title: name) }
        let privateWindow = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, tab: PrivateTab(engine: engines[0]))
        privateWindow.add(PrivateTab(engine: engines[1]), select: false)
        privateWindow.add(PrivateTab(engine: engines[2]), select: false)
        model.privateWindows[privateWindow.id] = privateWindow
        let tabs = privateWindow.tabs

        let view = PrivateSidebarView(model: model, window: privateWindow)
            .environment(\.themeChrome, ThemeChromeColors(theme: .default, dark: true))
            .frame(width: Self.sidebarWidth, height: 500)
        try Build1164TestSupport.hosted(view, size: NSSize(width: Self.sidebarWidth, height: 500)) { host, window in
            AccessibilityTree.setAssistiveClient(true)
            defer { AccessibilityTree.setAssistiveClient(false) }
            let sidebar = window.convertToScreen(host.convert(host.bounds, to: nil))
            var frames: [NSRect] = []
            for tab in tabs {
                // The sidebar's own key view, in this window.
                XCTAssertTrue(model.holdKeyboard(onSidebarRow: tab.id, in: window))
                let keys = try XCTUnwrap(window.firstResponder as? SidebarRowKeyView)
                let element = try XCTUnwrap(keys.accessibilityFocusedUIElement) as AnyObject
                XCTAssertTrue(element === keys, "a private row has no cell: the key view stands for it")
                XCTAssertEqual(keys.accessibilityLabel(), tab.title)
                let frame = keys.accessibilityFrame()
                XCTAssertFalse(frame.isEmpty, "the row has a frame with a size: \(frame)")
                XCTAssertEqual(frame.height, SidebarMetrics.rowPitch, accuracy: 0.5, "one row tall")
                XCTAssertEqual(frame.width, Self.sidebarWidth - 2 * SidebarMetrics.rowInset, accuracy: 0.5, "the row's width")
                XCTAssertEqual(frame.minX, sidebar.minX + SidebarMetrics.rowInset, accuracy: 0.5)
                XCTAssertTrue(sidebar.contains(frame), "inside the sidebar on screen")
                // The row's own element, as VoiceOver finds it by the tab's name, is at the same place.
                _ = host.accessibilityChildren()
                Build1164TestSupport.settle(host)
                let rowElement = try XCTUnwrap(AccessibilityTree.element(labelled: tab.title, in: host), "the row \(tab.title)")
                let rowFrame = try XCTUnwrap(rowElement.accessibilityFrame?() as NSRect?)
                XCTAssertEqual(frame.midY, rowFrame.midY, accuracy: 1, "at the row named \(tab.title)")
                XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(rowFrame), "the row's element \(rowFrame) lies in \(frame)")
                frames.append(frame)
            }
            // Three rows, top to bottom, one pitch apart.
            XCTAssertEqual(frames[0].minY - frames[1].minY, SidebarMetrics.rowPitch, accuracy: 0.5)
            XCTAssertEqual(frames[1].minY - frames[2].minY, SidebarMetrics.rowPitch, accuracy: 0.5)
            // ↓ and ↑ take the frame along.
            let keys = try XCTUnwrap(window.firstResponder as? SidebarRowKeyView)
            keys.keyDown(with: KeyboardTestKeys.event(KeyboardTestKeys.up))
            XCTAssertEqual(keys.accessibilityFrame(), frames[1])
        }
    }
}
