// The test bundles' guard on the person's clipboard; see include/PasteboardTestGuard.h.
//
// Owner bug 12-18: tests copied to NSPasteboard.general, the owner's real
// clipboard. Their clipboard manager records every change and froze on a rich
// HTML copy. This target is linked into every test target only (Package.swift);
// the app never links it.
//
// How: at load, +[NSPasteboard generalPasteboard] and +[NSPasteboard
// pasteboardWithName:] (for the general name) are replaced so they return a
// private stand-in and note the touch. The stand-in keeps the clipboard safe
// whatever the code under test does (AppKit's and WebKit's own copy paths
// included); the note makes the touch a failure, so a leak is fixed in the
// code and not hidden by the stand-in.
//
// A touch is ours when our code (the test bundle: tests and the code under
// test) is on the stack before the nearest hand-off from libdispatch or the run
// loop. Apple's own asynchronous work also touches the general pasteboard
// (ShareKit while it lists sharing services for a share menu; AppKit's
// +[NSApplication initialize]); the stand-in answers it, it is counted and
// listed at exit, and it fails nothing: no test can route it.

#import "PasteboardTestGuard.h"

#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>

NSNotificationName const PasteboardTestGuardTestCaseWillStart = @"DarniTestCaseWillStart";
NSNotificationName const PasteboardTestGuardTestCaseDidFinish = @"DarniTestCaseDidFinish";

static NSPasteboard *standIn;
static IMP systemNamed;
static NSLock *lock;
static NSUInteger touches;
/// Touches with no XCTest test running (Swift Testing, start-up, between tests).
static NSMutableArray<NSString *> *strays;
/// The XCTest test case running now, and the last one a touch failed (one failure per test).
static __weak id running;
static __weak id failed;
static BOOL installed;
/// Apple's own touches (see the top), by the first frame outside the guard.
static NSCountedSet<NSString *> *systemTouches;

static void noteTouch(void);
static NSPasteboard *guardedGeneral(id self, SEL _cmd);
static NSPasteboard *guardedNamed(id self, SEL _cmd, NSPasteboardName name);

static BOOL isGuardFrame(const Dl_info *info) {
    void *start = info->dli_saddr;
    return start == (void *)noteTouch || start == (void *)guardedGeneral || start == (void *)guardedNamed;
}

static BOOL isSystemImage(const char *path) {
    return strncmp(path, "/System/", 8) == 0 || strncmp(path, "/usr/lib/", 9) == 0
        || strstr(path, ".app/Contents/Developer/") != NULL   // XCTest, Swift Testing
        || strncmp(path, "/Library/Developer/", 19) == 0;     // the command line tools' copies
}

/// Whether our code made this touch (nil `top` stays nil then), or else the
/// first frame outside the guard, for the system touches' list.
static BOOL touchIsOurs(NSString **top) {
    NSArray<NSNumber *> *addresses = [NSThread callStackReturnAddresses];
    NSArray<NSString *> *symbols = [NSThread callStackSymbols];
    BOOL first = YES;
    for (NSUInteger i = 1; i < addresses.count; i++) {
        Dl_info info;
        if (!dladdr((const void *)addresses[i].unsignedLongValue, &info) || info.dli_fname == NULL) continue;
        if (isGuardFrame(&info)) continue;
        if (first && top && i < symbols.count) *top = symbols[i];
        first = NO;
        if (strstr(info.dli_fname, "/libdispatch.dylib")) return NO;
        if (info.dli_sname && strstr(info.dli_sname, "__CFRUNLOOP_IS_CALLING_OUT")) return NO;
        if (!isSystemImage(info.dli_fname)) return YES;
    }
    return NO;
}

static NSString *callers(void) {
    NSArray<NSString *> *stack = [NSThread callStackSymbols];
    // 0 is this function, 1 noteTouch, 2 the replaced accessor.
    NSRange range = NSMakeRange(3, MIN((NSUInteger)8, stack.count > 3 ? stack.count - 3 : 0));
    return [[stack subarrayWithRange:range] componentsJoinedByString:@"\n"];
}

static void noteTouch(void) {
    NSString *top = nil;
    if (!touchIsOurs(&top)) {
        [lock lock];
        touches += 1;
        [systemTouches addObject:top ?: @"?"];
        [lock unlock];
        return;
    }
    NSString *where = callers();
    [lock lock];
    touches += 1;
    id test = running;
    BOOL report = test != nil && test != failed;
    if (report) failed = test;
    if (test == nil) [strays addObject:where];
    [lock unlock];
    if (!report) return;
    NSString *message = [NSString stringWithFormat:
        @"This test touched NSPasteboard.general, the person's clipboard (owner bug 12-18). "
        @"Use a private pasteboard: NSPasteboard.withUniqueName() released in tearDown, or "
        @"AppPasteboard.general in the shell (private in a test process). Called from:\n%@", where];
    SEL record = @selector(recordFailureWithDescription:inFile:atLine:expected:);
    if ([test respondsToSelector:record]) {
        ((void (*)(id, SEL, NSString *, NSString *, NSUInteger, BOOL))objc_msgSend)(
            test, record, message, @__FILE__, (NSUInteger)__LINE__, YES);
    }
}

