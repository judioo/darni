import AppKit
import PasteboardTestGuard
@testable import ReArc
import SidebarModel
import XCTest

/// Owner bug 12-18: tests wrote to NSPasteboard.general, the owner's clipboard
/// (Copy Download Link, and every copy path whose pasteboard a test left at its
/// default). `AppPasteboard.general` is the one default every copy and paste
/// path takes; in a test process it is a private board per test.
final class AppPasteboardTests: XCTestCase {
    func testOnlyThePersonsOwnRunsUseTheirClipboard() {
        func uses(_ place: ShellDataLocation.Place, test: Bool = false) -> Bool {
            AppPasteboard.usesPersonsClipboard(place: place, testProcess: test)
        }
        XCTAssertTrue(uses(.person))
        XCTAssertTrue(uses(.given("/tmp/darni-preview")), "REARC_DATA_DIR (Darni Preview) is a person's run")
        XCTAssertTrue(uses(.throwaway(.engineFolder)), "a launch on another engine folder is a person's run")
        XCTAssertFalse(uses(.throwaway(.selfTest)))
        XCTAssertFalse(uses(.throwaway(.launchProbe)))
        XCTAssertFalse(uses(.throwaway(.bench)))
        XCTAssertFalse(uses(.throwaway(.testProcess)))
        XCTAssertFalse(uses(.person, test: true), "a test process never, whatever its data folder")
        XCTAssertFalse(AppPasteboard.usesPersonsClipboard, "this test process")
    }

    /// Every copy and paste default in the shell is this test's private board.
    func testTheDefaultsAreThisTestsPrivateBoard() {
        let before = PasteboardTestGuardTouchCount()
        let board = AppPasteboard.general
        XCTAssertNotEqual(board.name, .general)
        XCTAssertNotEqual(board.name.rawValue, PasteboardTestGuardStandInName(), "its own board, not the guard's stand-in")
        XCTAssertTrue(AppPasteboard.general === board, "one board for the whole test")
        XCTAssertEqual(AppPasteboard.privateBoardName, board.name)

        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-app-pasteboard-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store,
                                     persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        XCTAssertTrue(model.linkPasteboard === board, "Copy URL, Markdown, Quote and clean links")
        XCTAssertTrue(model.capturePasteboard === board, "the capture menu's Copy")
        XCTAssertTrue(model.downloads.pasteboard === board, "Copy and Copy Download Link")
        XCTAssertTrue(DownloadsController(fileURL: nil).pasteboard === board)
        XCTAssertEqual(PasteboardTestGuardTouchCount(), before, "nothing here touched the general pasteboard")
    }

    /// A test's board is released when the test finishes (the guard posts it);
    /// the next use makes a new one.
    func testEachTestGetsAFreshBoard() {
        let first = AppPasteboard.general
        first.clearContents()
        first.setString("from an earlier test", forType: .string)
        NotificationCenter.default.post(name: AppPasteboard.testCaseDidFinish, object: nil)
        XCTAssertNil(AppPasteboard.privateBoardName, "released")
        let next = AppPasteboard.general
        XCTAssertNotEqual(next.name, first.name)
        XCTAssertNil(next.string(forType: .string))
        XCTAssertEqual(AppPasteboard.testCaseDidFinish.rawValue, PasteboardTestGuardTestCaseDidFinish.rawValue,
                       "the name the guard posts")
    }

    /// No other code names the general pasteboard: each copy or paste takes
    /// `AppPasteboard.general` or a pasteboard it is given. The test guard
    /// catches what this scan cannot (AppKit's and the engines' own paths).
    func testNothingElseNamesTheGeneralPasteboard() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let patterns = [
            #"NSPasteboard\s*\.\s*general\b"#,
            #"NSPasteboard\s*\(\s*name:\s*\.general\s*\)"#,
            #"NSPasteboard\.Name\.general\b"#,
            #"\bgeneralPasteboard\b"#,
            #"NSPasteboardNameGeneral"#,
            #":\s*NSPasteboard\s*=\s*\.general\b"#,
            #"\(\s*from:\s*\.general\s*\)"#,
        ].map { try! NSRegularExpression(pattern: $0) }
        let allowed: Set<String> = [
            "Sources/ReArc/AppPasteboard.swift",
            "Tests/ReArcTests/AppPasteboardTests.swift",
            // The guard's own checks name the general pasteboard on purpose.
            "Tests/ReArcTests/PasteboardTestGuardTests.swift",
            "Tests/SidebarModelTests/PasteboardTestGuardTests.swift",
            "Tests/OnboardingTests/PasteboardTestGuardTests.swift",
            "Tests/ArcBenchCoreTests/PasteboardTestGuardTests.swift",
        ]
        var found: [String] = []
        var scanned = 0
        for folder in ["Sources", "Tests"] {
            let root = shell.appendingPathComponent(folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            for file in files where file.pathExtension == "swift" {
                let relative = String(file.path.dropFirst(shell.path.count + 1))
                guard !allowed.contains(relative) else { continue }
                scanned += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                for (number, line) in text.components(separatedBy: "\n").enumerated() {
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                    let range = NSRange(line.startIndex..., in: line)
                    if patterns.contains(where: { $0.firstMatch(in: line, range: range) != nil }) {
                        found.append("\(relative):\(number + 1): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        XCTAssertGreaterThan(scanned, 500, "the scan found the shell's sources")
        XCTAssertEqual(found, [], "use AppPasteboard.general (or a pasteboard the code is given) instead")
    }
}
