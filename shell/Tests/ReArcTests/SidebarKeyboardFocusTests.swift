import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Stands for the page's view: it has the keyboard until something takes it.
final class KeyboardTestPageView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// A page that records being given the keyboard back.
final class KeyboardTestEngine: WebEngine, PageFocusing {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()
    var focused = 0

    init(url: URL?, title: String? = nil) {
        currentURL = url
        pageTitle = title
    }

    func focusPage() -> Bool {
        focused += 1
        return true
    }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) {}
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) {}
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

enum KeyboardTestKeys {
    static let up: UInt16 = 126, down: UInt16 = 125, left: UInt16 = 123, right: UInt16 = 124
    static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53, space: UInt16 = 49

    static func event(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }
}

/// Owner, 2026-12-03 (release clips): after a tab group was renamed the keyboard stayed on
/// its row and nothing showed where it was, and the arrow keys did not move between rows.
/// The sidebar's list, laid out in a window off every screen and never ordered in, with its
/// key view driven by key-down events as AppKit would hand them to the first responder.
@MainActor
final class SidebarKeyboardFocusTests: XCTestCase {
    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let controller: SidebarListController
        let window: NSWindow
        let page: KeyboardTestPageView
        let engine: KeyboardTestEngine
        let favorites: [Tab]
        let mail: Tab
        let folder: SidebarFolder
        let docA: Tab
        let docB: Tab
        let tea: Tab
        let coffee: Tab
        let group: TabGroupReference
        let grouped: Tab

        var store: SidebarStore { model.store }
        var keys: SidebarRowKeyView { controller.rowKeys }
        /// The row the keyboard is on, as the rows that draw the ring read it.
        var row: UUID? { model.sidebarKeyboardRow(in: nil) }
        /// The list's item rows, top to bottom.
        var listed: [UUID] {
            controller.rows.compactMap { row in
                if case .item(let item, _) = row { return item.id }
                return nil
            }
        }

        func press(_ keyCode: UInt16) { keys.keyDown(with: KeyboardTestKeys.event(keyCode)) }

