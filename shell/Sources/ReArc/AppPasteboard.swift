import AppKit
import PasteboardStandIn
import SidebarModel

/// The pasteboard Darni copies to and pastes from: the one default every copy
/// and paste path takes (Copy URL, Markdown, Quote, Copy Download Link, clean
/// links, capture Copy, Copy Image Address, the command bar's assistant copy,
/// Copy figures, a note's Copy as Markdown, Paste for a space icon or avatar,
/// Peek at URL's read).
///
/// In the person's own run (`PersonalResource.clipboard`, the one rule for whose
/// run this is) it is `NSPasteboard.general`, their clipboard. In any other run
/// it is a private pasteboard, so nothing automated puts data on their clipboard,
/// where a clipboard manager records it (owner bug 12-18: test copies froze the
/// owner's clipboard manager on rich HTML), and nothing reads it, which can raise
/// macOS's "paste from other apps" alert:
/// - a test process: a fresh private board per XCTest test, released when the
///   test finishes (the test bundles' `PasteboardTestGuard` says when), and
///   failing any test that touches `.general` itself;
/// - every other run that is not the person's (QA, verify and clip copies, a
///   made-up home, `REARC_DATA_DIR`, the self-test, a probe, the bench): one
///   private board for the run, which `installStandIn` also puts in place of the
///   general pasteboard for the whole process, so AppKit's text fields, WebKit
///   and the engine's own clipboard (ui::Clipboard: a copy or paste inside a page)
///   use it too.
/// Darni Preview keeps the person's clipboard: `PersonalResource.exceptions`.
///
/// Nothing else in the shell names `NSPasteboard.general`
/// (`AppPasteboardTests.testNothingElseNamesTheGeneralPasteboard`).
enum AppPasteboard {
    /// Whether this run copies to the person's clipboard.
    static var usesPersonsClipboard: Bool { PersonalResource.clipboard.isPersons }

    /// Where copies go and pastes come from now.
    static var general: NSPasteboard {
        if usesPersonsClipboard { return .general }
        lock.lock()
        defer { lock.unlock() }
        if let board = privateBoard { return board }
        let board = NSPasteboard.withUniqueName()
        privateBoard = board
        if !watching {
            watching = true
            // The test bundles' guard posts this when an XCTest test case has finished.
            NotificationCenter.default.addObserver(forName: testCaseDidFinish, object: nil, queue: nil) { _ in
                AppPasteboard.releasePrivateBoard()
            }
            atexit { AppPasteboard.releasePrivateBoard(atExit: true) }
        }
        return board
    }

    /// Puts this run's private board in place of the general pasteboard for the whole process,
    /// in a run that is not the person's (`ReArcMain`, before the engine starts). Nothing in the
    /// person's own run; nothing in a test process, where the test guard has already done it.
    /// Whether the stand-in is in place afterwards.
    @discardableResult
    static func installStandIn() -> Bool {
        guard shouldInstallStandIn(usesPersonsClipboard: usesPersonsClipboard, testProcess: ShellFileLog.isTestProcess) else {
            return false
        }
        let board = general
        lock.lock()
        keepsBoardForTheRun = true
        lock.unlock()
        return PasteboardStandInInstall(board, nil)
    }

    static func shouldInstallStandIn(usesPersonsClipboard: Bool, testProcess: Bool) -> Bool {
        !usesPersonsClipboard && !testProcess
    }

    /// Whether every copy in this process, the engine's own included, goes to this run's private
    /// board: the self-test checks it before any step that copies inside a page.
    static var systemPasteboardIsPrivate: Bool {
        guard !usesPersonsClipboard, let standIn = PasteboardStandInBoard() else { return false }
        return NSPasteboard.general === standIn && standIn.name != .general
    }

    /// The private board's name in a run that is not the person's (nil before its first use).
    static var privateBoardName: NSPasteboard.Name? {
        lock.lock()
        defer { lock.unlock() }
        return privateBoard?.name
    }

    static let testCaseDidFinish = Notification.Name("DarniTestCaseDidFinish")

    private static let lock = NSLock()
    private static var privateBoard: NSPasteboard?
    private static var watching = false
    /// The stand-in holds the board: it lives until the process ends.
    private static var keepsBoardForTheRun = false

    private static func releasePrivateBoard(atExit: Bool = false) {
        lock.lock()
        let releases = atExit || !keepsBoardForTheRun
        let board = releases ? privateBoard : nil
        if releases { privateBoard = nil }
        lock.unlock()
        board?.releaseGlobally()
    }
}
