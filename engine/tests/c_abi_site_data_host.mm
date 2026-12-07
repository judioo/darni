// One site's cache or cookies cleared, and the page's connection (tab/123,
// feature "site_data", ABI 1.83), at the engine boundary.
//
// Two tabs in a window nobody sees, on two sites the fixture serves: tab A on
// 127.0.0.1, tab B on localhost. Each page sets a cookie and reads
// /sd-cached twice: the fixture numbers every request it answers and says the
// answer may be kept for an hour, so the same number twice means the second
// read came from the HTTP cache, and a new number means the entry was gone.
// The steps:
//   what the engine refuses, and that a refusal clears nothing and never
//   completes (another origin, another kind, no origin, no completion, a tab
//   that does not exist, a blank tab);
//   Clear Cache for A: A's entry is gone; A's cookie, B's entry and B's
//   cookie are kept; the completion names the site and counts nothing;
//   Clear Cookies for A: A's cookie is gone, and so is the partitioned
//   (CHIPS) cookie localhost's frame keeps under A's site (security C1);
//   localhost's partitioned cookie under B's site, B's own cookie and A's
//   cache entry are kept; the completion counts exactly those two; a second
//   one counts none;
//   the connection of a page over http (no certificate), of a blank tab, and
//   what the call refuses;
//   every accepted call completed exactly once.
//
// Nothing appears on screen and no input is sent: the window is ordered in
// off every screen, transparent and deaf to the mouse, and the process is a
// UI element (no Dock tile, no menu bar, never activated).
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>

typedef void (^Reply)(NSDictionary* value);
typedef void (^Cleared)(ReArcStatus status, uint32_t kind, NSString* site,
                        uint32_t removed);

static NSWindow* window;
static uint64_t profile_id, tab_a, tab_b, blank;
static ReArcAttachment lease_a{}, lease_b{};
static std::string port;
static NSString* waiting_title;
static dispatch_block_t waiting_block;
static bool stopped;
static int loads, accepted, completed;

static void after(int ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

static void eval(uint64_t tab_id, const char* source, Reply reply) {
  ReArcStatus status = ReArcTabEvaluateScript2(
      tab_id, source, 1 /* the page's own world */, nullptr, 10000,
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
        assert([value isKindOfClass:[NSDictionary class]]);
        reply(value);
      },
      (__bridge_retained void*)[reply copy]);
  assert(status == REARC_OK);
}

// What a page holds of its site: its cookie, and the number /sd-cached gives
// it now (from the cache, or a new one).
static void state(uint64_t tab_id, Reply reply) {
  eval(tab_id, "state()", reply);
}

// Waits until the page's localhost frame has said what it sees of its
// cookies, and that it sees the partitioned cookie (or not).
static void frame_chips(uint64_t tab_id, bool want, const char* step,
                        dispatch_block_t then, int tries = 0) {
  eval(tab_id, "chipsState()", ^(NSDictionary* chips) {
    if ([chips[@"ready"] boolValue] && [chips[@"chips"] boolValue] == want) {
      return then();
    }
    if (tries >= 50) {
      printf("FAILED %s: the frame's partitioned cookie is %s (ready=%d)\n", step,
             [chips[@"chips"] boolValue] ? "there" : "not there",
             [chips[@"ready"] boolValue]);
      assert(false);
    }
    after(200, ^{
      frame_chips(tab_id, want, step, then, tries + 1);
    });
  });
}

static void tell_frame(uint64_t tab_id, const char* what, bool want,
                       const char* step, dispatch_block_t then) {
  const std::string script = std::string("tellFrame('") + what + "')";
  eval(tab_id, script.c_str(), ^(NSDictionary*) {
    frame_chips(tab_id, want, step, then);
  });
}

