import AppKit
import SidebarModel

/// The pasteboard Darni copies to and pastes from: the one default every copy
/// and paste path takes (Copy URL, Markdown, Quote, Copy Download Link, clean
/// links, capture Copy, Copy Image Address, the command bar's assistant copy,
/// Copy figures, a note's Copy as Markdown, Paste for a space icon or avatar).
///
/// In the person's own run it is `NSPasteboard.general`, their clipboard. In a
/// run that is not theirs it is a private pasteboard, so nothing automated puts
/// data on their clipboard, where a clipboard manager records it (owner bug
/// 12-18: test copies froze the owner's clipboard manager on rich HTML), and
/// nothing reads it, which can raise macOS's "paste from other apps" alert:
/// - a test process: a fresh private board per XCTest test, released when the
///   test finishes (the test bundles' `PasteboardTestGuard` says when), and
///   failing any test that touches `.general` itself;
/// - the self-test, a launch probe and the bench (`ShellDataLocation`'s
///   throwaway launches): one private board for the run.
/// A run on a given data folder (`REARC_DATA_DIR`, Darni Preview) or another
/// engine folder is a person's and keeps their clipboard.
///
/// Nothing else in the shell names `NSPasteboard.general`
/// (`AppPasteboardTests.testNothingElseNamesTheGeneralPasteboard`).
enum AppPasteboard {
    /// Whether this run copies to the person's clipboard.
    static let usesPersonsClipboard = usesPersonsClipboard(place: ShellDataLocation.place, testProcess: ShellFileLog.isTestProcess)

    static func usesPersonsClipboard(place: ShellDataLocation.Place, testProcess: Bool) -> Bool {
        if testProcess { return false }
        switch place {
        case .person, .given: return true
        case .throwaway(let why):
            switch why {
            case .selfTest, .launchProbe, .bench, .testProcess: return false
            case .engineFolder: return true
            }
        }
    }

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
            atexit { AppPasteboard.releasePrivateBoard() }
        }
        return board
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

    private static func releasePrivateBoard() {
        lock.lock()
        let board = privateBoard
        privateBoard = nil
        lock.unlock()
        board?.releaseGlobally()
    }
}
