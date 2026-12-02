import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Stands for the page's view: it has the keyboard until something takes it.
private final class PageView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// A page that records being given the keyboard back.
private final class FocusEngine: WebEngine, PageFocusing {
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

    init(url: URL) { currentURL = url }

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

/// Owner, 2026-12-02 (1741): after a tab group was renamed with Return, the keyboard was in
/// the page, and what was typed next went into it. The group's name is edited in a popover
/// over its row: when Return closed it, the browser window's first responder was still the
/// page. Return now ends the edit and leaves the keyboard on the group's row in the sidebar.
@MainActor
final class TabGroupRenameFocusTests: XCTestCase {
    private struct Made {
        let model: BrowserViewModel
        let controller: SidebarListController
        let window: NSWindow
        let page: PageView
        let group: TabGroupReference
        let engine: FocusEngine
    }

    /// A browser window as far as the keyboard goes: the sidebar's list and the page's view,
    /// which has the keyboard. Laid out off screen, never ordered in.
    private func make() throws -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-group-focus-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let tab = store.addTab(kind: .today, title: "Tea", url: URL(string: "https://tea.test/")!)
        let engine = FocusEngine(url: tab.url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        let grouped = store.addTab(kind: .today, title: "Grouped", url: URL(string: "https://grouped.test/")!)
        let group = try XCTUnwrap(store.createTabGroup(name: "Reading", in: store.activeSpaceID, containing: [grouped.id]))

        let context = SidebarListCellContext(chrome: ThemeChromeColors(theme: .default, dark: false), window: nil, pager: nil,
                                             colorScheme: .light, tint: .blue)
        let controller = SidebarListController(model: model, spaceID: store.activeSpaceID, context: context)
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 228, height: 600)
        let page = PageView(frame: NSRect(x: 228, y: 0, width: 600, height: 600))
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(page)
        addTeardownBlock { @MainActor in
            controller.invalidate()
            window.close()
        }
        TestWait.forMainQueue(turns: 3)
        XCTAssertTrue(controller.rows.contains { $0.id == .item(group.id) }, "the group's row is in the list")
        XCTAssertTrue(window.makeFirstResponder(page))
        return Made(model: model, controller: controller, window: window, page: page, group: group, engine: engine)
    }

    func testReturnEndsTheEditAndLeavesTheKeyboardOnTheGroupsRow() throws {
        let made = try make()
        let model = made.model
        model.editTabGroup(made.group.groupID, from: made.group.id)
        XCTAssertNotNil(model.tabGroupEditor)
        XCTAssertTrue(made.window.firstResponder === made.page, "the page has the keyboard under the editor's popover")

        // Return in the editor's name field.
        model.endTabGroupEditingByReturn(anchorID: made.group.id, fromSidebarRow: true)
        XCTAssertNil(model.tabGroupEditor, "the edit ends")
        XCTAssertTrue(made.window.firstResponder === made.controller.rowKeys, "the keyboard is the sidebar's")
        XCTAssertFalse(made.window.firstResponder === made.page, "and not the page's")
        XCTAssertEqual(made.controller.rowKeys.rowID, made.group.id, "on the group's row")
        XCTAssertFalse(ShortcutRouter.isWebContent(made.window.firstResponder))
        TestWait.forMainQueue(turns: 2)
        XCTAssertTrue(made.window.firstResponder === made.controller.rowKeys, "it stays there")
        XCTAssertEqual(made.engine.focused, 0, "nothing hands the page the keyboard")
        XCTAssertEqual(model.store.tabGroup(withID: made.group.groupID)?.name, "Reading")
    }

    func testEscOnTheRowGivesTheKeyboardBackToThePage() throws {
        let made = try make()
        made.model.editTabGroup(made.group.groupID, from: made.group.id)
        made.model.endTabGroupEditingByReturn(anchorID: made.group.id, fromSidebarRow: true)
        XCTAssertTrue(made.window.firstResponder === made.controller.rowKeys)
        made.controller.rowKeys.cancelOperation(nil)
        TestWait.until("the page is asked to take the keyboard") { made.engine.focused == 1 }
        XCTAssertEqual(made.engine.focused, 1)
        // The page's view taking it clears the row.
        XCTAssertTrue(made.window.makeFirstResponder(made.page))
        XCTAssertNil(made.controller.rowKeys.rowID)
    }

    /// The editor also opens from the group's row in the command bar: there the bar's field takes
    /// the keyboard back, and the sidebar does not.
    func testReturnInAnEditorThatIsNotOverASidebarRowLeavesTheKeyboardAlone() throws {
        let made = try make()
        made.model.editTabGroup(made.group.groupID, from: made.group.groupID)
        made.model.endTabGroupEditingByReturn(anchorID: made.group.groupID, fromSidebarRow: false)
        XCTAssertNil(made.model.tabGroupEditor)
        XCTAssertTrue(made.window.firstResponder === made.page)
    }

    func testAnotherEditorsReturnChangesNothing() throws {
        let made = try make()
        made.model.editTabGroup(made.group.groupID, from: made.group.id)
        made.model.endTabGroupEditingByReturn(anchorID: UUID(), fromSidebarRow: true)
        XCTAssertNotNil(made.model.tabGroupEditor, "the open editor is another row's")
        XCTAssertTrue(made.window.firstResponder === made.page)
    }

    func testOnlyAListThatShowsTheRowTakesTheKeyboard() throws {
        let made = try make()
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: UUID()), "a row of no list")
        XCTAssertTrue(made.window.firstResponder === made.page)
        XCTAssertEqual(made.controller.holdKeyboard(onRow: UUID()), .notMyRow)
        // A list that left the screen is asked once more and then forgotten.
        made.controller.invalidate()
        XCTAssertEqual(made.model.sidebarRowKeyboardHolders.count, 1)
        XCTAssertFalse(made.model.holdKeyboard(onSidebarRow: made.group.id))
        XCTAssertEqual(made.model.sidebarRowKeyboardHolders.count, 0)
        XCTAssertTrue(made.window.firstResponder === made.page)
    }

    /// The editor's own field: Return runs the editor's Return, not its plain close.
    func testTheNameFieldsReturnIsTheEditorsReturn() throws {
        let made = try make()
        var returns = 0
        var closes = 0
        let editor = TabGroupEditorView(model: made.model, groupID: made.group.groupID, referenceID: made.group.id,
                                        onClose: { closes += 1 }, onReturn: { returns += 1 })
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 300, height: 300),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: editor)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        TestWait.forMainQueue(turns: 3)
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        let name = try XCTUnwrap(field(in: host), "the editor's name field")
        XCTAssertTrue(window.makeFirstResponder(name))
        let editorView = try XCTUnwrap(name.currentEditor() as? NSTextView)
        editorView.insertNewline(nil)
        TestWait.forMainQueue(turns: 2)
        XCTAssertEqual(returns, 1, "Return ends the edit through the editor's Return")
        XCTAssertEqual(closes, 0)
    }
}
