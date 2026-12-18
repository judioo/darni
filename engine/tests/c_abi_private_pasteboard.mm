// Compiled into every C-ABI test host by run_c_abi.py (owner bug 12-18).
// A host runs the engine in its own process, and the engine's clipboard is the
// general pasteboard (ui/base/clipboard: NSPasteboard.generalPasteboard and
// +pasteboardWithName:NSPasteboardNameGeneral). The context kind's Copy Link,
// Cut, Copy and Paste, and the permissions kind's navigator.clipboard.readText(),
// would write the person's clipboard (their clipboard manager records each
// copy) or read it (macOS's "paste from other apps" alert). So in a host both
// accessors return one private pasteboard for the whole run, released at exit;
// the hosts' own checks read it the same way the engine writes it.
// Darni itself never links this file. The shell's test bundles have their own
// guard (shell/Sources/PasteboardTestGuard), which also fails the test.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static NSPasteboard* standIn;
static IMP systemNamed;

static NSPasteboard* PrivateGeneral(id, SEL) { return standIn; }

static NSPasteboard* PrivateNamed(id self, SEL cmd, NSPasteboardName name) {
  if ([name isEqualToString:NSPasteboardNameGeneral]) return standIn;
  return ((NSPasteboard * (*)(id, SEL, NSPasteboardName)) systemNamed)(self, cmd, name);
}

static void ReleaseStandIn() { [standIn releaseGlobally]; }

__attribute__((constructor)) static void StandInForTheGeneralPasteboard() {
  standIn = [NSPasteboard pasteboardWithUniqueName];
  Class meta = object_getClass(NSPasteboard.class);
  Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
  Method named = class_getClassMethod(NSPasteboard.class, @selector(pasteboardWithName:));
  if (!standIn || !general || !named) {
    fprintf(stderr, "TEST HOST: no private pasteboard; refusing to run on the person's clipboard\n");
    _exit(70);
  }
  systemNamed = method_getImplementation(named);
  class_replaceMethod(meta, @selector(generalPasteboard), (IMP)PrivateGeneral, method_getTypeEncoding(general));
  class_replaceMethod(meta, @selector(pasteboardWithName:), (IMP)PrivateNamed, method_getTypeEncoding(named));
  atexit(ReleaseStandIn);
}