static void load(uint64_t tab_id, const char* host, dispatch_block_t then) {
  waiting_title = [NSString stringWithFormat:@"sd-ready-%d", ++loads];
  waiting_block = [then copy];
  const std::string url = std::string("http://") + host + ":" + port +
                          "/sd-page?" + std::to_string(loads);
  assert(ReArcTabNavigate(tab_id, url.c_str(), 0) == REARC_OK);
}

static void tab_event(void*, const ReArcTabEvent* event) {
  if (event->kind != 1 || !(event->changes & 2) || !event->title ||
      !waiting_title || strcmp(event->title, waiting_title.UTF8String)) {
    return;
  }
  dispatch_block_t block = waiting_block;
  waiting_title = nil;
  waiting_block = nil;
  block();
}

static std::string origin_of(const char* host) {
  return std::string("http://") + host + ":" + port;
}

// Calls ReArcTabClearSiteData and expects REARC_OK; the completion must come
// once, deferred (not inside the call).
static void clear(uint64_t tab_id, const char* host, uint32_t kind,
                  Cleared then) {
  __block bool returned = false;
  Cleared checked = ^(ReArcStatus status, uint32_t got, NSString* site,
                      uint32_t removed) {
    assert(returned);  // deferred: never inside the call
    ++completed;
    then(status, got, site, removed);
  };
  const std::string origin = origin_of(host);
  ReArcStatus status = ReArcTabClearSiteData(
      tab_id, origin.c_str(), kind,
      [](void* context, ReArcStatus status, uint64_t, uint32_t kind,
         const char* site, uint32_t removed) {
        Cleared reply = (__bridge_transfer Cleared)context;
        reply(status, kind, site ? @(site) : @"", removed);
      },
      (__bridge_retained void*)[checked copy]);
  returned = true;
  assert(status == REARC_OK);
  ++accepted;
}

static void never_completes(void*, ReArcStatus, uint64_t, uint32_t,
                            const char*, uint32_t) {
  puts("FAILED a refused clear completed");
  assert(false);
}

static void finish() {
  // Every accepted call completed exactly once; no refused one did.
  after(1000, ^{
    printf("SITE DATA %d call(s) accepted, %d completed\n", accepted,
           completed);
    assert(accepted == completed && accepted == 3);
    assert(ReArcEngineShutdown(
               true,
               [](void*, ReArcStatus status, bool cancelled) {
                 assert(status == REARC_OK && !cancelled);
                 stopped = true;
                 puts("SITE DATA each clear takes one thing of one site, "
                      "refusals clear nothing, the connection is the page's "
                      "PASS");
               },
               nullptr) == REARC_OK);
  });
}

static void connection() {
  char* json = nullptr;
  assert(ReArcTabGetConnectionInfo(tab_a, &json) == REARC_OK && json);
  NSDictionary* info = [NSJSONSerialization
      JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)]
                 options:0
                   error:nil];
  ReArcBufferFree(json);
  printf("CONNECTION tab A %s\n", [info description].UTF8String);
  assert([info[@"origin"] isEqual:@(origin_of("127.0.0.1").c_str())]);
  assert([info[@"certificates"] isKindOfClass:[NSArray class]] &&
         [info[@"certificates"] count] == 0);
  assert(info[@"protocol"] == nil);
  assert([info[@"certificate_error"] isEqual:@NO]);
  json = nullptr;
  assert(ReArcTabGetConnectionInfo(blank, &json) == REARC_OK && json);
  assert(strcmp(json, "{\"origin\":\"\"}") == 0);
  ReArcBufferFree(json);
  assert(ReArcTabGetConnectionInfo(tab_a, nullptr) == REARC_INVALID_ARGUMENT);
  json = reinterpret_cast<char*>(1);
  assert(ReArcTabGetConnectionInfo(tab_a + 1000, &json) ==
             REARC_TAB_NOT_FOUND &&
         json == nullptr);
  puts("SITE DATA the connection of a page over http has no certificate; a "
       "blank tab has no origin; refusals PASS");
  finish();
}

