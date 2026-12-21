#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One private pasteboard in place of the general one, for a whole process (owner bug 12-18).
/// Replaces +[NSPasteboard generalPasteboard] and +[NSPasteboard pasteboardWithName:] (for
/// NSPasteboardNameGeneral only), the two ways AppKit, WebKit, the engine's ui::Clipboard and our
/// own code name the person's clipboard, so every copy and paste in the process uses `board`.
///
/// The one implementation, used by:
/// - the shell (`AppPasteboard.installStandIn`) in a run that is not the person's own
///   (`PersonalResource.clipboard`): QA, verify and clip copies, the self-test;
/// - the test bundles' guard (`PasteboardTestGuard`), which also fails a test that touched it;
/// - every C-ABI test host (engine/tests/c_abi_private_pasteboard.mm compiles this file by path).
/// Never in the person's own run: the shell installs it only when the rule says so.

/// Called on every touch of the general pasteboard, before the stand-in is returned.
typedef void (*PasteboardStandInTouch)(void);

/// Puts `board` in place of the general pasteboard. Once per process: a second call changes
/// nothing and returns NO. NO also when the accessors could not be replaced.
BOOL PasteboardStandInInstall(NSPasteboard *board, PasteboardStandInTouch _Nullable touched);

/// The board installed, or nil.
NSPasteboard *_Nullable PasteboardStandInBoard(void);

/// The replacement accessors' addresses, so a stack walk can skip them.
BOOL PasteboardStandInIsOwnFunction(const void *_Nullable start);

NS_ASSUME_NONNULL_END
