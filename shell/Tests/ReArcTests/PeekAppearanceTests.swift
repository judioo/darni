import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The Peek's card follows the window's light or dark appearance, whatever the
/// space's own colour. Seen on build 1549: with Settings › Appearance › Dark on
/// a light-coloured space the card, and the cover it keeps over its page until
/// the page draws, were white; they turned dark only when the space's colour
/// was dark too. The pictures are drawn offscreen: the windows are never
/// ordered in and sit far off any display.
@MainActor
final class PeekAppearanceTests: XCTestCase {
    /// A pale yellow and a deep blue: one space colour that stays light in dark appearance, one that is dark in it.
    private let lightSpace = SpaceTheme(red: 0.95, green: 0.8, blue: 0.2)
    private let darkSpace = SpaceTheme(red: 0.08, green: 0.1, blue: 0.45)

    /// A space's chrome in an appearance, made as the window makes it (`BrowserView.themeChrome`).
    private func chrome(_ theme: SpaceTheme, dark: Bool) -> ThemeChromeColors {
        SpaceThemeColorCache().colors(for: Space(name: "Space", theme: theme).id, theme: theme, dark: dark)
    }

    private func luminance(_ color: Color) throws -> Double {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ value: CGFloat) -> Double { value <= 0.03928 ? Double(value) / 12.92 : pow((Double(value) + 0.055) / 1.055, 2.4) }
        // The ink's own opacity over the card's fill is not mixed in: the inks here are opaque greys.
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private func contrast(_ a: Color, _ b: Color) throws -> Double {
        let first = try luminance(a), second = try luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    // MARK: The surface

    func testTheCardIsDarkInDarkAppearanceWhateverTheSpacesColour() throws {
        let onLight = chrome(lightSpace, dark: true)
        // The fault's case: the window is dark, the space's colour is not.
        XCTAssertTrue(onLight.isWindowDark)
        XCTAssertFalse(onLight.isDark, "the pale space no longer models the fault: its chrome takes light ink in dark appearance")
        XCTAssertFalse(CardToolbarInk(chrome: onLight, tint: nil).isDark, "the rule the card's surface was taken from is dark here: nothing is tested")
        XCTAssertTrue(PeekSurface(chrome: onLight).isDark)
        XCTAssertLessThan(try luminance(PeekSurface(chrome: onLight).fill), 0.05)

        let onDark = chrome(darkSpace, dark: true)
        XCTAssertTrue(onDark.isDark, "the deep blue space is no longer dark in dark appearance")
        XCTAssertTrue(PeekSurface(chrome: onDark).isDark)
    }

    func testTheCardIsLightInLightAppearanceWhateverTheSpacesColour() throws {
        for theme in [lightSpace, darkSpace] {
            let surface = PeekSurface(chrome: chrome(theme, dark: false))
            XCTAssertFalse(surface.isDark)
            XCTAssertGreaterThan(try luminance(surface.fill), 0.9)
        }
    }

    /// A window outside any space (a private window, a Little Darni) takes the default theme in its own appearance.
    func testAWindowOutsideSpacesGivesTheCardItsOwnAppearance() {
        XCTAssertTrue(PeekSurface(chrome: .outsideSpaces(dark: true)).isDark)
        XCTAssertFalse(PeekSurface(chrome: .outsideSpaces(dark: false)).isDark)
    }

    /// The address line's back, forward and reload glyphs are drawn in the card's ink, so they
    /// read on the card in all four cases (they were the toolbar's dark greys, for a strip on the
    /// space's own colour).
    func testTheAddressLinesGlyphsReadOnTheCard() throws {
        for (theme, dark) in [(lightSpace, true), (darkSpace, true), (lightSpace, false), (darkSpace, false)] {
            let surface = PeekSurface(chrome: chrome(theme, dark: dark))
            XCTAssertEqual(surface.toolbarInk.isDark, surface.isDark)
            XCTAssertNil(surface.toolbarInk.pageInk)
            XCTAssertGreaterThanOrEqual(try contrast(surface.toolbarInk.ink, surface.fill), 4.5, "dark \(dark), \(theme)")
            XCTAssertGreaterThanOrEqual(try contrast(surface.button, surface.fill), 1.0)
        }
    }

    // MARK: The card as drawn

    private func makeModel(theme: SpaceTheme) -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", theme: theme, sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-peek-appearance-\(UUID().uuidString)")
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
    }

    /// The open Peek's card over a page that has drawn nothing yet, as the window draws it: the
    /// colour at the middle of the card, and at the middle of its address line's strip.
    private func drawnCard(theme: SpaceTheme, dark: Bool) throws -> (page: Double, strip: Double) {
        let model = makeModel(theme: theme)
        model.showPeek(url: URL(string: "https://peek.test/page")!)
        let session = try XCTUnwrap(model.peekSession)
        let engine = PaintingEngine()
        engine.currentURL = session.url
        // An engine's view is blank white until its page draws, in dark appearance too.
        engine.view = AnyView(Color.white)
        model.engineHost.adoptEphemeral(engine, id: session.engineID, profileID: session.profileID)
        model.beginPeekCover(engineID: session.engineID, engine: engine)
        defer { model.performPeekAction(.close) }

        let size = NSSize(width: 900, height: 700)
        let bounds = CGRect(origin: .zero, size: size)
        let layout = PeekLayout(region: bounds)
        let view = PeekOverlayView(model: model, session: session, layout: layout, bounds: bounds, accent: .blue)
            .environment(\.themeChrome, chrome(theme, dark: dark))
            .transaction { $0.disablesAnimations = true }
            .frame(width: size.width, height: size.height)
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        // The card grows, then its page goes in under the cover: both have happened after this.
        for _ in 0 ..< 3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertNotEqual(model.peekCoverShown, .clear, "the page has drawn nothing: the card's cover is still over it")
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let path = ProcessInfo.processInfo.environment["REARC_PEEK_LOOK_DIR"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent("peek-card-\(dark ? "dark" : "light").png"))
        }
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        // The picture's own values: they are what was drawn, whatever colour space it is tagged with.
        func level(_ point: CGPoint) throws -> Double {
            let color = try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
            XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.01, "nothing is drawn at \(point)")
            return Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        // In the strip, right of the buttons and the address, where nothing is drawn but the strip.
        let strip = CGPoint(x: layout.card.maxX - 30, y: layout.card.minY + PeekLayout.addressLineHeight / 2)
        return (try level(CGPoint(x: layout.card.midX, y: layout.card.midY)), try level(strip))
    }

    func testTheOpenPeeksCardAndCoverAreDrawnDarkInDarkAppearanceOnALightSpace() throws {
        let drawn = try drawnCard(theme: lightSpace, dark: true)
        XCTAssertLessThan(drawn.page, 0.25, "the cover over the page that has not drawn is not the card's dark surface")
        XCTAssertLessThan(drawn.strip, 0.25, "the address line's strip is not the card's dark surface")
    }

    func testTheOpenPeeksCardAndCoverAreDrawnDarkInDarkAppearanceOnADarkSpace() throws {
        let drawn = try drawnCard(theme: darkSpace, dark: true)
        XCTAssertLessThan(drawn.page, 0.25)
        XCTAssertLessThan(drawn.strip, 0.25)
    }

    func testTheOpenPeeksCardAndCoverAreDrawnLightInLightAppearance() throws {
        for theme in [lightSpace, darkSpace] {
            let drawn = try drawnCard(theme: theme, dark: false)
            XCTAssertGreaterThan(drawn.page, 0.95, "the cover over the page is not the card's light surface")
            XCTAssertGreaterThan(drawn.strip, 0.95, "the address line's strip is not the card's light surface")
        }
    }
}