static void clear_cookies(NSString* a_serial, NSString* b_serial) {
  clear(tab_a, "127.0.0.1", REARC_SITE_DATA_COOKIES,
        ^(ReArcStatus status, uint32_t kind, NSString* site, uint32_t removed) {
          printf("CLEARED cookies status=%d kind=%u site=%s removed=%u\n",
                 status, kind, site.UTF8String, removed);
          // Exactly two: A's own "sd", and localhost's partitioned "chips"
          // under A's site.
          assert(status == REARC_OK && kind == REARC_SITE_DATA_COOKIES &&
                 [site isEqual:@"127.0.0.1"] && removed == 2);
          // A fresh document reads the cookie store again.
          load(tab_a, "127.0.0.1", ^{
            frame_chips(tab_a, false, "Clear Cookies, A's frame", ^{
            state(tab_a, ^(NSDictionary* a) {
              assert(![a[@"cookie"] boolValue]);
              assert([a[@"serial"] isEqual:a_serial]);
              state(tab_b, ^(NSDictionary* b) {
                assert([b[@"cookie"] boolValue] &&
                       [b[@"serial"] isEqual:b_serial]);
                tell_frame(tab_b, "read", true, "Clear Cookies, B's frame", ^{
                puts("SITE DATA Clear Cookies: the site's cookie and the third "
                     "party's partitioned cookie under it are gone (2 counted); "
                     "the same third party's partitioned cookie under the other "
                     "site, the other site's cookie and the cache entry are "
                     "kept PASS");
                clear(tab_a, "127.0.0.1", REARC_SITE_DATA_COOKIES,
                      ^(ReArcStatus status, uint32_t, NSString*,
                        uint32_t removed) {
                        assert(status == REARC_OK && removed == 0);
                        puts("SITE DATA a second Clear Cookies counts none "
                             "PASS");
                        connection();
                      });
                });
              });
            });
            });
          });
        });
}

static void clear_cache(NSString* a_serial, NSString* b_serial) {
  clear(tab_a, "127.0.0.1", REARC_SITE_DATA_CACHE,
        ^(ReArcStatus status, uint32_t kind, NSString* site, uint32_t removed) {
          printf("CLEARED cache status=%d kind=%u site=%s removed=%u\n",
                 status, kind, site.UTF8String, removed);
          assert(status == REARC_OK && kind == REARC_SITE_DATA_CACHE &&
                 [site isEqual:@"127.0.0.1"] && removed == 0);
          state(tab_a, ^(NSDictionary* a) {
            NSString* fresh = a[@"serial"];
            assert([fresh hasPrefix:@"serial-"] && ![fresh isEqual:a_serial]);
            assert([a[@"cookie"] boolValue]);
            state(tab_b, ^(NSDictionary* b) {
              assert([b[@"cookie"] boolValue] &&
                     [b[@"serial"] isEqual:b_serial]);
              puts("SITE DATA Clear Cache: the site's entry is gone; its "
                   "cookie and the other site's entry and cookie are kept "
                   "PASS");
              clear_cookies(fresh, b_serial);
            });
          });
        });
}