        func cell(_ id: UUID) -> SidebarPlainRowCell? {
            guard let table = controller.tableView, let index = controller.rows.firstIndex(where: { $0.id == .item(id) }) else { return nil }
            return table.view(atColumn: 0, row: index, makeIfNecessary: true) as? SidebarPlainRowCell
        }
    }

    /// A browser window as far as the keyboard goes. Three favourites; Pinned: Mail and an
    /// open folder Work holding Doc A and Doc B; Today: Tea (shown), Coffee and the open tab
    /// group Reading with one tab.
    private func make() throws -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-sidebar-keys-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        func tab(_ kind: Tab.Kind, _ title: String) -> Tab {
            store.addTab(kind: kind, title: title, url: URL(string: "https://\(title.lowercased().replacingOccurrences(of: " ", with: "-")).test/")!)
        }
        let favorites = [tab(.favorite, "News"), tab(.favorite, "Music"), tab(.favorite, "Maps")]
        let mail = tab(.pinned, "Mail")
        let docA = tab(.pinned, "Doc A"), docB = tab(.pinned, "Doc B")
        let folder = try XCTUnwrap(store.createFolder(title: "Work", containing: [docA.id, docB.id]))
        if !store.isFolderExpanded(folder.id) { store.toggleFolderExpanded(folder.id) }
        let tea = tab(.today, "Tea")
        let engine = KeyboardTestEngine(url: tea.url)
        model.engineHost.adopt(engine, for: tea, profileID: model.profileID(for: tea))
        let coffee = tab(.today, "Coffee")
        let grouped = tab(.today, "Grouped")
        let group = try XCTUnwrap(store.createTabGroup(name: "Reading", in: store.activeSpaceID, containing: [grouped.id]))
        if !store.isTabGroupExpanded(group.id) { model.toggleTabGroupExpanded(group.id) }
        model.selectTab(tea.id)

        let context = SidebarListCellContext(chrome: ThemeChromeColors(theme: .default, dark: false), window: nil, pager: nil,
                                             colorScheme: .light, tint: .blue)
        let controller = SidebarListController(model: model, spaceID: store.activeSpaceID, context: context)
        controller.reduceMotion = true
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 228, height: 700)
        let page = KeyboardTestPageView(frame: NSRect(x: 228, y: 0, width: 600, height: 700))
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 700),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(page)
        addTeardownBlock { @MainActor in
            controller.invalidate()
            window.close()
        }
        scroll.layoutSubtreeIfNeeded()
        TestWait.forMainQueue(turns: 3)
        XCTAssertTrue(window.makeFirstResponder(page))
        let made = Made(model: model, controller: controller, window: window, page: page, engine: engine, favorites: favorites,
                        mail: mail, folder: folder, docA: docA, docB: docB, tea: tea, coffee: coffee, group: group, grouped: grouped)
        XCTAssertEqual(Array(made.listed.prefix(4)), [mail.id, folder.id, docA.id, docB.id], "Pinned, the open folder's tabs under it")
        XCTAssertEqual(Set(made.listed.dropFirst(4)), [tea.id, coffee.id, group.id, grouped.id], "then Today")
        XCTAssertNil(made.row, "the page has the keyboard")
        return made
    }

    // MARK: Up and Down

    func testDownMovesTheKeyboardThroughFavoritesPinnedAndTodayAndThroughAnOpenFolder() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.favorites[0].id))
        XCTAssertTrue(made.window.firstResponder === made.keys, "the sidebar has the keyboard")
        XCTAssertEqual(made.row, made.favorites[0].id)
        var visited: [UUID] = []
        for _ in 0 ..< made.listed.count {
            made.press(KeyboardTestKeys.down)
            visited.append(try XCTUnwrap(made.row))
        }
        // The three favourites are one line of tiles: Down leaves it for the list, then
        // every row in turn, Pinned and Today, the folder's tabs between.
        XCTAssertEqual(visited, made.listed)
        made.press(KeyboardTestKeys.down)
        XCTAssertEqual(made.row, made.listed.last, "the last row is the end")
        XCTAssertTrue(made.window.firstResponder === made.keys, "and the keyboard is still the sidebar's")
    }

    func testUpMovesBackThroughTheListAndIntoTheFavorites() throws {
        let made = try make()
        let last = try XCTUnwrap(made.listed.last)
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: last))
        var visited: [UUID] = []
        for _ in 0 ..< made.listed.count {
            made.press(KeyboardTestKeys.up)
            visited.append(try XCTUnwrap(made.row))
        }
        XCTAssertEqual(visited, Array(made.listed.reversed().dropFirst()) + [made.favorites[0].id])
        made.press(KeyboardTestKeys.up)
        XCTAssertEqual(made.row, made.favorites[0].id, "the favourites' first line is the top")
    }

    func testRightAndLeftGoFromTileToTileAmongTheFavorites() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.favorites[0].id))
        made.press(KeyboardTestKeys.right)
        XCTAssertEqual(made.row, made.favorites[1].id)
        made.press(KeyboardTestKeys.right)
        made.press(KeyboardTestKeys.right)
        XCTAssertEqual(made.row, made.favorites[2].id, "the last tile is the end")
        made.press(KeyboardTestKeys.left)
        XCTAssertEqual(made.row, made.favorites[1].id)
    }

    func testTheStopsAreTheFavoritesAsTheirGridHasThemThenTheRows() throws {
        let made = try make()
        let stops = made.controller.keyboardStops()
        XCTAssertEqual(stops.favorites, made.favorites.map(\.id))
        XCTAssertEqual(stops.favoriteColumns, 3, "three tiles fit one line of a 228 pt sidebar")
        XCTAssertEqual(stops.rows.map(\.id), made.listed)
        XCTAssertEqual(stops.rows.first { $0.id == made.folder.id }?.isExpanded, true)
        XCTAssertEqual(stops.rows.first { $0.id == made.group.id }?.isExpanded, true)
        XCTAssertNil(stops.rows.first { $0.id == made.tea.id }?.isExpanded)
        XCTAssertEqual(stops.rows.first { $0.id == made.docA.id }?.depth, 1)
    }

    // MARK: Right and Left

    func testLeftClosesAFolderAndRightOpensItAndStepsIn() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.docB.id))
        made.press(KeyboardTestKeys.left)
        XCTAssertEqual(made.row, made.folder.id, "from a tab in the folder to the folder")
        XCTAssertTrue(made.store.isFolderExpanded(made.folder.id))

        made.press(KeyboardTestKeys.left)
        XCTAssertFalse(made.store.isFolderExpanded(made.folder.id), "Left closes it")
        XCTAssertEqual(made.row, made.folder.id, "the keyboard stays on the folder")
        TestWait.forMainQueue(turns: 3)
        XCTAssertFalse(made.listed.contains(made.docA.id), "its tabs left the list")
        XCTAssertEqual(made.row, made.folder.id)
        made.press(KeyboardTestKeys.left)
        XCTAssertEqual(made.row, made.folder.id, "a closed folder at the top level: nothing")

        made.press(KeyboardTestKeys.right)
        XCTAssertTrue(made.store.isFolderExpanded(made.folder.id), "Right opens it")
        XCTAssertEqual(made.row, made.folder.id)
        TestWait.forMainQueue(turns: 3)
        made.press(KeyboardTestKeys.right)
        XCTAssertEqual(made.row, made.docA.id, "Right on an open folder steps into it")
        made.press(KeyboardTestKeys.right)
        XCTAssertEqual(made.row, made.docA.id, "a tab does not open")
    }

    func testLeftAndRightCloseAndOpenATabGroup() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.grouped.id))
        made.press(KeyboardTestKeys.left)
        XCTAssertEqual(made.row, made.group.id, "from the group's tab to the group")
        made.press(KeyboardTestKeys.left)
        XCTAssertFalse(made.store.isTabGroupExpanded(made.group.id))
        TestWait.forMainQueue(turns: 3)
        XCTAssertFalse(made.listed.contains(made.grouped.id))
        XCTAssertEqual(made.row, made.group.id)
        made.press(KeyboardTestKeys.right)
        XCTAssertTrue(made.store.isTabGroupExpanded(made.group.id))
        TestWait.forMainQueue(turns: 3)
        made.press(KeyboardTestKeys.right)
        XCTAssertEqual(made.row, made.grouped.id)
    }

    // MARK: Return, Space, Esc

    func testReturnShowsTheRowsTabAndTheKeyboardStaysInTheSidebar() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        made.keys.rowID = made.coffee.id
        XCTAssertEqual(made.store.selectedTabID, made.tea.id, "moving the keyboard shows no other tab")
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertEqual(made.store.selectedTabID, made.coffee.id, "Return shows it")
        XCTAssertEqual(made.row, made.coffee.id)
        XCTAssertTrue(made.window.firstResponder === made.keys)

        made.keys.rowID = made.mail.id
        made.keys.keyDown(with: KeyboardTestKeys.event(KeyboardTestKeys.enter))
        XCTAssertEqual(made.store.selectedTabID, made.mail.id, "the keypad's Enter too")

        made.keys.rowID = made.favorites[1].id
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertEqual(made.store.selectedTabID, made.favorites[1].id, "a favourite's tab")
    }

    func testReturnOnAFolderOrATabGroupOpensAndClosesItAsAClickDoes() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.folder.id))
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertFalse(made.store.isFolderExpanded(made.folder.id))
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertTrue(made.store.isFolderExpanded(made.folder.id))
        made.keys.rowID = made.group.id
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertFalse(made.store.isTabGroupExpanded(made.group.id))
        XCTAssertEqual(made.store.selectedTabID, made.tea.id, "no tab was shown for it")
    }

    func testReturnOnASplitShowsTheSplitAndAPaneStandsForItsSplitsRow() throws {
        let made = try make()
        let split = try XCTUnwrap(made.store.createSplit(tabIDs: [made.tea.id, made.coffee.id], orientation: .horizontal))
        TestWait.forMainQueue(turns: 3)
        XCTAssertTrue(made.listed.contains(split.id))
        made.model.selectTab(made.mail.id)
        // A pane's rename ends on the pane's tab: the keyboard is on the split's row.
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.coffee.id))
        XCTAssertEqual(made.row, split.id)
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertEqual(made.store.selectedItemID(in: nil), split.id)
    }

    func testOnlyThePlainArrowsAndReturnAreTheSidebarsKeys() {
        typealias Keys = KeyboardTestKeys
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.up)), .up)
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.down)), .down)
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.left)), .left)
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.right)), .right)
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.returnKey)), .open)
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.enter)), .open)
        // The arrow keys carry these two flags on a real keyboard.
        XCTAssertEqual(SidebarRowKeyView.key(for: Keys.event(Keys.down, [.numericPad, .function])), .down)
        // Space does nothing new: it is not the sidebar's key, and goes on as any other key does.
        XCTAssertNil(SidebarRowKeyView.key(for: Keys.event(Keys.space)))
        XCTAssertNil(SidebarRowKeyView.key(for: Keys.event(0)), "a letter")
        // With ⌘, ⌥, ⌃ or ⇧ the key is a shortcut's (⌥⌘↓ is Next Tab), not the sidebar's.
        for flags in [NSEvent.ModifierFlags.command, .option, .control, .shift, [.command, .option]] {
            XCTAssertNil(SidebarRowKeyView.key(for: Keys.event(Keys.down, flags)))
            XCTAssertNil(SidebarRowKeyView.key(for: Keys.event(Keys.returnKey, flags)))
        }
    }

    func testEscGivesTheKeyboardBackToThePageAndTheRingGoes() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.coffee.id))
        made.press(KeyboardTestKeys.escape)
        TestWait.until("the page is asked to take the keyboard") { made.engine.focused == 1 }
        XCTAssertEqual(made.engine.focused, 1)
        // The page's view taking it ends the sidebar's hold.
        XCTAssertTrue(made.window.makeFirstResponder(made.page))
        XCTAssertNil(made.row)
        XCTAssertNil(made.keys.rowID)
        TestWait.forMainQueue(turns: 3)
        XCTAssertEqual(made.cell(made.coffee.id)?.showsKeyboardRingForTesting, false)
    }

    // MARK: The ring

    func testTheRowWithTheKeyboardDrawsTheRingAndNoOtherRowDoes() throws {
        let made = try make()
        let plain = [made.mail.id, made.folder.id, made.docA.id, made.docB.id, made.tea.id, made.coffee.id]
        for id in plain { XCTAssertEqual(made.cell(id)?.showsKeyboardRingForTesting, false, "no ring while the page has the keyboard") }

        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.mail.id))
        TestWait.forMainQueue(turns: 3)
        XCTAssertEqual(made.cell(made.mail.id)?.showsKeyboardRingForTesting, true)
        for id in plain.dropFirst() { XCTAssertEqual(made.cell(id)?.showsKeyboardRingForTesting, false) }

        made.press(KeyboardTestKeys.down)
        TestWait.forMainQueue(turns: 3)
        XCTAssertEqual(made.cell(made.mail.id)?.showsKeyboardRingForTesting, false, "the ring moved")
        XCTAssertEqual(made.cell(made.folder.id)?.showsKeyboardRingForTesting, true, "a folder's row shows it too")

        // The shown tab's row keeps its selected fill under the ring.
        made.keys.rowID = made.tea.id
        TestWait.forMainQueue(turns: 3)
        XCTAssertEqual(made.cell(made.tea.id)?.showsKeyboardRingForTesting, true)
        XCTAssertEqual(made.cell(made.tea.id)?.isAccessibilitySelected(), true)
    }

    func testTheRingIsTheSpacesAccentOnTheRowsHighlightNotTheSystemsFocusRing() throws {
        let fill = SidebarRowFillView(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        let accent = NSColor(ThemeChromeColors(theme: .default, dark: false).accent)
            .withAlphaComponent(SidebarKeyboardRing.opacity).cgColor
        fill.ringColor = accent
        fill.selectedColor = NSColor.white.cgColor
        fill.style = .selected
        fill.updateLayer()
        XCTAssertEqual(fill.layer?.borderWidth, 0, "no line without the keyboard")
        fill.showsRing = true
        fill.updateLayer()
        XCTAssertEqual(fill.layer?.borderWidth, SidebarKeyboardRing.lineWidth)
        XCTAssertEqual(fill.layer?.borderColor, accent)
        XCTAssertEqual(fill.layer?.cornerRadius, SidebarKeyboardRing.cornerRadius, "the highlight's own rounded rectangle")
        XCTAssertNotNil(fill.layer?.backgroundColor, "over the row's fill, which stays")
        fill.showsRing = false
        fill.updateLayer()
        XCTAssertEqual(fill.layer?.borderWidth, 0)

        let made = try make()
        XCTAssertEqual(made.controller.tableView?.focusRingType, NSFocusRingType.none, "the table draws no ring of the system's")
        XCTAssertEqual(made.keys.focusRingType, NSFocusRingType.none)
    }

    /// A tab group's header is a SwiftUI row: its ring is SwiftUI's, drawn over the header.
    func testATabGroupsRowDrawsTheRing() throws {
        let made = try make()
        let table = try XCTUnwrap(made.controller.tableView)
        let index = try XCTUnwrap(made.controller.rows.firstIndex { $0.id == .item(made.group.id) })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: index, makeIfNecessary: true))
        func picture() throws -> Data {
            cell.layoutSubtreeIfNeeded()
            TestWait.forMainQueue(turns: 3)
            let bitmap = try XCTUnwrap(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.tiffRepresentation)
        }
        let plain = try picture()
        XCTAssertEqual(try picture(), plain, "the row draws the same twice")
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.group.id))
        XCTAssertNotEqual(try picture(), plain, "with the keyboard on it the row draws the ring")
        made.press(KeyboardTestKeys.up)
        XCTAssertNotEqual(made.row, made.group.id)
        XCTAssertEqual(try picture(), plain, "and no longer when the keyboard moved on")
    }

    func testAFavoritesTileDrawsTheRing() throws {
        let made = try make()
        let view = FavoritesRowView(model: made.model, draggedTabID: .constant(nil), dropState: .constant(nil))
            .environment(\.themeChrome, ThemeChromeColors(theme: .default, dark: false))
            .frame(width: 212)
        try Build1164TestSupport.hosted(view, size: NSSize(width: 212, height: 60)) { host, _ in
            func picture() throws -> Data {
                Build1164TestSupport.settle(host)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.tiffRepresentation)
            }
            let plain = try picture()
            XCTAssertEqual(try picture(), plain)
            made.model.setSidebarKeyboardRow(made.favorites[1].id, in: nil)
            XCTAssertNotEqual(try picture(), plain, "the tile with the keyboard draws the ring")
            made.model.setSidebarKeyboardRow(nil, in: nil)
            XCTAssertEqual(try picture(), plain)
        }
    }

    func testTheRingSitsOnEachKindOfRowsHighlight() {
        let tab = Tab(kind: .today, title: "T", url: URL(string: "https://t.test/")!)
        XCTAssertEqual(SidebarEntryRow.ringInset(.tab(tab)), 2.5, "36 pt of the 41 pt pitch")
        XCTAssertEqual(SidebarEntryRow.ringInset(.folder(SidebarFolder(title: "F"))), 2.5)
        XCTAssertEqual(SidebarKeyboardRing.lineWidth, 1.5)
        XCTAssertEqual(SidebarKeyboardRing.cornerRadius, 8)
    }

    // MARK: Rename

    func testARenameEndedWithReturnLeavesTheKeyboardOnTheRowAndTheRowShowsIt() throws {
        let made = try make()
        made.model.beginRename(.tab(made.coffee.id))
        let rename = try XCTUnwrap(SidebarRowRename(row: made.coffee.id, model: made.model))
        rename.onChange("Espresso")
        rename.onEnd(.commit, true)
        XCTAssertEqual(made.store.tab(withID: made.coffee.id)?.displayTitle, "Espresso")
        XCTAssertTrue(made.window.firstResponder === made.keys, "the keyboard is the sidebar's, not the page's")
        XCTAssertEqual(made.row, made.coffee.id, "on the renamed row")
        TestWait.forMainQueue(turns: 3)
        XCTAssertTrue(made.window.firstResponder === made.keys, "it stays there")
        XCTAssertEqual(made.engine.focused, 0, "nothing hands the page the keyboard")
        XCTAssertEqual(made.cell(made.coffee.id)?.showsKeyboardRingForTesting, true, "and the row shows it")
        // The arrow keys go on from there.
        let index = try XCTUnwrap(made.listed.firstIndex(of: made.coffee.id))
        made.press(KeyboardTestKeys.up)
        XCTAssertEqual(made.row, made.listed[index - 1])
    }

    func testAFoldersRenameEndedWithReturnLeavesTheKeyboardOnTheFolder() throws {
        let made = try make()
        made.model.beginRename(.folder(made.folder.id))
        let rename = try XCTUnwrap(SidebarRowRename(row: made.folder.id, model: made.model))
        rename.onEnd(.commit, true)
        XCTAssertTrue(made.window.firstResponder === made.keys)
        XCTAssertEqual(made.row, made.folder.id)
    }

    func testAFavoritesRenameEndedWithReturnLeavesTheKeyboardOnItsTile() throws {
        let made = try make()
        made.model.beginRename(.tab(made.favorites[2].id))
        let rename = try XCTUnwrap(SidebarRowRename(row: made.favorites[2].id, model: made.model))
        rename.onEnd(.commit, true)
        XCTAssertTrue(made.window.firstResponder === made.keys)
        XCTAssertEqual(made.row, made.favorites[2].id)
    }

    func testATabGroupsRenameEndedWithReturnShowsTheKeyboardOnItsRow() throws {
        let made = try make()
        made.model.editTabGroup(made.group.groupID, from: made.group.id)
        made.model.endTabGroupEditingByReturn(anchorID: made.group.id, fromSidebarRow: true)
        XCTAssertTrue(made.window.firstResponder === made.keys)
        XCTAssertEqual(made.row, made.group.id, "the group's row draws the ring (testATabGroupsRowDrawsTheRing)")
        made.press(KeyboardTestKeys.down)
        XCTAssertEqual(made.row, made.grouped.id, "and the arrow keys move from it")
    }

    func testARenameEndedWithEscOrAClickAwayGivesThePageTheKeyboardAsBefore() throws {
        let made = try make()
        made.model.beginRename(.tab(made.coffee.id))
        var rename = try XCTUnwrap(SidebarRowRename(row: made.coffee.id, model: made.model))
        rename.onChange("Espresso")
        rename.onEnd(.cancel, true)
        XCTAssertEqual(made.store.tab(withID: made.coffee.id)?.displayTitle, "Coffee", "Esc keeps the old name")
        XCTAssertNil(made.row, "Esc: the sidebar does not take the keyboard")
        TestWait.until("the page is asked to take the keyboard") { made.engine.focused == 1 }

        // Focus leaving the field (a click elsewhere, Tab): saved, and nothing moves the keyboard.
        made.model.beginRename(.tab(made.coffee.id))
        rename = try XCTUnwrap(SidebarRowRename(row: made.coffee.id, model: made.model))
        rename.onEnd(.commit, false)
        TestWait.forMainQueue(turns: 2)
        XCTAssertNil(made.row)
        XCTAssertTrue(made.window.firstResponder === made.page)
        XCTAssertEqual(made.engine.focused, 1)
    }

    /// The row's own field, as it is on screen: Return typed in it ends the edit and the
    /// keyboard is on the row, not left with the field's window.
    func testReturnTypedInTheRowsFieldLeavesTheKeyboardOnTheRow() throws {
        let made = try make()
        made.model.beginRename(.tab(made.coffee.id))
        func field(in view: NSView) -> SidebarRenameTextField? {
            if let field = view as? SidebarRenameTextField { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        var found: SidebarRenameTextField?
        TestWait.until("the row shows its field, with the keyboard in it") {
            made.controller.tableView?.layoutSubtreeIfNeeded()
            found = made.controller.tableView.flatMap(field(in:))
            return found?.currentEditor() != nil
        }
        let name = try XCTUnwrap(found)
        let editor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        XCTAssertTrue(made.window.firstResponder === editor)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(made.model.inlineRename, "the edit ended")
        XCTAssertTrue(made.window.firstResponder === made.keys, "the keyboard is on the row")
        XCTAssertEqual(made.row, made.coffee.id)
        TestWait.forMainQueue(turns: 3)
        XCTAssertTrue(made.window.firstResponder === made.keys, "and stays there once the field is gone")
        XCTAssertEqual(made.row, made.coffee.id)
    }

    // MARK: Clicks and selections keep working

    func testAClickOnARowDoesNotGiveTheSidebarTheKeyboard() throws {
        let made = try make()
        var ran = 0
        made.model.handleRowClick(made.coffee.id, in: nil, modifiers: []) { ran += 1 }
        XCTAssertEqual(ran, 1, "the click's own action")
        XCTAssertNil(made.row)
        XCTAssertTrue(made.window.firstResponder === made.page)
    }

    func testAPlainClickWhileTheSidebarHasTheKeyboardMovesItToTheClickedRow() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.mail.id))
        var ran = 0
        made.model.handleRowClick(made.coffee.id, in: nil, modifiers: []) { ran += 1 }
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(made.row, made.coffee.id)
        XCTAssertTrue(made.window.firstResponder === made.keys)
    }

    func testCommandAndShiftClicksStillSelectAndTheSelectionTakesTheKeyboard() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.mail.id))
        var ran = 0
        made.model.handleRowClick(made.coffee.id, in: nil, modifiers: .command) { ran += 1 }
        XCTAssertEqual(ran, 0, "⌘-click selects; it shows no tab")
        XCTAssertTrue(made.store.isMultiSelected(made.coffee.id, in: nil))
        XCTAssertEqual(made.row, made.mail.id, "and does not move the keyboard's row")
        // The selection holds the keyboard for ⌘C and Esc, as before: the ring goes.
        TestWait.until("the selection's key view has the keyboard") { made.window.firstResponder is SidebarSelectionKeyView }
        XCTAssertNil(made.row)

        made.model.handleRowClick(made.mail.id, in: nil, modifiers: .shift) { ran += 1 }
        XCTAssertEqual(ran, 0, "⇧-click extends")
        XCTAssertTrue(made.store.isMultiSelected(made.mail.id, in: nil))

        made.model.handleRowClick(made.coffee.id, in: nil, modifiers: [.control, .shift]) { ran += 1 }
        XCTAssertEqual(ran, 0, "⌃⇧-click deselects the row")
        XCTAssertFalse(made.store.isMultiSelected(made.coffee.id, in: nil))
        XCTAssertNil(made.row)
    }

    // MARK: A row that leaves

    func testTheKeyboardMovesToTheNearestRowWhenItsRowLeavesTheList() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.docB.id))
        // A click closes the folder around it.
        made.store.toggleFolderExpanded(made.folder.id)
        TestWait.until("the keyboard is on the folder") { made.row == made.folder.id }
        XCTAssertTrue(made.window.firstResponder === made.keys)

        // Its tab closes.
        made.keys.rowID = made.mail.id
        made.store.closeTab(made.mail.id)
        TestWait.until("the keyboard is on a row that is left") { made.row != made.mail.id }
        XCTAssertEqual(made.row, made.favorites[2].id, "the stop before it: the last favourite")
        XCTAssertTrue(made.window.firstResponder === made.keys)
    }

    func testAKeyAfterTheWindowWentToAnotherSpaceMovesNothing() throws {
        let made = try make()
        let other = made.store.addSpace(name: "Other")
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.mail.id))
        made.model.selectSpace(other.id)
        XCTAssertNotEqual(made.model.space(in: nil).id, made.controller.spaceID)
        made.press(KeyboardTestKeys.down)
        XCTAssertNotEqual(made.row, made.folder.id, "the list's space is not shown: its rows take no keys")
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: made.mail.id), "nor the keyboard")
    }

    // MARK: Which list

    func testOnlyTheListInTheAskedWindowTakesTheKeyboard() throws {
        let made = try make()
        let other = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 100, height: 100),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: made.tea.id, in: other), "another window's rename")
        XCTAssertTrue(made.window.firstResponder === made.page)
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id, in: made.window))
        XCTAssertEqual(made.row, made.tea.id)
    }

    func testAListThatLeavesTakesItsRingWithIt() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        made.controller.invalidate()
        XCTAssertNil(made.row, "no row is left drawing the ring")
        XCTAssertTrue(made.model.sidebarKeyboardRows.isEmpty)
    }

    func testAListHiddenUnderTheLibraryDoesNotTakeTheKeyboard() throws {
        let made = try make()
        let scroll = try XCTUnwrap(made.controller.tableView?.enclosingScrollView)
        scroll.isHidden = true
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        XCTAssertTrue(made.window.firstResponder === made.page)
        scroll.isHidden = false
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
    }

    func testRevealCurrentTabPutsTheKeyboardOnTheShownTabsRow() throws {
        let made = try make()
        made.model.keyWindowProvider = { made.window }
        let item = try XCTUnwrap(ShellMenus.sidebar(made.model).flatMap { $0 }.first { $0.title == "Reveal Current Tab" },
                                 "View › Reveal Current Tab")
        XCTAssertNil(item.key, "no key of its own yet")
        item.action()
        XCTAssertTrue(made.window.firstResponder === made.keys)
        XCTAssertEqual(made.row, made.tea.id, "the shown tab's row")
        made.press(KeyboardTestKeys.escape)
        TestWait.until("the page is asked to take the keyboard") { made.engine.focused == 1 }
    }

    // MARK: VoiceOver

    func testTheRowWithTheKeyboardIsTheAccessibilityFocus() throws {
        let made = try make()
        XCTAssertFalse(made.keys.isAccessibilityElement(), "nothing of the sidebar's while the page has the keyboard")
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.coffee.id))
        TestWait.forMainQueue(turns: 3)
        // A tab's row is its own element: the window's focused element is that row.
        let cell = try XCTUnwrap(made.cell(made.coffee.id))
        XCTAssertTrue(made.keys.accessibilityFocusedUIElement as? SidebarPlainRowCell === cell)
        XCTAssertTrue(cell.isAccessibilityElement())
        XCTAssertTrue(cell.isAccessibilityFocused())
        XCTAssertEqual(cell.accessibilityLabel(), "Coffee")
        XCTAssertEqual(made.cell(made.tea.id)?.isAccessibilityFocused(), false)
        XCTAssertFalse(made.keys.isAccessibilityElement(), "the key view stands aside for the row")

        // A folder's row says whether it is open.
        made.keys.rowID = made.folder.id
        TestWait.forMainQueue(turns: 3)
        let folder = try XCTUnwrap(made.cell(made.folder.id))
        XCTAssertTrue(made.keys.accessibilityFocusedUIElement as? SidebarPlainRowCell === folder)
        XCTAssertEqual(folder.accessibilityLabel(), "Work")
        XCTAssertEqual(folder.accessibilityValue() as? String, "expanded")
        XCTAssertEqual(cell.isAccessibilityFocused(), false, "the focus left the tab's row")
    }

    func testForARowWithNoCellOfItsOwnTheKeyViewStandsForTheRow() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.group.id))
        XCTAssertTrue(made.keys.accessibilityFocusedUIElement as? SidebarRowKeyView === made.keys)
        XCTAssertTrue(made.keys.isAccessibilityElement())
        XCTAssertTrue(made.keys.isAccessibilityFocused())
        XCTAssertEqual(made.keys.accessibilityRole(), .button)
        XCTAssertEqual(made.keys.accessibilityLabel(), "Tab group Reading, \(TabGroup.countText(1))", "as the group's own row says it")
        XCTAssertEqual(made.keys.accessibilityValue() as? String, "expanded")
        XCTAssertGreaterThan(made.keys.accessibilityFrame().height, 30, "the row's place on screen")
        XCTAssertTrue(made.keys.accessibilityPerformPress(), "a press is Return")
        XCTAssertFalse(made.store.isTabGroupExpanded(made.group.id))
        XCTAssertEqual(made.keys.accessibilityValue() as? String, "collapsed")

        made.keys.rowID = made.favorites[0].id
        XCTAssertEqual(made.keys.accessibilityLabel(), "News", "a favourite's tile")
        XCTAssertTrue(made.keys.accessibilityFocusedUIElement as? SidebarRowKeyView === made.keys)
        XCTAssertTrue(made.keys.accessibilityPerformPress())
        XCTAssertEqual(made.store.selectedTabID, made.favorites[0].id)
    }
}

