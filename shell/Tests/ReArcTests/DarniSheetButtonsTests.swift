import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// What the sheet tests share. Nothing is on screen: a sheet is laid out in a
/// window far off every display that is never ordered in, its buttons are
/// pressed through accessibility, and a key is an event made here and handed
/// to that window, never posted to the system.
@MainActor
enum DarniSheetTesting {
    static let returnKey: (UInt16, String) = (36, "\r")
    static let escape: (UInt16, String) = (53, "\u{1b}")

    /// A key as the app delivers one: offered to the window's views as a key
    /// equivalent first, and only if none takes it, to the text that has the
    /// keyboard (`SpaceCreationFocusTests` does the same). True: a button took it.
    @discardableResult
    static func type(_ key: (UInt16, String), in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        let window = try XCTUnwrap(host.window, file: file, line: line)
        let event = DarniMenuTesting.key(key.0, key.1, in: window)
        let taken = window.performKeyEquivalent(with: event)
        // Then the text that has the keyboard gets the key as its key binding: Return as
        // insertNewline:, Escape as cancelOperation:. Escape only in a one-line field: a text
        // editor answers it with its list of completions.
        if !taken, let text = window.firstResponder as? NSText {
            if key.0 == returnKey.0 {
                text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            } else if text.isFieldEditor {
                text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }
        }
        DarniMenuTesting.settle(host)
        return taken
    }

