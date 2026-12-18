import AppKit
import PasteboardStandIn
import PasteboardTestGuard
@testable import ReArc
import SidebarModel
import XCTest

/// Owner bug 12-18: tests wrote to NSPasteboard.general, the owner's clipboard
/// (Copy Download Link, and every copy path whose pasteboard a test left at its
/// default). `AppPasteboard.general` is the one default every copy and paste
/// path takes; in a test process it is a private board per test.
final class AppPasteboardTests: XCTestCase {
    /// The clipboard follows the one rule for whose run this is (`PersonalResource`, pinned in
    /// SidebarModelTests' PersonalResourceTests); a run that is not the person's puts its private
    /// board in place of the general pasteboard for the whole process, except a test process,
    /// where the test guard already has.
    func testTheClipboardFollowsTheOneRuleAndOnlyOtherRunsStandIn() {
        XCTAssertFalse(AppPasteboard.usesPersonsClipboard, "this test process")
        XCTAssertEqual(AppPasteboard.usesPersonsClipboard, PersonalResource.clipboard.isPersons)
        XCTAssertTrue(AppPasteboard.shouldInstallStandIn(usesPersonsClipboard: false, testProcess: false),
                      "QA, verify and clip copies, REARC_DATA_DIR, the self-test")
        XCTAssertFalse(AppPasteboard.shouldInstallStandIn(usesPersonsClipboard: true, testProcess: false),
                       "never in the person's own run, nor Darni Preview")
        XCTAssertFalse(AppPasteboard.shouldInstallStandIn(usesPersonsClipboard: false, testProcess: true), "the guard's")
        let before = PasteboardTestGuardTouchCount()
        XCTAssertFalse(AppPasteboard.installStandIn(), "a test process keeps the guard's stand-in")
        XCTAssertEqual(PasteboardStandInBoard()?.name.rawValue, PasteboardTestGuardStandInName(),
                       "the one stand-in implementation is the guard's here")
        XCTAssertEqual(PasteboardTestGuardTouchCount(), before)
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
        XCTAssertEqual(AppPasteboard.testCaseDidFinish, Notification.Name.PasteboardTestGuardTestCaseDidFinish,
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
