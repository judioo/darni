// Compiled into every C-ABI test host by run_c_abi.py (agent integration chip, 2026-12-01).
// A test host must never become the active app: a person may be typing in another app while the
// kinds run. A visibility guard caught two hosts active (dark_mode at launch, agent_compat about a
// second after ready). The window server's log showed a SetFrontProcessWithInfo from the host's
// own connection and then an "application activated" event, with no activation call in the host.
// So, when the runner sets REARC_HOST_REFUSES_ACTIVATION:
// - the host becomes background-only (prohibited) just before AppKit finishes launching, and the
//   window server never activates such an app;
// - every activation call of NSApplication and NSRunningApplication is a no-op, with the caller's
//   stack on stderr ("TEST HOST ACTIVATION REFUSED"), since Chromium activates the app on some
//   paths (NativeWidgetNSWindowBridge showing a views widget with activation, app_controller_mac);
// - an activation that still arrives is logged with its event and stack ("TEST HOST BECOMING
//   ACTIVE").
// Darni itself is a regular app and may activate; this file is never part of it.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

static void Refused(const char* what) {
  fprintf(stderr, "TEST HOST ACTIVATION REFUSED: %s\n", what);
  for (NSString* frame in NSThread.callStackSymbols) fprintf(stderr, "  %s\n", frame.UTF8String);
}

static void Replace(Class cls, SEL selector, id block) {
  Method method = class_getInstanceMethod(cls, selector);
  if (method) method_setImplementation(method, imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void RefuseActivation() {
  // On screen (the runner with REARC_TEST_ON_SCREEN=1, the screen token and the away check): the
  // kind needs its window key in the active app (fullscreen's click, perf's shown frame), and a
  // window of an app that never activates stays behind the front app (2026-12-01, both failed so).
  // macOS grants an activation only to an app with a window on screen (asking at launch, before
  // the host's window, was refused while another app stayed in front): once a window of the host
  // is visible, the host asks, every 0.2 s for up to 30 s, until it is the active app.
  if (getenv("REARC_HOST_ACTIVATES")) {
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil
                                                usingBlock:^(NSNotification*) {
      __block int tries = 0;
      [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer* timer) {
        if (NSApp.active || ++tries > 150) {
          fprintf(stderr, "TEST HOST: on screen, %s\n", NSApp.active ? "the active app" : "never became the active app");
          [timer invalidate];
          return;
        }
        for (NSWindow* window in NSApp.windows) {
          if (!window.visible || window.alphaValue == 0) continue;
          if (@available(macOS 14.0, *)) [NSApp activate];
          [NSApp activateIgnoringOtherApps:YES];
          [window makeKeyWindow];
          break;
        }
      }];
    }];
    return;
  }
  // Off-screen hosts only (the runner sets it); an on-screen kind needs the active window.
  if (!getenv("REARC_HOST_REFUSES_ACTIVATION")) return;
  // The window server activates a host on its own at times, with no activation call in the host:
  // a SetFrontProcessWithInfo from the host's own connection, then an "application activated"
  // event (dark_mode at launch, agent_compat about a second after ready, 2026-12-01). A
  // background-only (prohibited) app is never activated, so the host takes that policy just before
  // AppKit finishes launching, after its own TransformProcessType. Its off-screen window still
  // draws.
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil
                                              usingBlock:^(NSNotification*) {
    // A host that never made itself a UI element is background-only already (LSBackgroundOnly in
    // the runner's copy); AppKit refuses a change to the policy it has.
    if (NSApp.activationPolicy == NSApplicationActivationPolicyProhibited) return;
    if ([NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited])
      fprintf(stderr, "TEST HOST: background-only before launch finishes (policy %ld)\n",
              (long)NSRunningApplication.currentApplication.activationPolicy);
    else
      fprintf(stderr, "TEST HOST ACTIVATION: could not become background-only (policy %ld)\n",
              (long)NSApp.activationPolicy);
  }];
  // Activation that comes from outside the host (the window server, AppKit's own event handling)
  // is not a call above: log where it lands, with the event that carried it.
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillBecomeActiveNotification object:nil queue:nil
                                              usingBlock:^(NSNotification*) {
    NSEvent* event = NSApp.currentEvent;
    fprintf(stderr, "TEST HOST BECOMING ACTIVE: event %s\n", event ? event.description.UTF8String : "(none)");
    NSRunningApplication* front = NSWorkspace.sharedWorkspace.frontmostApplication;
    fprintf(stderr, "  frontmost now: pid %d %s\n", front.processIdentifier, front.localizedName.UTF8String ?: "?");
    for (NSString* frame in NSThread.callStackSymbols) fprintf(stderr, "  %s\n", frame.UTF8String);
  }];
  Replace(NSApplication.class, @selector(activateIgnoringOtherApps:),
          ^(id, BOOL) { Refused("-[NSApplication activateIgnoringOtherApps:]"); });
  Replace(NSApplication.class, NSSelectorFromString(@"activate"),
          ^(id) { Refused("-[NSApplication activate]"); });
  Replace(NSApplication.class, NSSelectorFromString(@"yieldActivationToApplication:"),
          ^(id, id) { Refused("-[NSApplication yieldActivationToApplication:]"); });
  Replace(NSRunningApplication.class, @selector(activateWithOptions:),
          ^BOOL(id, NSApplicationActivationOptions) { Refused("-[NSRunningApplication activateWithOptions:]"); return NO; });
  Replace(NSRunningApplication.class, NSSelectorFromString(@"activateFromApplication:options:"),
          ^BOOL(id, id, NSApplicationActivationOptions) { Refused("-[NSRunningApplication activateFromApplication:options:]"); return NO; });
}
