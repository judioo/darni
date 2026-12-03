import AppKit
import SwiftUI
import XCTest
@testable import ReArc

/// What the Darni menu's tests share. Nothing here is ever on screen: views
/// sit in windows far off any display that are never ordered in, a menu's
/// panel is made and laid out but not shown (`DarniMenuPresenter` shows one
/// only over a window that is on screen), and keys and clicks are events
/// made here and handed straight to the view or panel, never posted.
@MainActor
enum DarniMenuTesting {
    /// A menu's titles in order, "—" for a line between groups.
    static func titles(_ items: [DarniMenuItem]) -> [String] { items.map { $0.isSeparator ? "—" : $0.title } }

    static func item(_ title: String, in items: [DarniMenuItem], file: StaticString = #filePath, line: UInt = #line) throws -> DarniMenuItem {
        try XCTUnwrap(items.first { !$0.isSeparator && $0.title == title }, "no \"\(title)\" in \(titles(items))", file: file, line: line)
    }

    // MARK: Events

    static func key(_ keyCode: UInt16, _ characters: String = "", modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let returnKey: UInt16 = 36
    static let escape: UInt16 = 53
    static let space: UInt16 = 49

    static func click(_ type: NSEvent.EventType, at point: NSPoint, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    // MARK: Hosting

    static let farOff = NSPoint(x: -30000, y: -30000)

    /// `view` in a window far off screen, laid out, with its accessibility tree built.
    static func mount<V: View>(_ view: V, size: NSSize, dark: Bool = false, test: XCTestCase) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: farOff, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        test.addTeardownBlock { @MainActor in
            DarniMenuPresenter.shared.close()
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        settle(host)
        AccessibilityTree.setAssistiveClient(true)
        _ = host.accessibilityChildren()
        settle(host)
        return host
    }

    static func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    }

    /// What VoiceOver reads as an element's value, when it is text.
    static func value(of element: AnyObject) -> String? {
        let selector = NSSelectorFromString("accessibilityValue")
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue() as? String
    }

    /// The views that open a Darni menu under `root`, in order.
    static func menuHosts(in root: NSView) -> [DarniMenuHostView] {
        if let host = root as? DarniMenuHostView { return [host] }
        return root.subviews.flatMap(menuHosts(in:))
    }

    // MARK: Pictures

    /// The menu as its panel draws it, on a backdrop, in light or dark.
    static func picture(of state: DarniMenuState, minWidth: CGFloat = DarniMenuMetrics.minWidth, dark: Bool) throws -> NSBitmapImageRep {
        let fitting = NSHostingView(rootView: DarniMenuList(state: state, minWidth: minWidth)).fittingSize
        let size = NSSize(width: fitting.width + 40, height: fitting.height + 40)
        let view = DarniMenuList(state: state, minWidth: minWidth)
            .frame(width: size.width, height: size.height)
            .background(dark ? Color(white: 0.11) : Color(red: 0.95, green: 0.94, blue: 0.92))
        let window = OffscreenWindow(contentRect: NSRect(origin: farOff, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        for _ in 0 ..< 2 { settle(host) }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Keeps a picture when `DARNI_MENU_LOOK_DIR` names a folder; the checks run either way.
    static func keep(_ rep: NSBitmapImageRep, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["DARNI_MENU_LOOK_DIR"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(name).png"))
    }

    /// The colour at a point of a picture, from its top-left corner.
    static func color(_ rep: NSBitmapImageRep, at point: NSPoint) -> NSColor? {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
    }

    /// A source file's code, without its comment lines: a comment may name what was replaced.
    static func code(_ path: String) throws -> String {
        try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }

    /// The stock menus and pickers `text` uses, by what they are written as:
    /// SwiftUI's `Menu`, `Picker` and `contextMenu`, AppKit's `NSMenu`,
    /// `NSPopUpButton` and the shell's stock `darniContextMenu`. A name that
    /// only ends in Menu (`MediaStripMenu {`, `.darniMenu(`) is not one.
    static func stockMenus(in text: String) -> [String] {
        let patterns = [#"(?<![A-Za-z0-9_])Menu\s*[\{\(]"#, #"(?<![A-Za-z0-9_])Picker\s*[\{\(]"#, #"\.contextMenu\b"#, #"\bNSMenu\b"#,
                        #"\bNSPopUpButton\b"#, #"\.darniContextMenu\b"#, #"\.menuStyle\b"#]
        return patterns.filter { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// The shell's Sources folder.
    static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }
}
