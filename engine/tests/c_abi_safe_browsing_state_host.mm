// What of Safe Browsing a bridge tab holds (safe_browsing_tab_state, ABI 1.76, engine patch
// tab/108): the check of tab/079's adapter at Chromium 159, where the tab observer (the owner
// of client-side phishing detection) and the triggers moved from WebContentsUserData to
// TabFeatures and take a tabs::TabInterface. A bridge tab has no browser window, so the bridge
// gives it one (BrowserlessTab) and Safe Browsing's own lookups find it through
// tabs::BrowserlessTabLookup. The engine reads each helper through the lookup Chromium's own
// code uses: true here means that code finds it.
//
// Two tabs: one in the default profile and one in a private profile. Each must have the
// navigation observer, the async check tracker, the password reuse client, the tab observer and
// the trigger creator; the default profile's tab observer must have made its client-side
// detection host; and neither may be a Chromium tab (TabInterface::MaybeGetFromContents stays
// null for bridge tabs).
// The suspicious site trigger is reported and not required: Chromium starts it only for a
// profile that may send reports.
//
// The tabs load a loopback page and are never attached to a window: nothing appears on screen.
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>

static uint64_t default_profile, private_profile;
static uint64_t tabs[2];
static bool stopped;
static int closed;
static std::string url;

static NSDictionary* State(uint64_t tab) {
  char* json = nullptr;
  assert(ReArcTabCopySafeBrowsingState(tab, &json) == REARC_OK && json);
  fprintf(stderr, "SAFE_BROWSING_STATE tab %llu: %s\n", tab, json);
  NSData* data = [NSData dataWithBytes:json length:strlen(json)];
  ReArcBufferFree(json);
  NSDictionary* state = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  assert([state isKindOfClass:NSDictionary.class] && state.count == 9);
  return state;
}

static void Check(uint64_t tab, bool client_side_detection) {
  NSDictionary* state = State(tab);
  for (NSString* key in @[@"compiled", @"navigation_observer", @"async_check_tracker", @"password_reuse_client",
                          @"tab_observer", @"trigger_creator"]) {
    assert([state[key] isEqual:@YES]);
  }
  // Client-side phishing detection: the tab observer made its host.
  assert([state[@"client_side_detection_host"] isEqual:@(client_side_detection)]);
  // Not a Chromium tab: nothing else in Chromium takes a bridge tab for one with a window.
  assert([state[@"chromium_tab"] isEqual:@NO]);
  assert([state[@"suspicious_site_trigger"] isKindOfClass:NSNumber.class]);
}

static void shutdown_done(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  stopped = true;
  puts("SAFE_BROWSING_STATE bridge tabs hold Safe Browsing's helpers, client-side detection among them, and are no Chromium tabs PASS");
}

static void tab_closed(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  if (++closed == 2) {
    // A closed tab has no state.
    char* json = (char*)"untouched";
    assert(ReArcTabCopySafeBrowsingState(tabs[0], &json) == REARC_TAB_NOT_FOUND && json == nullptr);
    assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == REARC_OK);
  }
}

static void private_opened(void*, ReArcStatus status, uint64_t id, bool off_the_record) {
  assert(status == REARC_OK && off_the_record && id && id != default_profile);
  private_profile = id;
  assert(ReArcTabCreate(id, 1, url.c_str(), &tabs[1]) == REARC_OK && tabs[1]);
  // The helpers are attached when the tab is made, before its first navigation.
  Check(tabs[0], true);
  // A private profile has Safe Browsing's helpers too. Whether it has a client-side detection
  // service is Chromium's own rule; the tab observer exists either way.
  NSDictionary* state = State(tabs[1]);
  for (NSString* key in @[@"navigation_observer", @"async_check_tracker", @"password_reuse_client", @"tab_observer", @"trigger_creator"]) {
    assert([state[key] isEqual:@YES]);
  }
  assert([state[@"chromium_tab"] isEqual:@NO]);
  for (uint64_t tab : tabs) {
    assert(ReArcTabClose(tab, true, tab_closed, nullptr) == REARC_OK);
  }
}

static void ready(void*, uint64_t profile) {
  default_profile = profile;
  assert(ReArcEngineABIMinorVersion() >= 76 && ReArcEngineHasFeature("safe_browsing_tab_state"));
  assert(ReArcEngineHasFeature("safe_browsing_tab_helpers"));
  // Arguments.
  char* json = (char*)"untouched";
  assert(ReArcTabCopySafeBrowsingState(0, &json) == REARC_TAB_NOT_FOUND && json == nullptr);
  assert(ReArcTabCopySafeBrowsingState(123456, &json) == REARC_TAB_NOT_FOUND && json == nullptr);
  assert(ReArcTabCreate(profile, 1, url.c_str(), &tabs[0]) == REARC_OK && tabs[0]);
  assert(ReArcTabCopySafeBrowsingState(tabs[0], nullptr) == REARC_INVALID_ARGUMENT);
  assert(ReArcProfileCreateOffTheRecord(profile, private_opened, nullptr) == REARC_OK);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    url = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT")) + "/test";
    ReArcCallbacks callbacks{ready, nullptr, nullptr, nullptr};
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    int result = ReArcEngineRun(argc, argv);
    assert(result == 0 && stopped);
    return result;
  }
}