/// A private window's sidebar has the same keys, within its own tabs.
@MainActor
final class PrivateSidebarKeyboardTests: XCTestCase {
    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let privateWindow: PrivateWindowModel
        let keyboard: PrivateSidebarKeyboard
        let window: NSWindow
        let page: KeyboardTestPageView
        let engines: [KeyboardTestEngine]

        var tabs: [PrivateTab] { privateWindow.tabs }
        var row: UUID? { model.sidebarKeyboardRow(in: privateWindow.sidebarID) }
        func press(_ keyCode: UInt16) { keyboard.keys.keyDown(with: KeyboardTestKeys.event(keyCode)) }
    }

    private func make() -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let browserTab = store.addTab(kind: .today, title: "Start", url: URL(string: "https://start.test/")!)
        store.selectTab(browserTab.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-keys-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let engines = ["one", "two", "three"].map { (name: String) in KeyboardTestEngine(url: URL(string: "https://\(name).test/")!, title: name) }
        let privateWindow = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, tab: PrivateTab(engine: engines[0]))
        privateWindow.add(PrivateTab(engine: engines[1]), select: false)
        privateWindow.add(PrivateTab(engine: engines[2]), select: false)
        model.privateWindows[privateWindow.id] = privateWindow

        let keyboard = PrivateSidebarKeyboard(model: model, window: privateWindow)
        let page = KeyboardTestPageView(frame: NSRect(x: 228, y: 0, width: 600, height: 600))
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(keyboard.keys)
        window.contentView?.addSubview(page)
        privateWindow.hostWindow = window
        model.keyWindowProvider = { window }
        addTeardownBlock { @MainActor in
            keyboard.invalidate()
            window.close()
        }
        XCTAssertTrue(window.makeFirstResponder(page))
        return Made(model: model, privateWindow: privateWindow, keyboard: keyboard, window: window, page: page, engines: engines)
    }

    func testRevealCurrentTabPutsTheKeyboardOnThePrivateWindowsShownTab() {
        let made = make()
        XCTAssertEqual(made.tabs.count, 3)
        XCTAssertTrue(made.model.keyPrivateWindow === made.privateWindow)
        made.model.revealCurrentTabInSidebar()
        XCTAssertTrue(made.window.firstResponder === made.keyboard.keys)
        XCTAssertEqual(made.row, made.privateWindow.selectedTabID)
        XCTAssertNil(made.model.sidebarKeyboardRow(in: nil), "the browser window's sidebar has no part in it")
        XCTAssertNil(made.model.sidebarKeyboardRow(in: made.model.store.keyWindowID))
    }

    func testUpAndDownMoveThroughThePrivateWindowsOwnTabs() {
        let made = make()
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id), .held)
        made.press(KeyboardTestKeys.down)
        XCTAssertEqual(made.row, made.tabs[1].id)
        made.press(KeyboardTestKeys.down)
        XCTAssertEqual(made.row, made.tabs[2].id)
        made.press(KeyboardTestKeys.down)
        XCTAssertEqual(made.row, made.tabs[2].id, "the last tab is the end")
        made.press(KeyboardTestKeys.up)
        XCTAssertEqual(made.row, made.tabs[1].id)
        XCTAssertEqual(made.privateWindow.selectedTabID, made.tabs[0].id, "moving the keyboard shows no other tab")
        // No folders here: Right and Left do nothing.
        made.press(KeyboardTestKeys.right)
        made.press(KeyboardTestKeys.left)
        XCTAssertEqual(made.row, made.tabs[1].id)
        XCTAssertEqual(made.keyboard.stops.rows.map(\.id), made.tabs.map(\.id))
        XCTAssertTrue(made.keyboard.stops.favorites.isEmpty, "none of the profile's favourites")
    }

    func testReturnShowsTheTabAndEscGivesThePrivatePageTheKeyboard() {
        let made = make()
        let browserTab = made.model.store.selectedTabID
        XCTAssertNotNil(browserTab)
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id), .held)
        made.press(KeyboardTestKeys.down)
        made.press(KeyboardTestKeys.returnKey)
        XCTAssertEqual(made.privateWindow.selectedTabID, made.tabs[1].id)
        XCTAssertTrue(made.window.firstResponder === made.keyboard.keys, "the keyboard stays in the sidebar")
        XCTAssertEqual(made.model.store.selectedTabID, browserTab, "the browser window's tab is as it was")

        made.press(KeyboardTestKeys.escape)
        TestWait.until("the private window's shown page is asked to take the keyboard") { made.engines[1].focused == 1 }
        XCTAssertEqual(made.engines[0].focused, 0)
        XCTAssertTrue(made.window.makeFirstResponder(made.page))
        XCTAssertNil(made.row, "and the ring goes")
    }

    func testAClickOnAPrivateRowMovesTheKeyboardOnlyWhileTheSidebarHasIt() {
        let made = make()
        made.model.sidebarKeyboardFollowsClick(on: made.tabs[2].id, in: made.privateWindow.sidebarID)
        XCTAssertNil(made.row, "a click does not give the sidebar the keyboard")
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id), .held)
        made.model.sidebarKeyboardFollowsClick(on: made.tabs[2].id, in: made.privateWindow.sidebarID)
        XCTAssertEqual(made.row, made.tabs[2].id)
    }

    func testThePrivateRowIsWhatVoiceOverIsOn() {
        let made = make()
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[1].id), .held)
        XCTAssertTrue(made.keyboard.keys.accessibilityFocusedUIElement as? SidebarRowKeyView === made.keyboard.keys)
        XCTAssertTrue(made.keyboard.keys.isAccessibilityElement())
        XCTAssertEqual(made.keyboard.keys.accessibilityLabel(), "two")
        XCTAssertTrue(made.keyboard.keys.accessibilityPerformPress())
        XCTAssertEqual(made.privateWindow.selectedTabID, made.tabs[1].id)
    }

    func testOnlyItsOwnTabsAndItsOwnWindow() {
        let made = make()
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: UUID()), .notMyRow, "no tab of this window")
        let other = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 100, height: 100),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id, in: other), .notMyRow)
        XCTAssertTrue(made.window.firstResponder === made.page)
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id), .held)
        made.keyboard.invalidate()
        XCTAssertNil(made.row, "a sidebar that left the screen leaves no ring")
        XCTAssertEqual(made.keyboard.holdKeyboard(onRow: made.tabs[0].id), .gone)
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: made.tabs[0].id))
        XCTAssertTrue(made.model.sidebarRowKeyboardHolders.isEmpty, "and is forgotten")
    }

    /// The row's ring, in the private sidebar's own row.
    func testThePrivateRowDrawsTheRing() throws {
        let made = make()
        let view = PrivateSidebarView(model: made.model, window: made.privateWindow)
            .environment(\.themeChrome, ThemeChromeColors(theme: .default, dark: true))
            .frame(width: 228, height: 500)
        try Build1164TestSupport.hosted(view, size: NSSize(width: 228, height: 500)) { host, _ in
            func picture() throws -> Data {
                Build1164TestSupport.settle(host)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.tiffRepresentation)
            }
            let plain = try picture()
            XCTAssertEqual(try picture(), plain)
            made.model.setSidebarKeyboardRow(made.tabs[1].id, in: made.privateWindow.sidebarID)
            XCTAssertNotEqual(try picture(), plain, "the row with the keyboard draws the ring")
            made.model.setSidebarKeyboardRow(nil, in: made.privateWindow.sidebarID)
            XCTAssertEqual(try picture(), plain)
        }
    }
}
