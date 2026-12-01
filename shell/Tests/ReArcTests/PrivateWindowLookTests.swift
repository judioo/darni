import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Owner, 2026-12-01: a private window is black and grey with white writing,
/// not purple and not the spaces' colours, the same in light and dark
/// appearance; it keeps a pair of eyes as its mark, in the address field too;
/// a tab with no page says so quietly.
@MainActor
final class PrivateWindowLookTests: XCTestCase {
    private typealias Theme = PrivateWindowTheme

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-private-look-\(UUID().uuidString).json")
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file),
                                syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
    }

    /// A private window on an engine that shows `url` (nil: nothing loaded).
    /// Its page's view is white, as a blank page is.
    private func window(showing url: URL?, loading: Bool = false, opening: PrivateWindowPlacement.Opening = .page) -> PrivateWindowModel {
        let engine = PaintingEngine()
        engine.currentURL = url
        engine.isLoading = loading
        engine.view = AnyView(Color.white)
        return PrivateWindowModel(session: UUID(), parentProfileID: UUID(), tab: PrivateTab(engine: engine), opening: opening)
    }

    // MARK: Offscreen hosting (never ordered in, far off any display)

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 1000, height: 700),
                                appearance: NSAppearance.Name? = nil) -> (host: NSHostingView<V>, window: NSWindow) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if let appearance { window.appearance = NSAppearance(named: appearance) }
        window.contentView = host
        window.setContentSize(size)
        addTeardownBlock { @MainActor in
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        settle(host)
        return (host, window)
    }

    private func settle(_ host: NSView, passes: Int = 2) {
        for _ in 0 ..< passes {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
    }

    private func readTree(_ host: NSView) {
        AccessibilityTree.setAssistiveClient(true)
        _ = host.accessibilityChildren()
        settle(host, passes: 1)
    }

    private func count(_ label: String, in host: NSView) -> Int {
        AccessibilityTree.elements(labelled: label, in: host, maxDepth: 28).count
    }

    private func render(_ host: NSView) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// The pixel at a point of the view (top-left origin, in points). The
    /// picture is in the display's colour space, so an exact colour is
    /// compared with the same colour drawn the same way (`drawn`).
    private func pixel(_ rep: NSBitmapImageRep, x: CGFloat, y: CGFloat) throws -> SpaceColor {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let color = try XCTUnwrap(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        return SpaceColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }

    /// A colour as an offscreen picture holds it.
    private func drawn(_ color: SpaceColor) throws -> SpaceColor {
        let host = mount(Color(color), size: NSSize(width: 40, height: 40)).host
        return try pixel(try render(host), x: 20, y: 20)
    }

    // MARK: Colour arithmetic

    /// A SwiftUI colour of the theme as its sRGB components and alpha.
    private func components(_ color: Color) throws -> (color: SpaceColor, alpha: Double) {
        let resolved = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        return (SpaceColor(red: resolved.redComponent, green: resolved.greenComponent, blue: resolved.blueComponent),
                resolved.alphaComponent)
    }

    private func opaque(_ color: Color, file: StaticString = #filePath, line: UInt = #line) throws -> SpaceColor {
        let (value, alpha) = try components(color)
        XCTAssertEqual(alpha, 1, accuracy: 0.001, "an opaque token", file: file, line: line)
        return value
    }

    /// `wash` at its alpha over `base`, as it is composited.
    private func over(_ base: SpaceColor, _ wash: Color) throws -> SpaceColor {
        let (color, alpha) = try components(wash)
        return base.mixed(with: color, fraction: alpha)
    }

    /// The sidebar's lightest and darkest spots, sampled finely.
    private var backdrop: SidebarBackdrop { SidebarBackdrop(theme: Theme.theme, dark: true, rows: 40, columns: 20) }

    private func chroma(_ color: SpaceColor) -> Double { color.oklab.lch.c }

    // MARK: 1. One theme, dark, in both appearances

    func testTheThemeIsTheSameInLightAndDarkAppearance() {
        XCTAssertEqual(Theme.theme(dark: false), Theme.theme(dark: true))
        XCTAssertEqual(Theme.chrome(dark: false), Theme.chrome(dark: true))
        XCTAssertEqual(Theme.mark(dark: false), Theme.mark(dark: true))
        XCTAssertEqual(Theme.theme(dark: false), Theme.theme)
        XCTAssertEqual(Theme.chrome(dark: true), Theme.chrome)
        XCTAssertEqual(Theme.appearance?.name, .darkAqua)
        // What is drawn: the gradient is the same picture whichever appearance asks for it.
        let light = ThemeGradient(theme: Theme.theme, dark: false), dark = ThemeGradient(theme: Theme.theme, dark: true)
        for v in stride(from: 0.0, through: 1.0, by: 0.125) {
            for u in stride(from: 0.0, through: 1.0, by: 0.125) {
                let a = light.color(u: u, v: v), b = dark.color(u: u, v: v)
                XCTAssertEqual(a.red, b.red, accuracy: 1e-9)
                XCTAssertEqual(a.green, b.green, accuracy: 1e-9)
                XCTAssertEqual(a.blue, b.blue, accuracy: 1e-9)
            }
        }
        XCTAssertEqual(Theme.roles.light, Theme.roles.dark)
        XCTAssertEqual(Theme.roles.lightChrome, Theme.roles.darkChrome)
    }

    func testTheSchemeIsCharcoalAndGreyWithLightInk() throws {
        let chrome = Theme.chrome
        XCTAssertTrue(chrome.isDark && chrome.isWindowDark, "the chrome's dark roles, in a dark window")
        XCTAssertTrue(backdrop.prefersLightInk)
        // The window: dark greys from corner to corner.
        let gradient = ThemeGradient(theme: Theme.theme, dark: false)
        for v in stride(from: 0.0, through: 1.0, by: 0.1) {
            for u in stride(from: 0.0, through: 1.0, by: 0.1) {
                let color = gradient.color(u: u, v: v)
                XCTAssertLessThan(color.luminance, 0.03, "charcoal at (\(u), \(v)): \(color.hex)")
                XCTAssertGreaterThan(color.luminance, 0.008, "a grey, not black, at (\(u), \(v)): \(color.hex)")
                XCTAssertLessThan(chroma(color), 0.012, "no colour of its own at (\(u), \(v)): \(color.hex)")
            }
        }
        XCTAssertEqual(gradient.color(u: 0, v: 0).hex, Theme.charcoal.hex)
        XCTAssertEqual(gradient.color(u: 1, v: 1).hex, Theme.deep.hex)
        XCTAssertLessThan(Theme.page.luminance, Theme.deep.luminance, "the page area is the darkest surface")
        // Every ink is a grey or white: nothing of the old violet, nothing of a space's hue.
        let inks: [(String, SpaceColor)] = try [
            ("title", opaque(chrome.title)), ("secondary text", opaque(chrome.secondaryText)),
            ("tertiary text", opaque(chrome.tertiaryText)), ("glyph", opaque(chrome.glyph)),
            ("separator", opaque(chrome.separator)), ("accent", opaque(chrome.accent)),
            ("multi-selected title", opaque(chrome.multiSelectedTitle)), ("toast", opaque(chrome.toast)),
            ("selection", opaque(chrome.selection)), ("command bar fill", chrome.commandBarFill),
            ("mark", opaque(Theme.mark(dark: false))), ("page", Theme.page),
        ]
        for (name, ink) in inks {
            XCTAssertLessThan(chroma(ink), 0.012, "\(name) \(ink.hex) is a grey")
        }
        XCTAssertGreaterThan(try opaque(chrome.title).luminance, 0.85, "white writing")
        XCTAssertGreaterThan(try opaque(Theme.mark(dark: true)).luminance, 0.85, "white eyes")
        // The cards over a page (a prompt, a toast) and the panels are dark too.
        XCTAssertLessThan(try opaque(chrome.toast).luminance, 0.03)
        XCTAssertLessThan(try components(chrome.panel).color.luminance, 0.03)
    }

    /// What the self-test asks of a colour read back from the window on screen.
    func testTheCharcoalCheckTakesTheThemesSurfacesAndNothingElse() throws {
        for surface in [Theme.page, Theme.deep, Theme.charcoal, try drawn(Theme.page), try drawn(Theme.charcoal)] {
            XCTAssertTrue(Theme.isCharcoal(surface), surface.hex)
        }
        let oldViolet = SpaceColor(red: 0.21, green: 0.14, blue: 0.38), oldTint = SpaceColor(hex: "#C7BCEB")!
        for other in [SpaceColor.white, oldViolet, oldTint, SpaceColor(hex: "#ECECEC")!, SpaceColor(hex: "#7A7A7A")!, SpaceColor(hex: "#202032")!] {
            XCTAssertFalse(Theme.isCharcoal(other), other.hex)
        }
    }

    /// The private theme is not a space's: no space colour reaches it.
    func testASpacesColourDoesNotReachThePrivateWindow() throws {
        let model = makeModel()
        let before = Theme.chrome
        let space = try XCTUnwrap(model.store.spaces.first)
        model.store.setSpaceTheme(space.id, theme: SpaceTheme(red: 0.9, green: 0.2, blue: 0.3))
        let window = model.openPrivateWindow()
        let mounted = mount(PrivateBrowserWindowView(model: model, window: window), appearance: .aqua)
        let rep = try render(mounted.host)
        let sidebar = try pixel(rep, x: 4, y: 400)
        XCTAssertLessThan(chroma(sidebar), 0.012, "the sidebar \(sidebar.hex) under a red space")
        XCTAssertEqual(Theme.chrome, before)
    }

    // MARK: 2. Contrast (WCAG 2), computed

    func testTextClearsAAOnEverySurfaceItIsDrawnOn() throws {
        let chrome = Theme.chrome
        let aa = 4.5, glyphFloor = 3.0
        let title = try opaque(chrome.title), secondary = try opaque(chrome.secondaryText)
        let tertiary = try opaque(chrome.tertiaryText), glyph = try opaque(chrome.glyph)
        let mark = try opaque(Theme.mark(dark: true))
        // On the sidebar, at its lightest spot and its darkest.
        for spot in [backdrop.lightest, backdrop.darkest] {
            let surfaces: [(String, SpaceColor)] = try [
                ("the sidebar", spot),
                ("the address field", over(spot, Theme.field(focused: false))),
                ("the focused address field", over(spot, Theme.field(focused: true))),
                ("a hovered row", over(spot, chrome.rowHover)),
                ("the selected row", over(spot, chrome.rowSelected)),
            ]
            for (name, surface) in surfaces {
                XCTAssertGreaterThanOrEqual(title.contrast(with: surface), 7, "titles and the address on \(name) \(surface.hex)")
                XCTAssertGreaterThanOrEqual(secondary.contrast(with: surface), aa, "\"Private\", \"New Tab\", the placeholder on \(name) \(surface.hex)")
                XCTAssertGreaterThanOrEqual(glyph.contrast(with: surface), aa, "toolbar glyphs on \(name) \(surface.hex)")
                XCTAssertGreaterThanOrEqual(mark.contrast(with: surface), aa, "the eyes on \(name) \(surface.hex)")
            }
            XCTAssertGreaterThanOrEqual(tertiary.contrast(with: spot), aa, "the footer's note on the sidebar \(spot.hex)")
            XCTAssertGreaterThanOrEqual(Theme.error.contrast(with: spot), aa, "the address error on the sidebar \(spot.hex)")
            XCTAssertGreaterThanOrEqual(try opaque(chrome.multiSelectedTitle).contrast(with: over(spot, chrome.rowMultiSelected)), aa)
        }
        // The empty page.
        XCTAssertGreaterThanOrEqual(Theme.soft.contrast(with: Theme.page), aa, "the empty page's line")
        XCTAssertGreaterThanOrEqual(Theme.quiet.contrast(with: Theme.page), glyphFloor, "the empty page's eyes")
        // A popup's header is the flat charcoal.
        for ink in [title, secondary, glyph, Theme.error] {
            XCTAssertGreaterThanOrEqual(ink.contrast(with: Theme.charcoal), aa, "\(ink.hex) on a popup's header")
        }
        // A card over the page (a page's alert, a permission prompt).
        let card = try opaque(chrome.toast)
        for (name, ink) in [("title", title), ("secondary", secondary), ("tertiary", tertiary)] {
            XCTAssertGreaterThanOrEqual(ink.contrast(with: card), aa, "a card's \(name) text on \(card.hex)")
        }
        XCTAssertGreaterThanOrEqual(SpaceColor.white.contrast(with: chrome.commandBarFill), aa, "a card's main button")
        // The rows stand out from the sidebar they are on, and the page area from the window.
        XCTAssertGreaterThan(try over(backdrop.lightest, chrome.rowSelected).contrast(with: backdrop.lightest), 1.25, "the selected row shows")
        XCTAssertGreaterThan(backdrop.darkest.contrast(with: Theme.page), 1.05, "the page card shows on the window")
    }

    /// The contrast helper against two known pairs, so the floors above mean what WCAG means.
    func testTheContrastArithmetic() {
        XCTAssertEqual(SpaceColor.white.contrast(with: .black), 21, accuracy: 0.001)
        XCTAssertEqual(SpaceColor(hex: "#767676")!.contrast(with: .white), 4.54, accuracy: 0.01)
    }

    // MARK: 3. The eyes

    func testTheMarkIsTwoEyesWithTheirPupilsCutOut() {
        let rect = CGRect(x: 0, y: 0, width: 43, height: 20)
        let (centres, radius) = PrivateEyesMark.eyes(in: rect)
        XCTAssertEqual(centres.count, 2)
        XCTAssertEqual(radius, 10, accuracy: 0.01, "the eyes fill the height")
        XCTAssertEqual(centres[1].x - centres[0].x, radius * (2 + PrivateEyesMark.gap), accuracy: 0.01, "side by side, a gap between")
        XCTAssertEqual(rect.height / rect.width, PrivateEyesMark.aspect, accuracy: 0.01)
        let path = PrivateEyesMark().path(in: rect)
        for centre in centres {
            // The eye's own disc is ink; its pupil, set aside from the centre, is a hole.
            XCTAssertTrue(path.contains(CGPoint(x: centre.x - radius * 0.6, y: centre.y), eoFill: true), "the white of the eye")
            let pupil = CGPoint(x: centre.x + radius * PrivateEyesMark.pupilOffset.width, y: centre.y + radius * PrivateEyesMark.pupilOffset.height)
            XCTAssertFalse(path.contains(pupil, eoFill: true), "the pupil is cut out")
            XCTAssertLessThan(hypot(pupil.x - centre.x, pupil.y - centre.y) + radius * PrivateEyesMark.pupilRadius, radius, "inside the eye")
        }
        XCTAssertFalse(path.contains(CGPoint(x: rect.midX, y: rect.midY), eoFill: true), "two eyes, not one shape")
        XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(path.boundingRect), "drawn inside its frame")
    }

    func testTheEyesAreInAPrivateWindowsAddressFieldAndHeader() throws {
        let model = makeModel()
        let window = model.openPrivateWindow()
        let host = mount(PrivateBrowserWindowView(model: model, window: window)).host
        readTree(host)
        XCTAssertEqual(count(PrivateAddressMark.accessibilityLabel, in: host), 1, "the eyes in the address field")
        XCTAssertEqual(count("Private window", in: host), 1, "the header, with its eyes")
        XCTAssertEqual(count("Address", in: host), 1)
        // At the field's trailing end: right of the address and of the site controls button.
        let mark = try XCTUnwrap(AccessibilityTree.element(labelled: PrivateAddressMark.accessibilityLabel, in: host, maxDepth: 28))
        let address = try XCTUnwrap(AccessibilityTree.element(labelled: "Address", in: host, maxDepth: 28))
        let controls = try XCTUnwrap(AccessibilityTree.element(labelled: "Site controls", in: host, maxDepth: 28))
        let markFrame = try XCTUnwrap(mark.accessibilityFrame?() as NSRect?)
        let addressFrame = try XCTUnwrap(address.accessibilityFrame?() as NSRect?)
        let controlsFrame = try XCTUnwrap(controls.accessibilityFrame?() as NSRect?)
        XCTAssertGreaterThanOrEqual(markFrame.minX, addressFrame.maxX - 1, "after the address: \(markFrame) \(addressFrame)")
        XCTAssertGreaterThanOrEqual(markFrame.minX, controlsFrame.maxX - 1, "the last thing in the field: \(markFrame) \(controlsFrame)")
        XCTAssertEqual(markFrame.midY, addressFrame.midY, accuracy: 3, "on the field's line")
        XCTAssertLessThanOrEqual(markFrame.maxX - addressFrame.minX, SidebarMetrics.width, "inside the sidebar")
    }

    /// ⌘C's clean link tells an address field by its placeholder (`AddressFieldCopy`):
    /// the theme's ink on the placeholder must leave that as it was. And the
    /// placeholder is not cut short by the eyes beside it.
    func testTheAddressFieldKeepsItsPlaceholderWhole() throws {
        let model = makeModel()
        let host = mount(PrivateBrowserWindowView(model: model, window: model.openPrivateWindow())).host
        let field = try XCTUnwrap(Self.textFields(in: host).first, "the address field")
        XCTAssertTrue(AddressFieldCopy.isAddressField(field), "placeholder \(field.placeholderString ?? "nil")")
        XCTAssertEqual(field.placeholderString ?? field.placeholderAttributedString?.string, AddressFieldCopy.privateSidebarPlaceholder)
        let words = (AddressFieldCopy.privateSidebarPlaceholder as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        XCTAssertGreaterThanOrEqual(field.bounds.width, words, "room for the placeholder beside the eyes")

        let popup = mount(PrivateWindowView(model: model, window: window(showing: nil, opening: .popup)), size: NSSize(width: 640, height: 420)).host
        let popupField = try XCTUnwrap(Self.textFields(in: popup).first)
        XCTAssertTrue(AddressFieldCopy.isAddressField(popupField), "placeholder \(popupField.placeholderString ?? "nil")")
    }

    func testAnAddressFieldIsToldByAnAttributedPlaceholderToo() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        XCTAssertFalse(AddressFieldCopy.isAddressField(field), "no placeholder")
        field.placeholderAttributedString = NSAttributedString(string: AddressFieldCopy.privateSidebarPlaceholder,
                                                               attributes: [.foregroundColor: NSColor.gray])
        XCTAssertNil(field.placeholderString)
        XCTAssertTrue(AddressFieldCopy.isAddressField(field))
        field.placeholderAttributedString = NSAttributedString(string: "Find on page")
        XCTAssertFalse(AddressFieldCopy.isAddressField(field), "another field's placeholder")
        XCTAssertTrue(AddressFieldCopy.placeholders.contains(AddressFieldCopy.privateWindowPlaceholder))
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields(in:))
    }

    func testAPopupPrivateWindowHasTheEyesAndTheWord() {
        let model = makeModel()
        let window = window(showing: URL(string: "https://example.test/page")!, opening: .popup)
        let host = mount(PrivateWindowView(model: model, window: window), size: NSSize(width: 640, height: 420)).host
        readTree(host)
        XCTAssertEqual(count(PrivateAddressMark.accessibilityLabel, in: host), 1)
        XCTAssertEqual(count("Address", in: host), 1)
    }

    func testABrowserWindowHasNoEyes() {
        let model = makeModel()
        let host = mount(BrowserView(model: model), size: NSSize(width: 1100, height: 700)).host
        readTree(host)
        XCTAssertEqual(count(PrivateAddressMark.accessibilityLabel, in: host), 0, "no private mark in a browser window")
        XCTAssertEqual(count("Private window", in: host), 0)
        XCTAssertEqual(count(PrivateEmptyPageView.line, in: host), 0)
        // The tree was read: the window's own controls are in it.
        XCTAssertGreaterThan(PrivateWindowTabsTests.names(in: host).count, 3)
    }

    // MARK: 4. The empty page

    func testATabWithNoPageSaysSoAndATabWithAPageDoesNot() {
        let model = makeModel()
        let blank = mount(PrivateBrowserWindowView(model: model, window: window(showing: nil))).host
        readTree(blank)
        XCTAssertEqual(count(PrivateEmptyPageView.line, in: blank), 1, "the line on a tab with nothing loaded")

        let aboutBlank = mount(PrivateBrowserWindowView(model: model, window: window(showing: URL(string: "about:blank")!))).host
        readTree(aboutBlank)
        XCTAssertEqual(count(PrivateEmptyPageView.line, in: aboutBlank), 1, "about:blank is no page")

        let page = mount(PrivateBrowserWindowView(model: model, window: window(showing: URL(string: "https://example.test/")!))).host
        readTree(page)
        XCTAssertEqual(count(PrivateEmptyPageView.line, in: page), 0, "a page is shown: no line over it")

        let loading = mount(PrivateBrowserWindowView(model: model, window: window(showing: nil, loading: true))).host
        readTree(loading)
        XCTAssertEqual(count(PrivateEmptyPageView.line, in: loading), 0, "its first page is on the way: the line would only flash")
    }

    func testTheLineIsNotTheFootersNote() {
        XCTAssertEqual(PrivateEmptyPageView.line, "You're browsing privately")
        XCTAssertFalse(PrivateEmptyPageView.line.localizedCaseInsensitiveContains("kept"))
        XCTAssertFalse(PrivateEmptyPageView.line.localizedCaseInsensitiveContains("cookies"))
    }

    // MARK: 5. A panel over the page (the autofill list)

    /// The list is a window of its own: under a private window it is dark too.
    func testTheAutofillListTakesItsWindowsAppearance() {
        func unshown() -> NSWindow {
            let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 100),
                                         styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            addTeardownBlock { @MainActor in window.close() }
            return window
        }
        let privateWindow = unshown(), browserWindow = unshown(), panel = unshown()
        privateWindow.appearance = Theme.appearance
        AutofillPanelPresenter.adoptAppearance(of: privateWindow, for: panel)
        XCTAssertEqual(panel.appearance?.name, .darkAqua, "dark under a private window")
        XCTAssertEqual(panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        AutofillPanelPresenter.adoptAppearance(of: browserWindow, for: panel)
        XCTAssertNil(panel.appearance, "under a window that follows the Mac, it follows the Mac again")
        browserWindow.appearance = NSAppearance(named: .aqua)
        AutofillPanelPresenter.adoptAppearance(of: browserWindow, for: panel)
        XCTAssertEqual(panel.appearance?.name, .aqua, "a space set to Light")
    }

    // MARK: 6. As drawn (offscreen)

    /// The window drawn in a light Mac and in a dark one: dark greys in both,
    /// the same picture, and its window in the theme's appearance.
    func testTheWindowIsDrawnCharcoalInALightAndInADarkAppearance() throws {
        let model = makeModel()
        var pictures: [NSBitmapImageRep] = []
        let pageFill = try drawn(Theme.page)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            // Nothing loaded, over a page view that is white, as a blank page is.
            let window = self.window(showing: nil)
            let mounted = mount(PrivateBrowserWindowView(model: model, window: window), appearance: appearance)
            XCTAssertEqual(mounted.window.appearance?.name, .darkAqua, "the window is put in dark appearance (it was \(appearance.rawValue))")
            XCTAssertEqual(mounted.host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
            let rep = try render(mounted.host)
            pictures.append(rep)
            // The sidebar's strip, top to bottom; the page area; the address field.
            let spots: [(String, CGFloat, CGFloat)] = [
                ("the title bar's strip", 150, 6), ("the sidebar", 4, 300), ("the sidebar's foot", 4, 696),
                ("the window's edge by the page", 997, 350), ("the empty page", 400, 120), ("the empty page", 900, 600),
            ]
            for (name, x, y) in spots {
                let color = try pixel(rep, x: x, y: y)
                XCTAssertLessThan(color.luminance, 0.06, "\(name) at (\(x), \(y)) in \(appearance.rawValue): \(color.hex)")
                XCTAssertLessThan(chroma(color), 0.015, "\(name) is grey in \(appearance.rawValue): \(color.hex)")
            }
            XCTAssertEqual(try pixel(rep, x: 400, y: 120).hex, pageFill.hex, "the empty page's fill covers the blank page's white")
            // Light writing is on it: some pixel of the sidebar's header row is near white.
            var lightest = 0.0
            for x in stride(from: 12, to: 220, by: 1) {
                for y in stride(from: 34, to: 140, by: 1) {
                    lightest = max(lightest, try pixel(rep, x: CGFloat(x), y: CGFloat(y)).luminance)
                }
            }
            XCTAssertGreaterThan(lightest, 0.6, "light ink in the sidebar in \(appearance.rawValue)")
        }
        // The same picture in both.
        let (light, dark) = (pictures[0], pictures[1])
        XCTAssertEqual(light.pixelsWide, dark.pixelsWide)
        var differing = 0, sampled = 0
        for x in stride(from: 0, to: light.pixelsWide, by: 3) {
            for y in stride(from: 0, to: light.pixelsHigh, by: 3) {
                guard let a = light.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let b = dark.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sampled += 1
                if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) > 0.12 {
                    differing += 1
                }
            }
        }
        XCTAssertGreaterThan(sampled, 10_000)
        XCTAssertLessThan(Double(differing) / Double(sampled), 0.002, "\(differing) of \(sampled) sampled pixels differ between the appearances")
        // With a page in the tab the cover is gone: the page's own white shows.
        let page = mount(PrivateBrowserWindowView(model: model, window: window(showing: URL(string: "https://example.test/")!)), appearance: .aqua)
        XCTAssertGreaterThan(try pixel(try render(page.host), x: 400, y: 120).luminance, 0.9, "the page shows once there is one")
    }

    /// Pictures for a look at it. `REARC_PRIVATE_LOOK_DIR` names the directory to keep them in.
    func testLookSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["REARC_PRIVATE_LOOK_DIR"] else {
            throw XCTSkip("set REARC_PRIVATE_LOOK_DIR to write the private window's pictures")
        }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func write(_ rep: NSBitmapImageRep, _ name: String) throws {
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name))
        }
        func sized<V: View>(_ view: V, size: CGSize) -> some View { view.frame(width: size.width, height: size.height) }
        let model = makeModel()
        model.extensions.isAvailable = true
        let defaults = UserDefaults(suiteName: "rearc-private-look-\(UUID())")!
        ExtensionPins(pinnedIDs: ["a", "b"]).save(to: defaults)
        model.extensions.defaults = defaults
        let window = model.openPrivateWindow()
        // Its place on the screen is not for a picture's window.
        _ = window.takePlacement()
        model.openPrivateTab(in: window)
        model.openPrivateTab(in: window)
        window.select(window.tabs[1].id)
        for tab in window.tabs {
            model.extensions.setActions([ExtensionActionItem(id: "a", name: "Passwords"), ExtensionActionItem(id: "b", name: "Translate")], for: tab.engine)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light-mac" : "dark-mac"
            let size = CGSize(width: 1100, height: 700)
            let whole = mount(sized(PrivateBrowserWindowView(model: model, window: window), size: size),
                              size: NSSize(width: size.width, height: size.height), appearance: appearance)
            settle(whole.host)
            try write(try render(whole.host), "private-window-\(suffix).png")
        }
        // The sidebar alone, its address field, and the empty page.
        let sidebarSize = CGSize(width: SidebarMetrics.width, height: 520)
        let sidebar = PrivateSidebarView(model: model, window: window)
            .background(ThemeLayerView(theme: PrivateWindowTheme.theme, dark: true))
            .privateWindowLook()
        let sidebarHost = mount(sized(sidebar, size: sidebarSize), size: NSSize(width: sidebarSize.width, height: sidebarSize.height), appearance: .aqua)
        settle(sidebarHost.host)
        let sidebarRep = try render(sidebarHost.host)
        try write(sidebarRep, "private-sidebar.png")
        let scale = CGFloat(sidebarRep.pixelsWide) / sidebarSize.width
        let fieldRect = CGRect(x: 0, y: 34 * scale, width: CGFloat(sidebarRep.pixelsWide), height: 44 * scale)
        if let cropped = sidebarRep.cgImage?.cropping(to: fieldRect) {
            try write(NSBitmapImageRep(cgImage: cropped), "private-address-field.png")
        }
        let emptySize = CGSize(width: 640, height: 400)
        let empty = mount(sized(PrivateEmptyPageView().privateWindowLook(), size: emptySize),
                          size: NSSize(width: emptySize.width, height: emptySize.height), appearance: .aqua)
        try write(try render(empty.host), "private-empty-page.png")
        // The mark alone, large.
        let markHost = mount(PrivateMarkView(width: 300).padding(40).background(Color(PrivateWindowTheme.charcoal)),
                             size: NSSize(width: 380, height: 222), appearance: .aqua)
        try write(try render(markHost.host), "private-eyes-mark.png")
        // A popup a private page opened, and the site controls panel on the dark popover grey.
        let popupModel = self.window(showing: URL(string: "https://example.test/sign-in")!, opening: .popup)
        popupModel.addressText = "https://example.test/sign-in"
        let popupSize = CGSize(width: 560, height: 360)
        let popup = mount(sized(PrivateWindowView(model: model, window: popupModel), size: popupSize),
                          size: NSSize(width: popupSize.width, height: popupSize.height), appearance: .aqua)
        settle(popup.host)
        try write(try render(popup.host), "private-popup.png")
        let panelSize = CGSize(width: SiteControlCenterView.width + 20, height: 200)
        let panel = PrivateSiteControlsView(model: model, window: window, engine: window.engine, site: nil) {}
            .background(Color(white: 0.16))
            .privateWindowLook()
        let panelHost = mount(sized(panel, size: panelSize), size: NSSize(width: panelSize.width, height: panelSize.height), appearance: .aqua)
        try write(try render(panelHost.host), "private-site-controls.png")
    }
}