static void refusals(NSString* a_serial, NSString* b_serial) {
  const std::string a = origin_of("127.0.0.1"), b = origin_of("localhost");
  // Another origin than the page's: nothing cleared, no completion.
  assert(ReArcTabClearSiteData(tab_a, b.c_str(), REARC_SITE_DATA_COOKIES,
                               never_completes, nullptr) ==
         REARC_INVALID_STATE);
  assert(ReArcTabClearSiteData(tab_a, (a + "/").c_str(), REARC_SITE_DATA_CACHE,
                               never_completes, nullptr) ==
         REARC_INVALID_STATE);
  assert(ReArcTabClearSiteData(tab_a, a.c_str(), 0, never_completes,
                               nullptr) == REARC_INVALID_ARGUMENT);
  assert(ReArcTabClearSiteData(tab_a, a.c_str(), 3, never_completes,
                               nullptr) == REARC_INVALID_ARGUMENT);
  assert(ReArcTabClearSiteData(tab_a, nullptr, REARC_SITE_DATA_CACHE,
                               never_completes,
                               nullptr) == REARC_INVALID_ARGUMENT);
  assert(ReArcTabClearSiteData(tab_a, a.c_str(), REARC_SITE_DATA_CACHE,
                               nullptr, nullptr) == REARC_INVALID_ARGUMENT);
  assert(ReArcTabClearSiteData(tab_a + 1000, a.c_str(), REARC_SITE_DATA_CACHE,
                               never_completes,
                               nullptr) == REARC_TAB_NOT_FOUND);
  assert(ReArcTabClearSiteData(blank, "", REARC_SITE_DATA_COOKIES,
                               never_completes,
                               nullptr) == REARC_UNSUPPORTED);
  after(500, ^{
    state(tab_a, ^(NSDictionary* after_a) {
      assert([after_a[@"cookie"] boolValue] &&
             [after_a[@"serial"] isEqual:a_serial]);
      puts("SITE DATA refusals clear nothing and never complete PASS");
      clear_cache(a_serial, b_serial);
    });
  });
}

// The pages set no cookie on load (a reload after Clear Cookies would set it
// again): each tab sets its own here, once.
static void start() {
  eval(tab_a, "setCookie()", ^(NSDictionary*) {
  eval(tab_b, "setCookie()", ^(NSDictionary*) {
  // localhost's frame sets its partitioned cookie on each page: under
  // 127.0.0.1 as top-level site in A, under localhost in B.
  tell_frame(tab_a, "set", true, "set, A's frame", ^{
  tell_frame(tab_b, "set", true, "set, B's frame", ^{
  state(tab_a, ^(NSDictionary* a) {
    state(tab_b, ^(NSDictionary* b) {
      printf("START A cookie=%d serial=%s B cookie=%d serial=%s\n",
             [a[@"cookie"] boolValue], [a[@"serial"] UTF8String],
             [b[@"cookie"] boolValue], [b[@"serial"] UTF8String]);
      // The fixture's answer is kept: a second read is the same number.
      assert([a[@"cookie"] boolValue] && [b[@"cookie"] boolValue]);
      assert([a[@"serial"] isEqual:a[@"again"]] &&
             [b[@"serial"] isEqual:b[@"again"]]);
      assert(![a[@"serial"] isEqual:b[@"serial"]]);
      refusals(a[@"serial"], b[@"serial"]);
    });
  });
  });
  });
  });
  });
}

static void attach(uint64_t tab_id, ReArcAttachment* lease) {
  assert(ReArcViewAttach(tab_id, 1, 400, 300, 1, lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease->native_view];
  assert(ReArcViewSetVisible(tab_id, lease->attachment_id, true) == REARC_OK);
}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s abi 1.%u site_data=%d\n",
         ReArcEngineBridgeVersion(), ReArcEngineABIMinorVersion(),
         ReArcEngineHasFeature("site_data"));
  assert(ReArcEngineABIMinorVersion() >= 83 &&
         ReArcEngineHasFeature("site_data"));
  profile_id = profile;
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
  assert(ReArcTabCreate(profile, 1, nullptr, &tab_a) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, nullptr, &tab_b) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, nullptr, &blank) == REARC_OK);
  attach(tab_a, &lease_a);
  attach(tab_b, &lease_b);
  load(tab_a, "127.0.0.1", ^{
    load(tab_b, "localhost", ^{
      start();
    });
  });
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    setbuf(stdout, nullptr);
    // No Dock tile and no menu bar, before Chromium makes the application.
    ProcessSerialNumber process = {0, kCurrentProcess};
    TransformProcessType(&process, kProcessTransformToUIElementApplication);
    port = getenv("REARC_TEST_PORT");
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
