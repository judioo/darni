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
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("darni-capture-card-\(UUID().uuidString)"))
        model.linkPasteboard = pasteboard
        model.capturePasteboard = pasteboard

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
        XCTAssertEqual(count(#"(?<![A-Za-z0-9_])Button\s*\("#), 3, "Copy, Add to Easel and Delete")
        XCTAssertEqual(count(#"\.buttonStyle\(Self\.buttonStyle\)"#), 3, "each in the card's one style")
        XCTAssertEqual(count(#"\.buttonStyle\("#), 3, "and in no other")
        XCTAssertTrue(code.contains("static let buttonStyle = PromptButtonStyle(large: true)"), "which is Darni's sheet button")
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: code), [], "Add to Easel is no stock menu")
        XCTAssertTrue(code.contains("DarniMenuHost(opener: easelMenu)"), "it opens a Darni menu under its button")
        XCTAssertTrue(code.contains(".environment(\\.themeChrome, Self.chrome(dark: colorScheme == .dark))"), "the buttons' inks are set by the card")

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
