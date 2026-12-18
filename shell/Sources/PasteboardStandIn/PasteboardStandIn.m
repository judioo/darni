// See include/PasteboardStandIn.h. Built with ARC (Package.swift, run_c_abi.py).
#import "PasteboardStandIn.h"

#import <objc/runtime.h>

static NSPasteboard *standIn;
static PasteboardStandInTouch onTouch;
static IMP systemNamed;

static NSPasteboard *PasteboardStandInGeneral(__unused id self, __unused SEL cmd) {
    if (onTouch) onTouch();
    return standIn;
}

static NSPasteboard *PasteboardStandInNamed(id self, SEL cmd, NSPasteboardName name) {
    if ([name isEqualToString:NSPasteboardNameGeneral]) {
        if (onTouch) onTouch();
        return standIn;
    }
    return ((NSPasteboard * (*)(id, SEL, NSPasteboardName)) systemNamed)(self, cmd, name);
}

BOOL PasteboardStandInInstall(NSPasteboard *board, PasteboardStandInTouch touched) {
    static dispatch_once_t once;
    __block BOOL done = NO;
    dispatch_once(&once, ^{
        Class meta = object_getClass(NSPasteboard.class);
        Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
        Method named = class_getClassMethod(NSPasteboard.class, @selector(pasteboardWithName:));
        if (board == nil || general == NULL || named == NULL) return;
        standIn = board;
        onTouch = touched;
        systemNamed = method_getImplementation(named);
        class_replaceMethod(meta, @selector(generalPasteboard), (IMP)PasteboardStandInGeneral, method_getTypeEncoding(general));
        class_replaceMethod(meta, @selector(pasteboardWithName:), (IMP)PasteboardStandInNamed, method_getTypeEncoding(named));
        done = YES;
    });
    return done;
}

NSPasteboard *PasteboardStandInBoard(void) { return standIn; }

BOOL PasteboardStandInIsOwnFunction(const void *start) {
    return start == (const void *)PasteboardStandInGeneral || start == (const void *)PasteboardStandInNamed;
}
