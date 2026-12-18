// Compiled into every C-ABI test host by run_c_abi.py (owner bug 12-18).
// A host runs the engine in its own process, and the engine's clipboard is the
// general pasteboard (ui/base/clipboard: NSPasteboard.generalPasteboard and
// +pasteboardWithName:NSPasteboardNameGeneral). The context kind's Copy Link,
// Cut, Copy and Paste, and the permissions kind's navigator.clipboard.readText(),
// would write the person's clipboard (their clipboard manager records each
// copy) or read it (macOS's "paste from other apps" alert). So every host puts
// one private pasteboard in place of the general one for the whole run, released
// at exit; the hosts' own checks read it the same way the engine writes it.
//
// The stand-in is the shell's one implementation (shell/Sources/PasteboardStandIn,
// also used by the app in runs that are not the person's and by the test bundles'
// guard), included here as source: the runner builds hosts as Objective-C++ with
// -std=c++20, which a .m input file does not take.
#include "../../shell/Sources/PasteboardStandIn/PasteboardStandIn.m"

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static NSPasteboard* hostBoard;

static void ReleaseHostBoard() { [hostBoard releaseGlobally]; }

__attribute__((constructor)) static void StandInForTheGeneralPasteboard() {
  hostBoard = [NSPasteboard pasteboardWithUniqueName];
  if (!hostBoard || !PasteboardStandInInstall(hostBoard, nullptr)) {
    fprintf(stderr, "TEST HOST: no private pasteboard; refusing to run on the person's clipboard\n");
    _exit(70);
  }
  atexit(ReleaseHostBoard);
}
