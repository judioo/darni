// The person's Sleep (tab/106, feature "tab_freeze_now", ABI 1.74), at the
// engine boundary, at the release times.
//
// The runner shortens no protection time (unlike c_abi_freeze_host.mm), so
// Chromium waits its five minutes after a tab was last visible or heard, as
// in a release. The host checks that it was started that way.
//
// What is checked, in order:
//   refusals: an unknown tab, a tab on screen, as Freeze's;
//   the person's Sleep: a tab hidden this moment is frozen within seconds by
//     FreezeNow, and is silent while frozen;
//   the automatic sleep: a tab hidden this moment and asked with Freeze is
//     still running fifteen seconds on (Chromium's five minutes); FreezeNow
//     on it makes the request the person's, and it is frozen within seconds;
//   showing the tab ends the person's request: the page runs, and a Freeze
//     once it is hidden again waits again (still running fifteen seconds on);
//     FreezeNow then freezes it again;
//   Chromium's other reasons stay: a tab hidden this moment that holds a Web
//     Lock is not frozen by FreezeNow while it holds it, and is frozen within
//     seconds once its page lets the lock go; a tab heard a moment ago is
//     refused while heard, and once silent is not frozen by FreezeNow
//     (recently audible: five minutes).
//
// Nothing appears on screen and no input is sent: the window is ordered in
// off every screen, transparent and deaf to the mouse, and the process is a
// UI element (as c_abi_freeze_host.mm). The runner passes
// --disable-audio-output: the sound goes to a fake output stream and no
// device, and Chromium still measures it (with --mute-audio the samples are
// zeroes, the page is never audible to Chromium, and "recently audible" could
// not be checked).
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <map>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>

typedef void (^Reply)(NSDictionary* value);

static NSWindow* window;
static uint64_t front, now_tab, later, locker, loud;
static ReArcAttachment front_lease{}, now_lease{}, later_lease{},
    locker_lease{};
static std::string base;
static std::map<uint64_t, int> beats;  // title changes of a running page
static int loaded;
static bool started, stopped;

// "Within seconds": the longest a person's Sleep may take to freeze a page.
static const int kWithinSecondsMs = 10000;
// What the automatic sleep must still be waiting after (far below the five
// minutes, far above kWithinSecondsMs).
static const int kStillRunningMs = 15000;

static void after(int ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

// The value of a page expression. It ends a freeze request: only where that
// is meant (never while a request is under test).
static void eval(uint64_t tab, const char* source, Reply reply) {
  ReArcStatus status = ReArcTabEvaluateScript2(
      tab, source, 1 /* the page's own world */, nullptr, 30000,
      [](void* context, const ReArcScriptResult* result) {
        Reply reply = (__bridge_transfer Reply)context;
        if (result->status != REARC_OK || !result->json) {
          printf("EVAL failed status=%d error=%s\n", result->status,
                 result->error_json ? result->error_json : "(null)");
          assert(false);
        }
        NSData* data = [NSData dataWithBytes:result->json
                                      length:strlen(result->json)];
        id value = [NSJSONSerialization
            JSONObjectWithData:data
                       options:NSJSONReadingFragmentsAllowed
                         error:nil];
        reply([value isKindOfClass:[NSDictionary class]]
                  ? value
                  : @{@"value" : value ?: [NSNull null]});
      },
      (__bridge_retained void*)[reply copy]);
  if (status != REARC_OK) {
    printf("EVAL refused status=%d source=%s\n", status, source);
  }
  assert(status == REARC_OK);
}

static bool requested(uint64_t tab) {
  bool asked = true, frozen = true;
  assert(ReArcTabGetFreezeState(tab, &asked, &frozen) == REARC_OK);
  return asked;
}

static bool frozen(uint64_t tab) {
  bool asked = true, is_frozen = true;
  assert(ReArcTabGetFreezeState(tab, &asked, &is_frozen) == REARC_OK);
  return is_frozen;
}

static double ms_since(NSDate* date) {
  return -date.timeIntervalSinceNow * 1000;
}

// Waits until the page's renderer reports the lifecycle state, at most ms.
static void when_frozen(uint64_t tab, bool want, int ms, const char* what,
                        dispatch_block_t then) {
  if (frozen(tab) == want) {
    return then();
  }
  if (ms <= 0) {
    printf("FAILED %s: the page is %s after the wait\n", what,
           want ? "not frozen" : "still frozen");
    assert(false);
  }
  after(100, ^{
    when_frozen(tab, want, ms - 100, what, then);
  });
}

// For ms, the request stays held and the page is never reported frozen; its
// timer ticks meanwhile (the host hears its title change).
static void stays_running(uint64_t tab, int ms, const char* what,
                          dispatch_block_t then) {
  const int heard = beats[tab];
  NSDate* since = [NSDate date];
  __block dispatch_block_t look;
  dispatch_block_t check = ^{
    if (frozen(tab) || !requested(tab)) {
      printf("FAILED %s: frozen=%d requested=%d after %.0f ms\n", what,
             frozen(tab), requested(tab), ms_since(since));
      assert(false);
    }
    if (ms_since(since) < ms) {
      return after(200, look);
    }
    printf("%s: requested and running for %.0f ms, %d tick(s) heard\n", what,
           ms_since(since), beats[tab] - heard);
    assert(beats[tab] > heard);
    look = nil;
    then();
  };
  look = check;
  check();
}

// Waits until the host has heard more than `heard` ticks of the page.
static void when_ticking(uint64_t tab, int heard, int ms, const char* what,
                         dispatch_block_t then) {
  if (beats[tab] > heard) {
    return then();
  }
  if (ms <= 0) {
    printf("FAILED %s: no tick of the page's timer\n", what);
    assert(false);
  }
  after(100, ^{
    when_ticking(tab, heard, ms - 100, what, then);
  });
}

static void attach(uint64_t tab, ReArcAttachment* lease) {
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease->native_view];
  assert(ReArcViewSetVisible(tab, lease->attachment_id, true) == REARC_OK);
}

