#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <vector>
// no_ipv6_probe (tab/117, security PRE-tab-117-no-ipv6-probe.md): the host loads the loopback
// fixture and a name the resolver rules map to nowhere, one after another, and shuts down; the
// runner reads the engine's log and the net log. Every host lookup starts with Chromium's IPv6
// reachability probe, a loopback address too. The host always asks for the test switches: without
// them a release engine drops the resolver rules, and Chromium fetches from Google as it starts.
static uint64_t profile, tab;
static size_t url_index;
static bool stopped;
static std::vector<std::string> urls;
static void next();
static void shutdown_done(void*, ReArcStatus s, bool c) {
  assert(s == 0 && !c);
  stopped = true;
  printf("NO_IPV6_PROBE %zu page(s) loaded, engine shut down PASS\n", urls.size());
}
static void closed(void*, ReArcStatus s, bool c) {
  assert(s == 0 && !c);
  ++url_index;
  next();
}
static void next() {
  if (url_index == urls.size()) {
    assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == 0);
    return;
  }
  assert(ReArcTabCreate(profile, 1, urls[url_index].c_str(), &tab) == 0);
}
static void event(void*, const ReArcTabEvent* e) {
  if (e->kind == 3 && e->tab_id == tab) {
    // The mapped name ends in an error page (no such host); the fixture page loads.
    fprintf(stderr, "NO_IPV6_PROBE commit %s error=%d\n", e->url, e->is_error_page);
    assert(ReArcTabClose(tab, true, closed, nullptr) == 0);
  }
}
static void ready(void*, uint64_t p) {
  profile = p;
  urls = {"http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT")) + "/test", "http://no-ipv6-probe.test/"};
  next();
}
int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
  ReArcCallbacks c{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &c, nullptr) == 0);
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int r = ReArcEngineRun(argc, argv);
  assert(r == 0 && stopped);
  return r;
}}