    static func descendants<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { descendants(type, in: $0) }
    }

    /// The one-line fields under `root`, top first.
    static func fields(in root: NSView) -> [NSTextField] {
        descendants(NSTextField.self, in: root).filter(\.isEditable).sorted { top($0) > top($1) }
    }

    /// The text editors under `root`, top first.
    static func editors(in root: NSView) -> [NSTextView] {
        descendants(NSTextView.self, in: root).filter { $0.isEditable && !$0.isFieldEditor }.sorted { top($0) > top($1) }
    }

    private static func top(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).maxY }

    /// Gives a field or an editor the keyboard, and the row a turn to hear of it.
    static func focus(_ view: NSView, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws -> NSText {
        let window = try XCTUnwrap(host.window, file: file, line: line)
        XCTAssertTrue(window.makeFirstResponder(view), file: file, line: line)
        DarniMenuTesting.settle(host)
        return try XCTUnwrap(window.firstResponder as? NSText, "text has the keyboard", file: file, line: line)
    }

    /// Nothing is typed in the window any more.
    static func unfocus(_ host: NSView) {
        host.window?.makeFirstResponder(nil)
        DarniMenuTesting.settle(host)
    }

    static func typeText(_ text: String, into editor: NSText, in host: NSView) {
        editor.insertText(text)
        DarniMenuTesting.settle(host)
    }

    /// The button labelled `label`: a sheet's title or a row's heading can read the same.
    static func button(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws -> AnyObject {
        func find() -> AnyObject? {
            AccessibilityTree.elements(labelled: label, in: host, maxDepth: 30).first { ($0.accessibilityRole?() as NSAccessibility.Role?) == .button }
        }
        XCTAssertTrue(TestWait.until("the button \(label) is in the accessibility tree", timeout: 5) { find() != nil }, file: file, line: line)
        return try XCTUnwrap(find(), file: file, line: line)
    }

    static func press(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
        let element = try button(label, in: host, file: file, line: line)
        XCTAssertTrue((element.accessibilityPerformPress?() as Bool?) ?? false, "\(label) takes a press", file: file, line: line)
        DarniMenuTesting.settle(host)
    }

    static func isEnabled(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        try XCTUnwrap(button(label, in: host, file: file, line: line).isAccessibilityEnabled?() as Bool?, file: file, line: line)
    }

    /// A source file's code from one line of it up to another: one view of a file that holds several.
    static func code(_ path: String, from start: String, to end: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let code = try DarniMenuTesting.code(path)
        let from = try XCTUnwrap(code.range(of: start), "\(path) has \(start)", file: file, line: line)
        guard let end else { return String(code[from.lowerBound...]) }
        let to = try XCTUnwrap(code.range(of: end, range: from.upperBound ..< code.endIndex), "\(path) has \(end)", file: file, line: line)
        return String(code[from.lowerBound ..< to.lowerBound])
    }

    static func count(_ pattern: String, in code: String) -> Int {
        (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code)) ?? -1
    }

    /// A button of the system's: one written with a stock style, or the keys written on a button by hand.
    static let stockButtonStyle = #"\.buttonStyle\(\.(automatic|bordered|borderedProminent|link|accessoryBar|accessoryBarAction)\)"#
    static let button = #"(?<![A-Za-z0-9_])Button\s*[\(\{]"#

    /// A sheet's code: its row is the shared one, its inks are the shared chrome's, it writes
    /// no key on a button of its own and has no stock menu, picker or button style. `buttons`
    /// is how many buttons it writes besides the row's, each of which the caller accounts for.
    static func assertIsADarniSheet(_ code: String, _ name: String, rows: Int = 1, buttons: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(count(#"DarniSheetButtons\("#, in: code), rows, "\(name): the shared row", file: file, line: line)
        XCTAssertEqual(count(#"\.darniSheetChrome\(\)"#, in: code), 1, "\(name): the shared chrome", file: file, line: line)
        XCTAssertEqual(count(#"\.keyboardShortcut\("#, in: code), 0, "\(name): Return and Escape are the row's", file: file, line: line)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: code), [], "\(name): no stock menu or picker", file: file, line: line)
        XCTAssertEqual(count(stockButtonStyle, in: code), 0, "\(name): no stock button style", file: file, line: line)
        XCTAssertEqual(count(button, in: code), buttons, "\(name): its other buttons", file: file, line: line)
    }
}

/// The row of buttons every sheet shares (`DarniSheetButtons`), and the inks
/// of a sheet off any space (`darniSheetChrome`).
@MainActor
final class DarniSheetButtonsTests: XCTestCase {
    private typealias T = DarniSheetTesting

    private final class Log {
        var events: [String] = []
        var chrome: [ThemeChromeColors] = []
    }

    /// A sheet with a one-line field, a text editor and the row.
    private struct Probe: View {
        let log: Log
        var cancelIsDefault = false
        var keys = true
        var primaryIsEnabled = true
        var hasDestructive = false
        @State private var name = ""
        @State private var notes = ""

        var body: some View {
            VStack {
                TextField("Name", text: $name).onSubmit { log.events.append("submit") }
                TextEditor(text: $notes).frame(height: 60)
                DarniSheetButtons(cancel: DarniSheetButton("Cancel") { log.events.append("cancel") },
                                  primary: DarniSheetButton("Save", isEnabled: primaryIsEnabled) { log.events.append("save") },
                                  destructive: hasDestructive ? DarniSheetButton("Delete…") { log.events.append("delete") } : nil,
                                  cancelIsDefault: cancelIsDefault, keys: keys) {
                    Button("Export…") { log.events.append("export") }
                }
            }
            .padding()
            // A sheet with fields says what Escape does in one, as the page sheets do.
            .onExitCommand { log.events.append("cancel") }
        }
    }

    private struct ChromeProbe: View {
        let log: Log
        @Environment(\.themeChrome) private var chrome

        var body: some View {
            let _ = log.chrome.append(chrome)
            Text("Inks")
        }
    }

    private func mount(_ probe: Probe, dark: Bool = false) -> NSView {
        DarniMenuTesting.mount(probe.darniSheetChrome(), size: NSSize(width: 420, height: 220), dark: dark, test: self)
    }

    // MARK: The keys

    func testReturnIsThePrimarysAndEscapeIsCancels() throws {
        let log = Log()
        let host = mount(Probe(log: log))
        XCTAssertTrue(try T.type(T.returnKey, in: host), "a button takes Return")
        XCTAssertEqual(log.events, ["save"])
        XCTAssertTrue(try T.type(T.escape, in: host), "a button takes Escape")
        XCTAssertEqual(log.events, ["save", "cancel"])
    }

    func testEveryButtonTakesAPress() throws {
        let log = Log()
        let host = mount(Probe(log: log, hasDestructive: true))
        for label in ["Export…", "Delete…", "Cancel", "Save"] { try T.press(label, in: host) }
        XCTAssertEqual(log.events, ["export", "delete", "cancel", "save"])
    }

    /// The answer destroys something: Return and Escape both cancel, and the answer takes a click.
    func testWithCancelAsTheDefaultReturnAndEscapeBothCancel() throws {
        let log = Log()
        let host = mount(Probe(log: log, cancelIsDefault: true))
        XCTAssertTrue(try T.type(T.returnKey, in: host))
        XCTAssertEqual(log.events, ["cancel"], "Return never gives the answer")
        XCTAssertTrue(try T.type(T.escape, in: host))
        XCTAssertEqual(log.events, ["cancel", "cancel"])
        try T.press("Save", in: host)
        XCTAssertEqual(log.events, ["cancel", "cancel", "save"])
    }

    /// `keys: false` (`DarniConfirm`): the keyboard is the question's key view's, and no button takes a key.
    func testARowWithoutTheKeysTakesNone() throws {
        let log = Log()
        let host = mount(Probe(log: log, keys: false))
        XCTAssertFalse(try T.type(T.returnKey, in: host))
        XCTAssertEqual(log.events, [])
        try T.press("Save", in: host)
        try T.press("Cancel", in: host)
        XCTAssertEqual(log.events, ["save", "cancel"], "the buttons still take a press")
    }

    func testNoKeyReachesTheDestructiveButton() throws {
        let log = Log()
        let host = mount(Probe(log: log, hasDestructive: true))
        try T.type(T.returnKey, in: host)
        try T.type(T.escape, in: host)
        XCTAssertEqual(log.events, ["save", "cancel"], "Return and Escape are the pair's")
        XCTAssertNil(DarniSheetButtonPlace.destructive.key())
        XCTAssertNil(DarniSheetButtonPlace.destructive.key(cancelIsDefault: true))
    }

    func testReturnDoesNothingWhileThePrimaryIsOff() throws {
        let log = Log()
        let host = mount(Probe(log: log, primaryIsEnabled: false))
        XCTAssertFalse(try T.isEnabled("Save", in: host))
        try T.type(T.returnKey, in: host)
        XCTAssertEqual(log.events, [])
        try T.type(T.escape, in: host)
        XCTAssertEqual(log.events, ["cancel"], "Escape still cancels")
    }

    // MARK: Return while text is typed

    /// Return in a text editor is a new line: the row's button does not take it from the editor.
    func testReturnInATextEditorIsANewLine() throws {
        let log = Log()
        let host = mount(Probe(log: log))
        let editor = try XCTUnwrap(T.editors(in: host).first)
        let text = try T.focus(editor, in: host)
        T.typeText("a", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "no button takes Return from the editor")
        XCTAssertEqual(log.events, [], "nothing is saved")
        XCTAssertEqual(editor.string, "a\n", "the editor has its new line")
    }

    /// Return in a one-line field is the field's own, once.
    func testReturnInAFieldIsTheFieldsOwn() throws {
        let log = Log()
        let host = mount(Probe(log: log))
        let field = try XCTUnwrap(T.fields(in: host).first)
        let text = try T.focus(field, in: host)
        T.typeText("Work", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "no button takes Return from the field")
        XCTAssertEqual(log.events, ["submit"])
    }

    func testReturnIsThePrimarysAgainOnceNothingIsTyped() throws {
        let log = Log()
        let host = mount(Probe(log: log))
        _ = try T.focus(try XCTUnwrap(T.editors(in: host).first), in: host)
        try T.type(T.returnKey, in: host)
        XCTAssertEqual(log.events, [])
        T.unfocus(host)
        XCTAssertTrue(try T.type(T.returnKey, in: host))
        XCTAssertEqual(log.events, ["save"])
    }

    /// Escape cancels with text being typed too, once, whichever way the key arrives.
    func testEscapeCancelsWhileTextIsTyped() throws {
        for focusEditor in [false, true] {
            let log = Log()
            let host = mount(Probe(log: log))
            let target: NSView = try XCTUnwrap(focusEditor ? T.editors(in: host).first : T.fields(in: host).first)
            _ = try T.focus(target, in: host)
            try T.type(T.escape, in: host)
            XCTAssertEqual(log.events, ["cancel"], focusEditor ? "in the editor" : "in the field")
        }
    }

    func testWhatHasTheKeyboardIsReadFromTheFirstResponder() {
        XCTAssertEqual(DarniSheetTyping(firstResponder: nil), .nothing)
        XCTAssertEqual(DarniSheetTyping(firstResponder: NSView()), .nothing)
        XCTAssertEqual(DarniSheetTyping(firstResponder: NSButton()), .nothing)
        let editor = NSTextView()
        XCTAssertEqual(DarniSheetTyping(firstResponder: editor), .editor)
        editor.isFieldEditor = true
        XCTAssertEqual(DarniSheetTyping(firstResponder: editor), .field)
    }

    // MARK: The look

    /// The filled button is the one Return answers with; every other is Darni's plain sheet button.
    func testEachPlaceHasItsStyleAndItsKey() {
        typealias Place = DarniSheetButtonPlace
        XCTAssertTrue(Place.primary.style().prominent)
        XCTAssertFalse(Place.cancel.style().prominent)
        XCTAssertFalse(Place.destructive.style().prominent)
        XCTAssertFalse(Place.primary.style(cancelIsDefault: true).prominent)
        XCTAssertTrue(Place.cancel.style(cancelIsDefault: true).prominent)
        XCTAssertFalse(Place.destructive.style(cancelIsDefault: true).prominent)
        for place in [Place.cancel, .primary, .destructive] {
            for cancelIsDefault in [false, true] {
                XCTAssertTrue(place.style(cancelIsDefault: cancelIsDefault).large, "a sheet's size, a size up from the toast cards'")
            }
        }
        let plain: PromptButtonStyle = .darniSheet
        XCTAssertTrue(plain.large)
        XCTAssertFalse(plain.prominent)

        XCTAssertEqual(Place.primary.key(), .defaultAction)
        XCTAssertEqual(Place.cancel.key(), .cancelAction)
        XCTAssertEqual(Place.cancel.key(cancelIsDefault: true), .defaultAction)
        XCTAssertNil(Place.primary.key(cancelIsDefault: true))
    }

    /// The row's code: one style per place, the plain one for what a sheet adds, and no stock style.
    func testTheRowIsWrittenWithDarnisStylesOnly() throws {
        let code = try DarniMenuTesting.code("ReArc/Prompts/DarniSheetButtons.swift")
        XCTAssertTrue(code.contains("leading().buttonStyle(.darniSheet)"), "a sheet's own buttons wear the plain style without asking")
        XCTAssertTrue(code.contains(".buttonStyle(place.style(cancelIsDefault: cancelIsDefault))"))
        XCTAssertTrue(code.contains(".keyboardShortcut(key(for: place))"))
        XCTAssertEqual(T.count(T.stockButtonStyle, in: code), 0)
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: code), [])
    }

    /// A sheet is on the system's background: dark ink in a light sheet, light ink in a dark one.
    func testTheChromeFollowsTheSheetsOwnAppearance() throws {
        func brightness(_ color: Color) throws -> CGFloat {
            try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB)).brightnessComponent
        }
        XCTAssertLessThan(try brightness(DarniSheetChrome.colors(dark: false).title), 0.4)
        XCTAssertGreaterThan(try brightness(DarniSheetChrome.colors(dark: true).title), 0.6)
        for dark in [false, true] {
            let log = Log()
            _ = DarniMenuTesting.mount(ChromeProbe(log: log).darniSheetChrome(), size: NSSize(width: 200, height: 80), dark: dark, test: self)
            let seen = try XCTUnwrap(log.chrome.last, "the sheet's content was drawn")
            XCTAssertEqual(seen.title, ThemeChromeColors.outsideSpaces(dark: dark).title, "dark \(dark)")
            XCTAssertEqual(seen.isDark, dark)
        }
        // Without the modifier a sheet has the light fallback whatever its appearance: the reason for it.
        let log = Log()
        _ = DarniMenuTesting.mount(ChromeProbe(log: log), size: NSSize(width: 200, height: 80), dark: true, test: self)
        XCTAssertEqual(log.chrome.last?.isDark, false)
    }

    // MARK: Nothing else writes the keys

    /// Return's and Escape's keys are written on a button in one place. A file that writes one by
    /// hand is listed here with why: a new sheet that does so fails until it uses the row or says why.
    func testOnlyTheRowWritesReturnAndEscapeOnAButton() throws {
        let allowed: [String: String] = [
            "Prompts/DarniSheetButtons.swift": "the row itself",
            "Prompts/ScreenShareSheetView.swift": "security's SS-01 sheet: Open Settings has no Return on purpose, and its buttons are Darni's already",
            "TaskManager/TaskManagerWindow.swift": "a window of its own, with its own Darni sheet button (End task in the warning red)",
            "Import/BrowserImportView.swift": "the import window, not a sheet: listed as left stock",
            "Sidebar/SpaceCreationView.swift": "the New Space page in the sidebar: a plain text Cancel in the theme's ink",
            "Settings/AccountSettingsPane.swift": "the iCloud choice sheet, a column of choices in Settings' own button style: listed as left",
            "Settings/ProfilesArchivedSpacesViews.swift": "buttons of a system alert",
            "Settings/ProfilesCloudViews.swift": "buttons of a system alert",
            "Settings/ProfilesContainerViews.swift": "buttons of a system alert",
        ]
        let root = DarniMenuTesting.sources.appendingPathComponent("ReArc")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        var writers: Set<String> = []
        for url in files {
            let path = String(url.path.dropFirst(root.path.count + 1))
            let code = try DarniMenuTesting.code("ReArc/" + path)
            if T.count(#"\.keyboardShortcut\(\.(defaultAction|cancelAction)\)"#, in: code) > 0 { writers.insert(path) }
        }
        XCTAssertEqual(writers.subtracting(allowed.keys).sorted(), [], "these write Return or Escape on a button by hand")
        XCTAssertEqual(Set(allowed.keys).subtracting(writers).sorted(), [], "these no longer do: take them off the list")
    }
}