static void detach(uint64_t tab, ReArcAttachment* lease) {
  assert(ReArcViewSetVisible(tab, lease->attachment_id, false) == REARC_OK);
  [(__bridge NSView*)lease->native_view removeFromSuperview];
  assert(ReArcViewDetach(tab, lease->attachment_id) == REARC_OK);
  ReArcViewRelease(lease->native_view);
  *lease = {};
}

static void finish() {
  assert(ReArcEngineShutdown(
             true,
             [](void*, ReArcStatus status, bool cancelled) {
               assert(status == REARC_OK && !cancelled);
               stopped = true;
               puts("FREEZE NOW at the release times: the person's Sleep "
                    "freezes a tab hidden this moment within seconds, the "
                    "automatic one waits, showing the tab ends the skip, a "
                    "lock and recent sound still keep a page running PASS");
             },
             nullptr) == REARC_OK);
}

// --- 6. Heard a moment ago --------------------------------------------------

static void poll_loud(int tries, int refusals) {
  const ReArcStatus status = ReArcTabFreezeNow(loud);
  if (status == REARC_INVALID_STATE) {
    // Heard: the bridge refuses the person's Sleep as the automatic one.
    assert(!requested(loud) && !frozen(loud));
    assert(tries > 0);
    after(300, ^{
      poll_loud(tries - 1, refusals + 1);
    });
    return;
  }
  assert(status == REARC_OK);
  if (!refusals) {
    // Not heard yet: take the request back and look again.
    assert(ReArcTabUnfreeze(loud) == REARC_OK);
    assert(tries > 0);
    after(300, ^{
      poll_loud(tries - 1, 0);
    });
    return;
  }
  printf("LOUD refused %d time(s) while heard, then FreezeNow -> 0\n",
         refusals);
  // Silent now, heard a moment ago: Chromium's kRecentlyAudible holds.
  stays_running(loud, 8000, "LOUD after its sound", ^{
    assert(ReArcTabUnfreeze(loud) == REARC_OK && !requested(loud));
    finish();
  });
}

static void heard() {
  eval(loud, "soundFor(3000)", ^(NSDictionary* now) {
    printf("LOUD audio context %s\n",
           [[now[@"value"] description] UTF8String]);
    assert([now[@"value"] isEqual:@"running"]);
    poll_loud(60, 0);
  });
}

// --- 5. A Web Lock ----------------------------------------------------------

