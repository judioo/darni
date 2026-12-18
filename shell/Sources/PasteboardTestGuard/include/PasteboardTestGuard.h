#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The test bundles' guard on the person's clipboard (owner bug 12-18). Every
/// test target links this target; when a test bundle loads, the guard puts a
/// private stand-in behind `NSPasteboard.general` (and `NSPasteboard(name: .general)`)
/// for the whole process, so nothing a test does can reach the person's
/// clipboard or raise the "paste from other apps" alert. Any touch of it is a
/// bug: inside an XCTest test it fails that test with the caller; anywhere else
/// (Swift Testing, between tests, at start-up) the process prints the callers
/// and exits with status 1 when it ends. Tests use a pasteboard of their own
/// (`NSPasteboard.withUniqueName()`, released in tearDown) or, in the shell,
/// `AppPasteboard.general`, which is private in a test process.

/// Whether the stand-in answers for the general pasteboard in this process.
BOOL PasteboardTestGuardIsInstalled(void);

/// The stand-in's name (never the system's general pasteboard's).
NSString *PasteboardTestGuardStandInName(void);

/// How many times this process has touched the general pasteboard so far.
NSUInteger PasteboardTestGuardTouchCount(void);

/// Posted on the main thread when an XCTest test case starts and when it has
/// finished (object nil). The shell's `AppPasteboard` releases its private
/// board on "did finish", so every test gets a fresh one.
FOUNDATION_EXPORT NSNotificationName const PasteboardTestGuardTestCaseWillStart;
FOUNDATION_EXPORT NSNotificationName const PasteboardTestGuardTestCaseDidFinish;

NS_ASSUME_NONNULL_END
