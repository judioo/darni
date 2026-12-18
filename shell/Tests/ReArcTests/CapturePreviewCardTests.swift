import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The card after Capture Full Page (and the Library's capture card): its
/// buttons are Darni's, not stock ones (owner's report, 2026-12-14). Nothing
/// here is on screen: the card is laid out in a window far off every display
/// that is never ordered in, and its buttons are pressed through accessibility.
@MainActor
final class CapturePreviewCardTests: XCTestCase {
    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darni-capture-card-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private struct Fixture {
        let model: BrowserViewModel
        let record: CaptureRecord
        let png: Data
        let pasteboard: NSPasteboard
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: scratch.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-capture-card-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-capture-card-links-\(UUID().uuidString)")!
        // Copy URL and the capture menu share this test's private board (AppPasteboard).
        let pasteboard = model.capturePasteboard
        XCTAssertTrue(pasteboard === model.linkPasteboard)

        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 120, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0 ..< 40 {
            for y in 0 ..< 120 { rep.setColor(NSColor(deviceRed: 0, green: 0.4, blue: 1, alpha: 1), atX: x, y: y) }
        }
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let record = CaptureRecord(sourceURL: URL(string: "https://food.test/long"), sourceTitle: "Long read", scope: .fullPage)
        try model.captureFileStore.savePNG(png, for: record)
        store.addCapture(record)
        addTeardownBlock { @MainActor in model.captureFileStore.deletePNG(for: record) }
        return Fixture(model: model, record: record, png: png, pasteboard: pasteboard)
    }

    private func mount(_ f: Fixture, dark: Bool = false) -> NSView {
        DarniMenuTesting.mount(CapturePreviewSheet(record: f.record, model: f.model), size: NSSize(width: 520, height: 400), dark: dark, test: self)
    }

    private func button(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws -> AnyObject {
        XCTAssertTrue(TestWait.until("\(label) is in the accessibility tree", timeout: 5) {
            AccessibilityTree.element(labelled: label, in: host, maxDepth: 24) != nil
        }, file: file, line: line)
        return try XCTUnwrap(AccessibilityTree.element(labelled: label, in: host, maxDepth: 24), file: file, line: line)
    }

    private func press(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
        let element = try button(label, in: host, file: file, line: line)
        XCTAssertTrue((element.accessibilityPerformPress?() as Bool?) ?? false, "\(label) takes a press", file: file, line: line)
        DarniMenuTesting.settle(host)
    }

    // MARK: The shared style

    /// The card's code: every button wears the card's one style, that style is
    /// Darni's sheet button, and no stock menu, picker or button style is left.
    func testEveryButtonOnTheCardWearsDarnisSheetButtonStyle() throws {
        let code = try DarniMenuTesting.code("ReArc/Capture/CaptureGalleryView.swift")
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code)) ?? -1
        }
        XCTAssertEqual(count(#"(?<![A-Za-z0-9_])Button\s*\("#), 2, "Copy and Delete")
        XCTAssertEqual(count(#"DarniMenuButton\s*\("#), 1, "and Add to Easel, the button that opens a Darni menu")
        XCTAssertEqual(count(#"\.buttonStyle\(Self\.buttonStyle\)"#), 3, "each in the card's one style")
        XCTAssertEqual(count(#"\.buttonStyle\("#), 3, "and in no other")
        XCTAssertTrue(code.contains("static let buttonStyle = PromptButtonStyle(large: true)"), "which is Darni's sheet button")
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: code), [], "Add to Easel is no stock menu")
        XCTAssertTrue(code.contains("DarniMenuButton(label: Self.addToEaselTitle, chevron: true, items: easelItems)"),
                      "it opens a Darni menu under its button, with the shared button's chevron")
        XCTAssertFalse(code.contains("DarniMenuHost("), "the menu's host and keys are the shared button's")
        XCTAssertEqual(count(#"\.darniSheetChrome\(\)"#), 1, "the buttons' inks are the shared sheet chrome's")

        // The style itself: the page sheets' and DarniConfirm's, a size up from the toast cards', with no accent fill.
        let style: PromptButtonStyle = CapturePreviewSheet.buttonStyle
        XCTAssertTrue(style.large)
        XCTAssertFalse(style.prominent)
    }

    /// Both places that show a capture's card show this one.
    func testTheCardAfterACaptureAndTheLibrarysAreThisCard() throws {
        for path in ["ReArc/BrowserView.swift", "ReArc/Library/LibraryView.swift"] {
            let code = try DarniMenuTesting.code(path)
            XCTAssertTrue(code.contains("CapturePreviewSheet(record: record, model: model)"), path)
        }
    }

    /// The sheet is on the system's background: the buttons' ink is dark in a
    /// light sheet and light in a dark one, whatever the space's theme is.
    func testTheButtonsInkFitsTheSheetsAppearance() throws {
        func brightness(_ color: Color) throws -> CGFloat {
            try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB)).brightnessComponent
        }
        XCTAssertLessThan(try brightness(CapturePreviewSheet.chrome(dark: false).title), 0.4, "dark ink in a light sheet")
        XCTAssertGreaterThan(try brightness(CapturePreviewSheet.chrome(dark: true).title), 0.6, "light ink in a dark sheet")
        XCTAssertEqual(CapturePreviewSheet.chrome(dark: true).title, ThemeChromeColors.outsideSpaces(dark: true).title)
    }

    // MARK: The Library's tile

    /// The Media tile's right-click menu is a Darni menu, and its Easel rows are the card's
    /// (consistency review of 9f451c7ac..5afe671df, should 1): one list of Easels for both.
    func testTheLibraryTilesMenuIsADarniMenuWithTheCardsEaselRows() throws {
        let f = try makeFixture()
        let recipes = try XCTUnwrap(f.model.createEasel(title: "Recipes", select: false))
        var previews = 0
        let items = LibraryMediaPage.tileMenuItems(for: f.record, model: f.model) { previews += 1 }
        XCTAssertEqual(DarniMenuTesting.titles(items),
                       ["Preview", "Copy", "Open Page", "—", "Add to Recipes", "Add to New Easel", "—", "Delete"],
                       "the Easels are a group of their own, each row saying what it does")

        // The Easel rows are the card's rows, in its order, with no line of their own inside the group.
        let card = CapturePreviewSheet.easelMenuItems(for: f.record, model: f.model) {}.filter { !$0.isSeparator }
        XCTAssertEqual(items[4 ... 5].map(\.title), card.map { LibraryMediaPage.addToEaselTitle($0.title) })

        try DarniMenuTesting.item("Preview", in: items).action()
        XCTAssertEqual(previews, 1)
        try DarniMenuTesting.item("Copy", in: items).action()
        XCTAssertEqual(f.pasteboard.pasteboardItems?.first?.data(forType: .png), f.png)
        XCTAssertTrue(try DarniMenuTesting.item("Open Page", in: items).isEnabled, "the capture has a page")
        try DarniMenuTesting.item("Add to Recipes", in: items).action()
        XCTAssertEqual(f.model.easelStore.document(id: recipes.easelDocumentID)?.blocks.map(\.payload), [.image(captureID: f.record.id)])
        try DarniMenuTesting.item("Add to New Easel", in: items).action()
        XCTAssertEqual(f.model.store.allEaselRefs().count, 2)
        try DarniMenuTesting.item("Delete", in: items).action()
        XCTAssertTrue(f.model.store.captures.isEmpty)
    }

    func testATileWithNoEaselAndNoPageStillListsNewEaselAndOpenPageOff() throws {
        let f = try makeFixture()
        let orphan = CaptureRecord(sourceURL: nil, sourceTitle: "", scope: .visible)
        let items = LibraryMediaPage.tileMenuItems(for: orphan, model: f.model) {}
        XCTAssertEqual(DarniMenuTesting.titles(items), ["Preview", "Copy", "Open Page", "—", "Add to New Easel", "—", "Delete"])
        XCTAssertFalse(try DarniMenuTesting.item("Open Page", in: items).isEnabled, "no page to open")
        XCTAssertEqual(LibraryMediaPage.tileMenuLabel(for: orphan), "Capture")
        XCTAssertEqual(LibraryMediaPage.tileMenuLabel(for: f.record), "Long read")
    }

    /// The Media page's code has no stock menu left: the tile's menu and the camera's are Darni's.
    /// (Its Show filter is a segmented control, not a menu.)
    func testTheMediaPageHasNoStockMenu() throws {
        let code = try DarniMenuTesting.code("ReArc/Library/LibraryView.swift")
        let start = try XCTUnwrap(code.range(of: "struct LibraryMediaPage: View {"))
        let end = try XCTUnwrap(code.range(of: "struct LibraryEaselsPage: View {", range: start.upperBound ..< code.endIndex))
        let page = String(code[start.lowerBound ..< end.lowerBound])
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: page.replacingOccurrences(of: "Picker(\"Show\", selection: $filter)", with: "")), [])
        XCTAssertTrue(page.contains(".pickerStyle(.segmented)"))
        XCTAssertTrue(page.contains(".darniMenu(Self.tileMenuLabel(for: record)) {"))
        XCTAssertTrue(page.contains("CapturePreviewSheet.easelMenuItems(for: record, model: model) {}"), "the Easel rows are the card's")
        XCTAssertTrue(page.contains("DarniMenuButton(label: Self.captureLabel, items: {"), "the camera opens a Darni menu")
    }

    /// On the page: VoiceOver's Show Menu on a tile opens that Darni menu, and so does the camera's press.
    func testTheTileAndTheCameraOpenDarniMenus() throws {
        let f = try makeFixture()
        let tab = f.model.store.addTab(kind: .today, title: "Site", url: URL(string: "https://food.test/")!)
        f.model.store.selectTab(tab.id)
        let host = DarniMenuTesting.mount(LibraryMediaPage(model: f.model), size: NSSize(width: 320, height: 480), test: self)
        let tile = try button(LibraryMediaPage.tileMenuLabel(for: f.record), in: host)
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertTrue((tile.accessibilityPerformShowMenu?() as Bool?) ?? false, "the tile takes Show Menu")
        DarniMenuTesting.settle(host)
        var menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "Show Menu opens Darni's menu")
        XCTAssertEqual(menu.label, "Long read")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Preview", "Copy", "Open Page", "—", "Add to New Easel", "—", "Delete"])
        DarniMenuPresenter.shared.close()

        try press(LibraryMediaPage.captureLabel, in: host)
        menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "the camera opens Darni's menu")
        XCTAssertEqual(menu.label, LibraryMediaPage.captureLabel)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), [CaptureCommandTitle.visibleArea, CaptureCommandTitle.fullPage])
    }

    // MARK: What the buttons do

    func testTheCardHasItsThreeButtonsInLightAndDark() throws {
        let f = try makeFixture()
        for dark in [false, true] {
            let host = mount(f, dark: dark)
            for label in [CapturePreviewSheet.copyTitle, CapturePreviewSheet.addToEaselTitle, CapturePreviewSheet.deleteTitle] {
                let element = try button(label, in: host)
                XCTAssertEqual(element.isAccessibilityEnabled?(), true, "\(label), dark \(dark)")
            }
        }
    }

    func testCopyPutsTheCaptureOnThePasteboard() throws {
        let f = try makeFixture()
        let host = mount(f)
        try press(CapturePreviewSheet.copyTitle, in: host)
        XCTAssertEqual(f.pasteboard.pasteboardItems?.first?.data(forType: .png), f.png)
        XCTAssertEqual(f.model.store.captures.map(\.id), [f.record.id], "the capture stays in the Library")
    }

    func testAddToEaselOpensADarniMenuOfTheEaselsThenNewEasel() throws {
        let f = try makeFixture()
        let recipes = try XCTUnwrap(f.model.createEasel(title: "Recipes", select: false))
        let host = mount(f)
        XCTAssertEqual(DarniMenuTesting.menuHosts(in: host).count, 1, "the button has a Darni menu's host")
        XCTAssertNil(DarniMenuPresenter.shared.state)

        try press(CapturePreviewSheet.addToEaselTitle, in: host)
        var menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "a press opens Darni's menu")
        XCTAssertEqual(menu.label, CapturePreviewSheet.addToEaselTitle)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Recipes", "—", CapturePreviewSheet.newEaselTitle])

        // The Easel's row puts the capture in that Easel.
        menu.pick(0)
        XCTAssertTrue(menu.isClosed)
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertEqual(f.model.easelStore.document(id: recipes.easelDocumentID)?.blocks.map(\.payload), [.image(captureID: f.record.id)])

        // VoiceOver's Show Menu opens the same menu; New Easel makes one named after the page.
        let add = try button(CapturePreviewSheet.addToEaselTitle, in: host)
        XCTAssertTrue((add.accessibilityPerformShowMenu?() as Bool?) ?? false, "Add to Easel takes Show Menu")
        DarniMenuTesting.settle(host)
        menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        menu.pick(2)
        let made = try XCTUnwrap(f.model.store.allEaselRefs().first { $0.easelDocumentID != recipes.easelDocumentID })
        let document = try XCTUnwrap(f.model.easelStore.document(id: made.easelDocumentID))
        XCTAssertEqual(document.title, "Long read")
        XCTAssertEqual(document.blocks.map(\.payload), [.image(captureID: f.record.id)])
    }

    func testWithNoEaselTheMenuIsNewEaselAlone() throws {
        let f = try makeFixture()
        var done = 0
        let items = CapturePreviewSheet.easelMenuItems(for: f.record, model: f.model) { done += 1 }
        XCTAssertEqual(DarniMenuTesting.titles(items), [CapturePreviewSheet.newEaselTitle], "no line over a lone row")
        items[0].action()
        XCTAssertEqual(done, 1, "the card is told the row is done")
        XCTAssertEqual(f.model.store.allEaselRefs().count, 1)
    }

    func testDeleteTakesTheCaptureOutOfTheLibrary() throws {
        let f = try makeFixture()
        let host = mount(f)
        try press(CapturePreviewSheet.deleteTitle, in: host)
        XCTAssertTrue(f.model.store.captures.isEmpty)
        XCTAssertNil(f.model.captureFileStore.loadPNG(for: f.record))
    }
}
