// A Darni tab whose page fails its name lookup starts no DNS probe (security
// EG-03, 2026-12-13), at the engine boundary and off screen.
//
// In Chrome, a tab that lands on a "this site can't be reached" page for a
// name error runs Chromium's DNS probe: it asks the system resolver and
// Google's public one (8.8.8.8, 8.8.4.4) for google.com, on port 53, outside
// the resolver rules, to say whether the network or the name is at fault. It
// starts from NetErrorTabHelper, which Chrome attaches to a tab through
// TabFeatures. A bridge tab has no TabFeatures (BrowserlessTab::GetTabFeatures
// is null) and the bridge's helper list has no NetErrorTabHelper. This shows
// it: the engine starts with the feature lists a shipped Darni passes, and a
// tab in a window nobody sees
//   1. loads a loopback page, so the tab is an ordinary one with a page;
//   2. goes to a name the resolver rules refuse: the load fails with
//      ERR_NAME_NOT_RESOLVED (the runner reads that in the net log) and the
//      error page is committed, the case that started the probe in headless
//      Chromium;
//   3. is reloaded, which fails the same way (a second error page);
//   4. a second tab is opened on another refused name (a tab that never had
//      a page).
// After each error page the host waits five seconds, far longer than the
// probe takes to start (Chrome starts it as the error page commits). The
// runner then reads the net log: the refused loads are there, and there is
// no lookup or DNS query for google.com, no DNS query of any kind, no socket
// to port 53 and none to Google's resolvers (run_c_abi.py
// check_no_dns_probe).
//
// Nothing appears on screen and no input is sent: the window is ordered in
// off every screen, transparent and deaf to the mouse, and the process is a
// UI element.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>

// ERR_NAME_NOT_RESOLVED, net/base/net_error_list.h.
static const int kNameNotResolved = -105;
// Names under .test never exist (RFC 6761); the resolver rules refuse them
// before anything is asked.
static const char kRefusedHost[] = "darni-no-such-host.test";
static const char kRefusedFirst[] = "http://eg03-first.darni-no-such-host.test/";
static const char kRefusedSecond[] = "http://eg03-second.darni-no-such-host.test/";

static NSWindow* window;
static uint64_t profile_id, tab, second_tab;
static ReArcAttachment lease{}, second_lease{};
static std::string port;
static int step, error_pages;
static bool stopped;

static void after(int ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

static void finish() {
  printf("NO_DNS_PROBE %d error page(s) committed\n", error_pages);
  // Three loads failed; each committed its error page.
  assert(error_pages == 3);
  assert(ReArcEngineShutdown(
             true,
             [](void*, ReArcStatus status, bool cancelled) {
               assert(status == REARC_OK && !cancelled);
               ReArcViewRelease(lease.native_view);
               ReArcViewRelease(second_lease.native_view);
               stopped = true;
               puts("NO_DNS_PROBE PASS");
             },
             nullptr) == REARC_OK);
}

static void attach(uint64_t tab_id, ReArcAttachment* out) {
  assert(ReArcViewAttach(tab_id, 1, 400, 300, 1, out) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)out->native_view];
  assert(ReArcViewSetVisible(tab_id, out->attachment_id, true) == REARC_OK);
}

// After an error page: wait, then the next step.
static void next_step() {
  after(5000, ^{
    ++step;
    if (step == 2) {
      puts("NO_DNS_PROBE step 3: reload of the failed page");
      assert(ReArcTabReload(tab, false) == REARC_OK);
    } else if (step == 3) {
      puts("NO_DNS_PROBE step 4: a new tab on another refused name");
      assert(ReArcTabCreate(profile_id, 1, kRefusedSecond, &second_tab) ==
             REARC_OK);
      attach(second_tab, &second_lease);
    } else {
      finish();
    }
  });
}

static void tab_event(void*, const ReArcTabEvent* event) {
  if (event->tab_id != tab && event->tab_id != second_tab) {
    return;
  }
  assert(!event->is_crashed);
  if (event->kind == 4 && event->is_main_frame) {
    // The bridge's own report of the failed load (it follows the error page).
    printf("NO_DNS_PROBE failed event error=%d %s\n", event->error_code,
           event->url ? event->url : "-");
  }
  if (event->kind == 3 && event->is_main_frame && !event->is_same_document) {
    printf("NO_DNS_PROBE committed%s error=%d %s\n",
           event->is_error_page ? " (error page)" : "", event->error_code,
           event->url ? event->url : "-");
    if (event->is_error_page) {
      // Only the refused names fail, and one error page for each load.
      assert(step >= 1 && event->url && strstr(event->url, kRefusedHost));
      assert(event->error_code == 0 || event->error_code == kNameNotResolved);
      assert(error_pages == step - 1);
      ++error_pages;
      next_step();
    }
  }
  if (event->tab_id == tab && step == 0 && event->kind == 1 &&
      (event->changes & 2) && event->title &&
      !strcmp(event->title, "ReArc visit A")) {
    step = 1;
    puts("NO_DNS_PROBE step 1: a loopback page loaded; step 2: a name the "
         "resolver rules refuse");
    after(500, ^{
      assert(ReArcTabNavigate(tab, kRefusedFirst, 0) == REARC_OK);
    });
  }
}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s abi 1.%u\n", ReArcEngineBridgeVersion(),
         ReArcEngineABIMinorVersion());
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
  const std::string url = "http://127.0.0.1:" + port + "/visit-a";
  assert(ReArcTabCreate(profile, 1, url.c_str(), &tab) == REARC_OK);
  attach(tab, &lease);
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
    // A release engine drops --host-resolver-rules without this (ABI 1.56).
    // Without the rules the refused names would be asked of the real
    // resolver; the runner stops a launch that dropped them.
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    const int code = ReArcEngineRun(argc, argv);
    assert(code == 0 && stopped);
    return code;
  }
}
