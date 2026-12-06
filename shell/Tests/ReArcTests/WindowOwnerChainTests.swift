import AppKit
import XCTest
@testable import ReArc

/// `NSWindow.ownerChain`: the one walk from a window to the windows it hangs off, shared by
/// `keyPrivateWindow`, `DarniQuestions.question(over:)` and `ChromiumShell.frontWindow`
/// (consistency, REVIEW-74d6b52da-b590411b8). Windows are off every screen and never ordered in.
@MainActor
final class WindowOwnerChainTests: XCTestCase {
    private func window() -> NSWindow {
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 120, height: 80),
                                     styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in
            window.parent?.removeChildWindow(window)
            window.close()
        }
        return window
    }

    /// A chain of `count` windows, each a child of the one before. The last is the innermost.
    private func chain(_ count: Int) -> [NSWindow] {
        let windows = (0 ..< count).map { _ in window() }
        for (owner, child) in zip(windows, windows.dropFirst()) { owner.addChildWindow(child, ordered: .above) }
        return windows
    }

    func testAWindowThatHangsOffNothingIsItsOwnChain() {
        let alone = window()
        XCTAssertEqual(alone.ownerChain.count, 1)
        XCTAssertTrue(alone.ownerChain.first === alone)
    }

    /// A popover on a popover on a window: the window itself first, then its owners outwards.
    func testTheChainGoesFromTheWindowToItsOwnersNearestFirst() {
        let windows = chain(3)
        let found = windows[2].ownerChain
        XCTAssertEqual(found.count, 3)
        for (index, owner) in found.enumerated() { XCTAssertTrue(owner === windows[2 - index], "step \(index)") }
        XCTAssertEqual(windows[0].ownerChain.count, 1, "an owner's chain does not go down to its children")
    }

    /// The bound is eight windows looked at, the starting one included.
    func testTheChainLooksAtEightWindowsAtMost() {
        XCTAssertEqual(NSWindow.ownerChainLimit, 8)
        let windows = chain(11)
        let found = windows[10].ownerChain
        XCTAssertEqual(found.count, 8)
        XCTAssertTrue(found.first === windows[10])
        XCTAssertTrue(found.last === windows[3], "the eighth window, and no further")
        XCTAssertEqual(Set(found.map(ObjectIdentifier.init)).count, 8, "none twice")
    }

    /// The three walks read the one chain: no loop of their own over `sheetParent` and `parent`.
    func testEveryOwnerWalkReadsTheOneChain() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        var walks: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8)
            if code.contains("sheetParent ??") { walks.append(file.lastPathComponent) }
        }
        XCTAssertEqual(walks, ["WindowOwnerChain.swift"], "an owner walk outside NSWindow.ownerChain")
        for path in ["Private/PrivateWindow.swift", "Prompts/DarniConfirm.swift", "Chromium/ChromiumHost.swift"] {
            let code = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(code.contains(".ownerChain"), "\(path) reads the chain")
        }
    }
}
