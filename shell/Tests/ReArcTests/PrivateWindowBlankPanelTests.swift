import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Owner, 2026-12-01, build 1615: the first private window of a run opened
/// with an empty, translucent panel under its address field. It went with a
/// click or a key, and the second private window did not have it.
///
/// The panel was macOS's own. A private window puts the keyboard in its
/// address field as it opens, and that field named no content type. Each
/// time such a field takes the keyboard, AppKit asks the system to show its
/// verification code AutoFill panel under it; the system's helper starts
/// with the first text field of a run, and until it has answered the panel
/// is empty. A field that names a content type is never offered the panel
/// (`AddressFieldAutoFill`).
///
/// The windows here are borderless, far off screen and never ordered in.
private struct PlainAddressField: View {
    static let placeholder = "Search or enter address (as in 1615)"
    @State private var text = ""

    var body: some View {
        TextField(Self.placeholder, text: $text).textFieldStyle(.plain)
    }
}

@MainActor
final class PrivateWindowBlankPanelTests: XCTestCase {
    /// A new model, as at the start of a run: no private window has been opened.
    private func makeModel() -> (BrowserViewModel, RecordingWindowPresenter) {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-private-panel-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        return (model, presenter)
    }

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 1000, height: 700)) -> NSWindow {
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        addTeardownBlock { @MainActor in window.close() }
        settle(window)
        return window
    }

    private func settle(_ window: NSWindow, _ seconds: TimeInterval = 0.25) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The sidebar's address field of a private window, unless another field's placeholder is given.
    private func addressField(in window: NSWindow, placeholder: String = AddressFieldCopy.privateSidebarPlaceholder,
                              file: StaticString = #filePath, line: UInt = #line) throws -> NSTextField {
        try XCTUnwrap(AddressFieldAutoFill.field(in: window, placeholder: placeholder), "no field \"\(placeholder)\"", file: file, line: line)
    }

    // MARK: The rule

    /// AppKit's test, as read in its code: a field with an empty content type
    /// is an unannotated one and is offered the system's AutoFill panel.
    func testAFieldThatNamesNoContentTypeIsNotLeftAlone() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        XCTAssertNil(field.contentType)
        XCTAssertFalse(AddressFieldAutoFill.isLeftAlone(field), "a plain field is offered the system's panel")
        field.contentType = NSTextContentType(rawValue: "")
        XCTAssertFalse(AddressFieldAutoFill.isLeftAlone(field), "an empty type is no type")
        field.contentType = AddressFieldAutoFill.contentType
        XCTAssertTrue(AddressFieldAutoFill.isLeftAlone(field))
        XCTAssertEqual(AddressFieldAutoFill.contentType, .URL, "an address, as the command bar's field has been since 2026-11-07")
    }

    // MARK: The first private window of a run

    func testTheFirstPrivateWindowsAddressFieldIsLeftAloneByTheSystemsAutoFill() throws {
        let (model, presenter) = makeModel()
        XCTAssertTrue(model.privateWindows.isEmpty, "no private window yet in this run")
        let window = model.openPrivateWindow()
        XCTAssertEqual(presenter.privateWindows.map(\.id), [window.id], "the first private window")
        XCTAssertTrue(window.selectedTab.isBlank, "⇧⌘N opens a blank tab")

        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let field = try addressField(in: host)
        XCTAssertEqual(field.contentType, AddressFieldAutoFill.contentType,
                       "the field says it holds an address: 1615 named no type, and macOS put its own empty panel under it")
        XCTAssertTrue(AddressFieldAutoFill.isLeftAlone(field))
    }

    /// The window opens with the keyboard in the address field, and it is
    /// still left alone once it has it: taking the keyboard is when AppKit looks.
    func testTheFirstPrivateWindowOpensReadyToTypeAnAddress() throws {
        let (model, _) = makeModel()
        let window = model.openPrivateWindow()
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let field = try addressField(in: host)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the address field has the keyboard without a click")
        XCTAssertTrue(host.firstResponder === editor)
        XCTAssertTrue(AddressFieldAutoFill.isLeftAlone(field), "and names its content while it has it")

        editor.insertText("example.com", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(host, 0.1)
        XCTAssertEqual(window.addressText, "example.com", "what is typed goes into the address")
    }

    /// Nothing of Darni's is put up by a new private window either: no child
    /// panel (suggestions, an extension's popup), no popover, no sheet.
    func testTheFirstPrivateWindowPresentsNoPanelOfItsOwn() throws {
        let (model, _) = makeModel()
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let window = model.openPrivateWindow()
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        _ = try addressField(in: host)
        // Past the turn in which the field takes the keyboard.
        settle(host, 0.5)

        XCTAssertTrue((host.childWindows ?? []).isEmpty, "no panel is attached to the window")
        XCTAssertNil(host.attachedSheet, "no sheet")
        let opened = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0 !== host && $0.isVisible }
        XCTAssertTrue(opened.isEmpty, "no other window came up: \(opened.map { "\(type(of: $0)) \($0.frame)" })")
        XCTAssertNil(window.addressError, "and nothing is said under the field")
        XCTAssertFalse(model.isCommandBarPresented, "the command bar never opens for a private window")
    }

    /// The second window is the same as the first.
    func testALaterPrivateWindowIsLeftAloneToo() throws {
        let (model, presenter) = makeModel()
        _ = model.openPrivateWindow()
        let second = model.openPrivateWindow()
        XCTAssertEqual(presenter.privateWindows.count, 2)
        let host = mount(PrivateBrowserWindowView(model: model, window: second))
        XCTAssertTrue(AddressFieldAutoFill.isLeftAlone(try addressField(in: host)))
    }

    // MARK: The cause

    /// What AppKit does with the field, counted: each time a field that names
    /// no content type takes the keyboard, AppKit asks macOS whether its
    /// verification code panel may go under it, and shows the panel on a yes.
    /// The first private window of a run must not be asked about at all.
    /// Here AppKit is always told no, so no panel of the system's is shown
    /// by this test whatever macOS would say.
    func testAppKitNeverAsksToPutTheSystemsPanelUnderTheFirstPrivateWindowsAddressField() throws {
        try XCTSkipUnless(SystemAutoFillProbe.install(answer: .no),
                          "this macOS has no SPSafariPlatformSupport question to count: the cause cannot be watched here")
        let (model, presenter) = makeModel()
        XCTAssertTrue(model.privateWindows.isEmpty, "no private window yet in this run")
        let asked = SystemAutoFillProbe.asks
        let window = model.openPrivateWindow()
        XCTAssertEqual(presenter.privateWindows.count, 1)
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let field = try addressField(in: host)
        XCTAssertNotNil(field.currentEditor(), "the first private window's address field has the keyboard")
        // AppKit asks on the turn after a field takes the keyboard.
        settle(host, 1)
        XCTAssertEqual(SystemAutoFillProbe.asks, asked,
                       "AppKit asked macOS to put its own AutoFill panel under the first private window's address field, as in 1615")

        // The control: the field as 1615 had it, with no content type. AppKit must ask
        // for it, or the count above says nothing on this macOS.
        let plain = mount(PlainAddressField(), size: NSSize(width: 300, height: 80))
        let control = try addressField(in: plain, placeholder: PlainAddressField.placeholder)
        XCTAssertNil(control.contentType)
        XCTAssertTrue(plain.makeFirstResponder(control))
        let deadline = Date().addingTimeInterval(5)
        while SystemAutoFillProbe.asks == asked, Date() < deadline { settle(plain, 0.1) }
        try XCTSkipUnless(SystemAutoFillProbe.asks > asked,
                          "AppKit does not ask about a field with no content type on this macOS: nothing to compare with")
    }

    // MARK: The other address fields

    /// A popup a private page opened has an address field of its own.
    func testAPrivatePopupsAddressFieldIsLeftAlone() throws {
        let (model, _) = makeModel()
        let popup = model.openPrivateWindow(opening: .popup)
        let host = mount(PrivateWindowView(model: model, window: popup), size: NSSize(width: 700, height: 500))
        XCTAssertEqual(try addressField(in: host, placeholder: AddressFieldCopy.privateWindowPlaceholder).contentType,
                       AddressFieldAutoFill.contentType)
    }

    /// ⌘L in a Little Darni window: its address field.
    func testALittleDarniWindowsAddressFieldIsLeftAlone() throws {
        let (model, _) = makeModel()
        let record = model.openLittleArc(url: URL(string: "about:blank")!)
        let host = mount(LittleArcWindowView(model: model, windowID: record.id), size: NSSize(width: 760, height: 500))
        model.littleArcFocusRequest = record.id
        settle(host)
        let field = try addressField(in: host, placeholder: AddressFieldCopy.littleArcPlaceholder)
        XCTAssertEqual(field.contentType, AddressFieldAutoFill.contentType)
    }

    /// The command bar's field, which every other address field now follows.
    func testTheCommandBarsFieldIsLeftAlone() throws {
        let (model, _) = makeModel()
        let host = mount(CommandBarContainer(model: model, width: CommandBarOverlay.arcWidth)
            .environment(\.themeChrome, ThemeChromeColors(theme: .arcDefault, dark: false)), size: NSSize(width: 900, height: 700))
        let field = try addressField(in: host, placeholder: CommandBarOverlay.placeholder(text: "", siteSearch: nil))
        XCTAssertEqual(field.contentType, AddressFieldAutoFill.contentType)
    }

    /// Security, MERGE-c72232558: a shipped app never patches the system class.
    func testTheAutoFillProbeIsNeverInstalledInAShippedApp() {
        XCTAssertFalse(SystemAutoFillProbe.install(answer: .no, shipped: true))
    }

}