static void wait_lock_held(int tries, dispatch_block_t then) {
  eval(locker, "lockState()", ^(NSDictionary* now) {
    if ([now[@"value"] isEqual:@"held"]) {
      return then();
    }
    assert(tries > 0);
    after(100, ^{
      wait_lock_held(tries - 1, then);
    });
  });
}

static void locked() {
  eval(locker, "lock(8000)", ^(NSDictionary*) {
    NSDate* locked_at = [NSDate date];
    wait_lock_held(50, ^{
      // Chromium hears of the lock from the renderer: give it a moment.
      after(500, ^{
        detach(locker, &locker_lease);
        assert(ReArcTabFreezeNow(locker) == REARC_OK && requested(locker));
        stays_running(locker, 5000, "LOCKER holding its lock", ^{
          // The page lets the lock go 8 s after it took it.
          when_frozen(locker, true, 8000 + kWithinSecondsMs, "locker", ^{
            printf("LOCKER frozen %.0f ms after it took the lock\n",
                   ms_since(locked_at));
            assert(ms_since(locked_at) >= 8000);
            assert(ReArcTabUnfreeze(locker) == REARC_OK);
            heard();
          });
        });
      });
    });
  });
}

// --- 4. Showing the tab ends the person's request ---------------------------

static void show_ends_it() {
  assert(frozen(now_tab) && requested(now_tab));
  const int heard = beats[now_tab];
  attach(now_tab, &now_lease);
  // Shown: the request is gone at once, and the page runs.
  assert(!requested(now_tab));
  assert(ReArcTabFreezeNow(now_tab) == REARC_INVALID_STATE);
  when_frozen(now_tab, false, 20000, "now, shown", ^{
    when_ticking(now_tab, heard, 20000, "now, shown", ^{
      puts("NOW shown: the request ended, the page runs");
      detach(now_tab, &now_lease);
      // Hidden again: nothing of the person's request is left, and the
      // automatic sleep waits Chromium's five minutes again.
      assert(ReArcTabFreeze(now_tab) == REARC_OK && requested(now_tab));
      stays_running(now_tab, kStillRunningMs, "NOW hidden again, Freeze", ^{
        assert(ReArcTabUnfreeze(now_tab) == REARC_OK && !requested(now_tab));
        // The person's Sleep is the person's again.
        NSDate* asked = [NSDate date];
        assert(ReArcTabFreezeNow(now_tab) == REARC_OK);
        when_frozen(now_tab, true, kWithinSecondsMs, "now, asleep again", ^{
          printf("NOW asleep again in %.0f ms\n", ms_since(asked));
          assert(ReArcTabUnfreeze(now_tab) == REARC_OK);
          locked();
        });
      });
    });
  });
}

// --- 3. The automatic sleep waits; the person's request replaces it ---------

static void automatic() {
  detach(later, &later_lease);
  assert(ReArcTabFreeze(later) == REARC_OK && requested(later));
  // A second Freeze changes nothing.
  assert(ReArcTabFreeze(later) == REARC_OK && requested(later));
  stays_running(later, kStillRunningMs, "LATER hidden, Freeze", ^{
    NSDate* asked = [NSDate date];
    assert(ReArcTabFreezeNow(later) == REARC_OK && requested(later));
    when_frozen(later, true, kWithinSecondsMs, "later, made the person's", ^{
      printf("LATER Freeze made the person's: frozen in %.0f ms\n",
             ms_since(asked));
      // Freeze on the person's request leaves it the person's: still frozen.
      assert(ReArcTabFreeze(later) == REARC_OK);
      after(1500, ^{
        assert(frozen(later) && requested(later));
        assert(ReArcTabUnfreeze(later) == REARC_OK && !requested(later));
        when_frozen(later, false, 20000, "later after Unfreeze", ^{
          show_ends_it();
        });
      });
    });
  });
}

// --- 2. The person's Sleep --------------------------------------------------

