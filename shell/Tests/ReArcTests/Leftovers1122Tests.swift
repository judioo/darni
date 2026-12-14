import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Small things found on screen 2026-11-22 (QA build of main 2e0c72cb):
/// Settings › Profiles' Download location button read "Chan…", the
/// Library's Downloads page had a link named for Chromium, and the Media
/// page's empty text named a command the menus do not have.
@MainActor
final class Leftovers1122Tests: XCTestCase {
    /// The accessibility frame of the first element whose label, title or value (a text's words) is `text`, in a hosted view.
    private func frame<V: View>(of text: String, in view: V, size: NSSize) -> NSRect? {
        Build1164TestSupport.hosted(view, size: size) { host, _ in
            let assistive = [NSAccessibility.Attribute(rawValue: "AXManualAccessibility"), NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")]
            for attribute in assistive { (NSApplication.shared as NSObject).accessibilitySetValue(true, forAttribute: attribute) }
            defer { for attribute in assistive { (NSApplication.shared as NSObject).accessibilitySetValue(false, forAttribute: attribute) } }
            _ = host.accessibilityChildren()
            Build1164TestSupport.settle(host)
            func walk(_ root: Any, depth: Int) -> NSRect? {
                let node = root as AnyObject
                guard depth < 14 else { return nil }
                for name in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
                    let selector = NSSelectorFromString(name)
                    guard node.responds(to: selector), let raw = node.perform(selector)?.takeUnretainedValue() else { continue }
                    let found = (raw as? String) ?? (raw as? NSAttributedString)?.string ?? ""
                    if found == text, let element = node as? NSAccessibilityElementProtocol { return element.accessibilityFrame() }
                }
                for child in (node.accessibilityChildren?() as [Any]?) ?? [] {
                    if let frame = walk(child, depth: depth + 1) { return frame }
                }
                return nil
            }
            return walk(host, depth: 0)
        }
    }

    // MARK: Settings › Profiles › Download location

    /// The row in a box `width` wide; the Profiles pane's is `ProfilesSettingsPane.detailWidth`.
    private func rowFrame(of text: String, folder: String, asks: Bool = false, width: CGFloat) throws -> NSRect {
        let row = SettingsGroup { DownloadLocationRowContent(folderName: folder, asks: asks, choose: { _ in }) }.frame(width: width)
        return try XCTUnwrap(frame(of: text, in: row, size: NSSize(width: width, height: 120)),
                             "no \(text) in the Download location row \(width) pt wide")
    }

    /// The box beside the profile list is 341 pt. The row came to more than
    /// that even for "Downloads", and its button gave way: it read "Chan…".
    /// Since 2026-12-08 the control is Arc's pop-up (the folder, Other…, Ask
    /// every time); it keeps its own width in the box all the same.
    func testTheDownloadLocationRowFitsItsBoxBesideTheProfileList() throws {
        let box = ProfilesSettingsPane.detailWidth
        XCTAssertEqual(box, 341, "the Profiles pane's detail column")
        let roomy: CGFloat = 900
        // The pop-up is the element whose value is the choice in effect.
        let popUp = try rowFrame(of: "Downloads", folder: "Downloads", width: roomy)
        XCTAssertGreaterThanOrEqual(popUp.width, 110, "the pop-up with its chevron")
        let label = try rowFrame(of: DownloadLocationRow.label, folder: "Downloads", width: roomy)
        let detail = try rowFrame(of: DownloadLocationRowContent.detail, folder: "Downloads", width: roomy)

        // The ordinary folder, and Ask every time: everything whole and on one line.
        XCTAssertEqual(try rowFrame(of: "Downloads", folder: "Downloads", width: box).width, popUp.width, accuracy: 0.5,
                       "the pop-up is squeezed in the Profiles pane's box")
        XCTAssertEqual(try rowFrame(of: DownloadLocationRow.label, folder: "Downloads", width: box).height, label.height, accuracy: 0.5,
                       "the label wraps")
        XCTAssertEqual(try rowFrame(of: DownloadLocationRowContent.detail, folder: "Downloads", width: box).height, detail.height,
                       accuracy: 0.5, "the detail wraps")
        let asking = try rowFrame(of: DownloadLocationMenu.askTitle, folder: "Downloads", asks: true, width: roomy)
        XCTAssertEqual(try rowFrame(of: DownloadLocationMenu.askTitle, folder: "Downloads", asks: true, width: box).width, asking.width,
                       accuracy: 0.5, "Ask every time is cut short in the box")
        XCTAssertEqual(try rowFrame(of: DownloadLocationRow.label, folder: "Downloads", asks: true, width: box).height, label.height,
                       accuracy: 0.5, "the label wraps beside Ask every time")

        // A long name gives way, never the label's own line: the pop-up is its title's most, 20 pt of padding,
        // 8 to the chevron and the chevron itself (16.5 pt as laid out).
        let most = DownloadLocationRowContent.titleMaxWidth + 20 + 8 + 18
        for folder in ["Downloads from the browser I am testing today", String(repeating: "A very long folder name ", count: 8)] {
            XCTAssertLessThanOrEqual(try rowFrame(of: folder, folder: folder, width: box).width, most, "a long name is shortened")
            XCTAssertEqual(try rowFrame(of: DownloadLocationRow.label, folder: folder, width: box).height, label.height, accuracy: 0.5,
                           "the label keeps its line beside \(folder)")
        }
    }

    // MARK: Library

    func testTheDownloadsPageLinkIsNotNamedForChromium() {
        XCTAssertEqual(LibraryDownloadsPage.enginePageLinkTitle, "Open Downloads Page")
        XCTAssertFalse(LibraryDownloadsPage.enginePageLinkTitle.localizedCaseInsensitiveContains("chromium"))
    }

    /// The Media page's empty text names the capture commands as the File menu and the page's own menu do.
    func testTheMediaPagesEmptyTextNamesTheMenusCommands() {
        let menu = ShellMenus.capture(Build1164TestSupport.makeModel()).flatMap { $0 }.map(\.title)
        let text = LibraryMediaPage.emptyDescription
        XCTAssertTrue(menu.contains(CaptureCommandTitle.fullPage) && menu.contains(CaptureCommandTitle.visibleArea), "\(menu)")
        XCTAssertEqual(CaptureCommandTitle.fullPage, "Capture Full Page")
        XCTAssertTrue(text.contains(CaptureCommandTitle.fullPage), text)
        XCTAssertTrue(text.contains(CaptureCommandTitle.visibleArea), text)
        XCTAssertFalse(text.contains("Capture Page"), "no command is called Capture Page: \(text)")
        XCTAssertEqual(SiteControlCenter.QuickAction.captureFullPage.title, CaptureCommandTitle.fullPage, "the site controls' tile says the same")
    }
}