static NSPasteboard *guardedGeneral(__unused id self, __unused SEL _cmd) {
    noteTouch();
    return standIn;
}

static NSPasteboard *guardedNamed(id self, SEL _cmd, NSPasteboardName name) {
    if ([name isEqualToString:NSPasteboardNameGeneral]) {
        noteTouch();
        return standIn;
    }
    return ((NSPasteboard * (*)(id, SEL, NSPasteboardName)) systemNamed)(self, _cmd, name);
}

static void reportStraysAtExit(void) {
    [standIn releaseGlobally];
    [lock lock];
    NSArray<NSString *> *found = [strays copy];
    NSCountedSet<NSString *> *system = [systemTouches copy];
    [lock unlock];
    if (system.count > 0) {
        fprintf(stderr, "\nnote: PasteboardTestGuard: Apple's own asynchronous work touched the general pasteboard "
                        "(the stand-in answered; not a failure):\n");
        for (NSString *top in system) fprintf(stderr, "  %lu x %s\n", (unsigned long)[system countForObject:top], top.UTF8String);
        fflush(stderr);
    }
    if (found.count == 0) return;
    fprintf(stderr, "\nerror: PasteboardTestGuard: %lu touch(es) of NSPasteboard.general outside an XCTest test "
                    "(Swift Testing, start-up or between tests). The person's clipboard was not touched "
                    "(a private stand-in answered), but each is a bug:\n",
            (unsigned long)found.count);
    for (NSString *where in found) fprintf(stderr, "--\n%s\n", where.UTF8String);
    fflush(stdout);
    fflush(stderr);
    _exit(1);
}

@interface PasteboardTestGuardObserver : NSObject
@end

@implementation PasteboardTestGuardObserver

- (void)testCaseWillStart:(id)testCase {
    [lock lock];
    running = testCase;
    [lock unlock];
    [NSNotificationCenter.defaultCenter postNotificationName:PasteboardTestGuardTestCaseWillStart object:nil];
}

- (void)testCaseDidFinish:(id)testCase {
    [lock lock];
    running = nil;
    [lock unlock];
    [NSNotificationCenter.defaultCenter postNotificationName:PasteboardTestGuardTestCaseDidFinish object:nil];
}

@end

@interface PasteboardTestGuardLoader : NSObject
@end

@implementation PasteboardTestGuardLoader

+ (void)load {
    lock = [NSLock new];
    strays = [NSMutableArray new];
    systemTouches = [NSCountedSet new];
    standIn = [NSPasteboard pasteboardWithUniqueName];
    Class meta = object_getClass(NSPasteboard.class);
    Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
    Method named = class_getClassMethod(NSPasteboard.class, @selector(pasteboardWithName:));
    if (standIn == nil || general == NULL || named == NULL) {
        fprintf(stderr, "error: PasteboardTestGuard could not stand in for the general pasteboard\n");
        _exit(1);
    }
    systemNamed = method_getImplementation(named);
    class_replaceMethod(meta, @selector(generalPasteboard), (IMP)guardedGeneral, method_getTypeEncoding(general));
    class_replaceMethod(meta, @selector(pasteboardWithName:), (IMP)guardedNamed, method_getTypeEncoding(named));
    installed = YES;
    atexit(reportStraysAtExit);

    // XCTest's observation center, found at run time: this target has no XCTest headers.
    Class center = NSClassFromString(@"XCTestObservationCenter");
    Protocol *observation = objc_getProtocol("XCTestObservation");
    if (center == Nil || observation == NULL) return;   // a Swift Testing run: strays are reported at exit
    class_addProtocol(PasteboardTestGuardObserver.class, observation);
    id shared = ((id (*)(id, SEL))objc_msgSend)(center, @selector(sharedTestObservationCenter));
    static PasteboardTestGuardObserver *observer;
    observer = [PasteboardTestGuardObserver new];
    ((void (*)(id, SEL, id))objc_msgSend)(shared, @selector(addTestObserver:), observer);
}

@end

BOOL PasteboardTestGuardIsInstalled(void) { return installed; }

NSString *PasteboardTestGuardStandInName(void) { return standIn.name; }

NSUInteger PasteboardTestGuardTouchCount(void) {
    [lock lock];
    NSUInteger count = touches;
    [lock unlock];
    return count;
}