static void person() {
  eval(now_tab, "mark()", ^(NSDictionary* before) {
    assert(![before[@"hidden"] boolValue]);
    detach(now_tab, &now_lease);
    NSDate* asked = [NSDate date];
    assert(ReArcTabFreezeNow(now_tab) == REARC_OK && requested(now_tab));
    assert(ReArcTabFreezeNow(now_tab) == REARC_OK && requested(now_tab));
    when_frozen(now_tab, true, kWithinSecondsMs, "now", ^{
      printf("NOW hidden this moment, FreezeNow: frozen in %.0f ms\n",
             ms_since(asked));
      const int heard = beats[now_tab];
      after(2000, ^{
        // Silent: at most the one tick that was on its way.
        printf("NOW frozen 2 s: %d tick(s)\n", beats[now_tab] - heard);
        assert(beats[now_tab] <= heard + 1 && frozen(now_tab) &&
               requested(now_tab));
        automatic();
      });
    });
  });
}

// --- 1. Refusals ------------------------------------------------------------

static void start() {
  assert(ReArcTabFreezeNow(999999) == REARC_TAB_NOT_FOUND);
  // On screen.
  assert(ReArcTabFreezeNow(front) == REARC_INVALID_STATE && !requested(front));
  person();
}

static void tab_event(void*, const ReArcTabEvent* event) {
  if (event->kind != 1 || !(event->changes & 2) || !event->title) {
    return;
  }
  if (!strncmp(event->title, "tick ", 5)) {
    ++beats[event->tab_id];
    return;
  }
  if (!strcmp(event->title, "freeze-ready") && ++loaded == 5 && !started) {
    started = true;
    after(1000, ^{
      start();
    });
  }
}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s ABI 1.%u tab_freeze=%d tab_freeze_now=%d\n",
         ReArcEngineBridgeVersion(), ReArcEngineABIMinorVersion(),
         ReArcEngineHasFeature("tab_freeze"),
         ReArcEngineHasFeature("tab_freeze_now"));
  assert(ReArcEngineABIMinorVersion() >= 74 &&
         ReArcEngineHasFeature("tab_freeze") &&
         ReArcEngineHasFeature("tab_freeze_now"));
  // Borderless: AppKit keeps a titled window on a screen.
  window = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 400, 300)
                                       styleMask:NSWindowStyleMaskBorderless
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
  window.alphaValue = 0;
  window.ignoresMouseEvents = YES;
  window.hasShadow = NO;
  window.excludedFromWindowsMenu = YES;
  window.collectionBehavior = NSWindowCollectionBehaviorStationary |
                              NSWindowCollectionBehaviorIgnoresCycle |
                              NSWindowCollectionBehaviorTransient;
  assert(ReArcWindowRegister(1, (__bridge void*)window) == REARC_OK);
  [window orderBack:nil];
  assert(window.visible && !window.keyWindow && !NSApp.active);
  printf("WINDOW frame %s on screen %d\n",
         NSStringFromRect(window.frame).UTF8String, window.screen != nil);
  const std::string url = base + "/freeze";
  assert(ReArcTabCreate(profile, 1, (url + "?front").c_str(), &front) == 0);
  assert(ReArcTabCreate(profile, 1, (url + "?now").c_str(), &now_tab) == 0);
  assert(ReArcTabCreate(profile, 1, (url + "?later").c_str(), &later) == 0);
  assert(ReArcTabCreate(profile, 1, (url + "?locker").c_str(), &locker) == 0);
  assert(ReArcTabCreate(profile, 1, (url + "?loud").c_str(), &loud) == 0);
  attach(front, &front_lease);
  attach(now_tab, &now_lease);
  attach(later, &later_lease);
  attach(locker, &locker_lease);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    setbuf(stdout, nullptr);
    // At the release times: no shortened protection time on the command line.
    for (int i = 1; i < argc; ++i) {
      assert(!strstr(argv[i], "protection_time"));
      assert(!strstr(argv[i], "FreezingPolicy"));
    }
    // No Dock tile and no menu bar, before Chromium makes the application.
    ProcessSerialNumber process = {0, kCurrentProcess};
    TransformProcessType(&process, kProcessTransformToUIElementApplication);
    base = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
    ReArcCallbacks callbacks{ready, tab_event, nullptr, nullptr};
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    // A release engine drops --host-resolver-rules without this (ABI 1.56),
    // and then does its first-run network work; the runner's audit refuses it.
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    const int code = ReArcEngineRun(argc, argv);
    assert(code == 0 && stopped);
    return code;
  }
}
