#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <unistd.h>
#include <functional>
#include <map>
#include <string>

// What an agent extension (Claude in Chrome and its kind) can do with the
// windows Darni reports (agent integration step 1; docs/AGENT-INTEGRATION.md).
// run_c_abi.py loads the local unpacked "agent" probe with --load-extension.
//
// The host reports windows as the shell does (ChromiumExtensionHost):
//   window 1  the space on screen: the clicked tab, attached and visible;
//   window 2  another space: one tab with no view (a space not on screen);
//   window 3  the window the extension asks for with windows.create. The shell
//             makes it a Little Darni window or, with the extension's Open New
//             Windows as Tabs on, an extension window inside the space on
//             screen (ExtensionSpaceWindows). To the engine both are a new
//             logical window holding only the new tab, so one run covers both.
//             tabs.create({windowId: 3}) is answered in window 3, as the shell
//             does for an extension window (a Little Darni window declines it).
//
// A click on the probe's action runs each call once and writes what it gave
// into the clicked tab. Asserted (a regression here breaks Claude in Chrome):
// windows.create gives a window whose only tab, tabs[0], is the new one;
// tabs.create into that window; tabs.group, tabGroups.update and query,
// tabs.ungroup; chrome.debugger attach, Runtime.evaluate, Page.captureScreenshot
// and detach on the new tab, shown as the shell shows it. Printed only (the
// compatibility table the report keeps): sidePanel.open and its options,
// which events can be listened to, windows.getCurrent/getLastFocused,
// windows.update({focused}), windows.remove, tabs.captureVisibleTab, and the
// debugger on the tab of the space not on screen.
//
// Nothing is shown: a borderless window far off every screen, transparent,
// ordered behind, in a process with no Dock tile or menu bar (as the
// display_capture host). On a release engine REARC_AGENT_SKIP_SHUTDOWN=1
// leaves after the checks without ReArcEngineShutdown: with --load-extension
// it ends in Chromium's teardown watchdog (c_abi_otr_actions_host.mm on
// t3/private-window-size-extensions).

static uint64_t profile, tab, hidden_tab, otr_profile, otr_tab;
static NSWindow* window;
static ReArcAttachment lease{};
static std::string base, agent_id;
static bool stopped;
static std::map<uint64_t, bool> loaded;
static std::map<uint32_t, int> routes;
static const int kSpace = 1, kOtherSpace = 2, kAgentWindow = 3;
static int focused_window = kSpace;
static uint64_t agent_window_tab;
static ReArcAttachment agent_lease{};
// The extension's own IDs for the new window's tab, read when the host answered (the probe closes it before the end).
static ReArcExtensionTabState agent_state{};
static int side_panel_open_requests;

// As the shell: a side panel request is said to the host, which shows the panel (here: counts it).
static void side_panel(void*, const ReArcSidePanelEvent* e) {
  printf("AGENT side panel request kind=%u tab=%llu window=%d\n", e->kind, e->tab_id, e->window_id);
  if (e->kind == 0) ++side_panel_open_requests;
}

static void later(double seconds, std::function<void()> f) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ f(); });
}
static void after(std::function<bool()> condition, std::function<void()> then, int tries = 200) {
  if (condition()) { then(); return; }
  assert(tries > 0);
  later(0.1, [condition, then, tries] { after(condition, then, tries - 1); });
}
static std::function<void(std::string)> eval_done;
static void evaluate(uint64_t id, const char* source, std::function<void(std::string)> done) {
  eval_done = std::move(done);
  assert(ReArcTabEvaluateScript(id, source, 1, nullptr, 20000, [](void*, ReArcStatus s, uint64_t, uint64_t, const char* json, const char* error) {
    if (s) printf("AGENT eval status=%d %s\n", s, error ? error : "");
    assert(s == REARC_OK);
    auto done = std::move(eval_done);
    done(json);
  }, nullptr) == REARC_OK);
}
static void set_window(uint64_t id, int window_id, bool active, bool focused) {
  const ReArcStatus status = ReArcTabSetExtensionWindow(id, window_id, active, focused);
  if (status != REARC_OK) printf("AGENT ReArcTabSetExtensionWindow(%llu, %d, %d, %d) -> %d\n", id, window_id, active, focused, status);
  assert(status == REARC_OK);
}

// REARC_AGENT_VARIANT=openai: the probe makes the calls of OpenAI's ChatGPT extension (run_c_abi.py).
static bool openai() {
  const char* variant = getenv("REARC_AGENT_VARIANT");
  return variant && std::string(variant) == "openai";
}

// The shell's answers (ChromiumExtensionHost.handleTabRequest), reduced to the three windows.
static void route(void*, const ReArcExtensionTabRequest* e) {
  if (e->phase) { printf("AGENT route %llu withdrawn\n", e->request_id); return; }
  ++routes[e->kind];
  printf("AGENT route kind=%u window=%d active=%d tab=%llu url=%s\n", e->kind, e->window_id, e->active, e->tab_id, e->url);
  assert(e->profile_id == profile && agent_id == e->extension_id);
  uint64_t id = e->tab_id;
  if (e->kind == 5) {
    // tabs.move (tab/114): a reorder in its own window is accepted; another window is declined,
    // as a host may (the person's sidebar is the host's to arrange).
    ReArcExtensionTabState state{};
    assert(ReArcTabGetExtensionState(id, &state) == REARC_OK);
    int32_t index = 99;
    assert(ReArcExtensionTabRequestGetIndex(e->request_id, &index) == REARC_OK && index >= -1);
    printf("AGENT move request tab=%llu to window=%d index=%d (now in %d)\n", id, e->window_id, index, state.window_id);
    assert(ReArcExtensionTabRequestRespond(e->request_id, e->window_id == state.window_id ? id : 0) == REARC_OK);
    return;
  }
  if (e->kind == 3) {
    // Activate: the tab becomes its window's active tab, and its window comes forward.
    ReArcExtensionTabState state{};
    assert(ReArcTabGetExtensionState(id, &state) == REARC_OK);
    focused_window = state.window_id;
    set_window(id, state.window_id, true, true);
  } else {
    assert(e->kind == 0 || e->kind == 1);
    const int target = e->kind == 1 ? kAgentWindow : e->window_id > 0 ? e->window_id : focused_window;
    assert(target == kSpace || target == kAgentWindow);
    assert(ReArcTabCreate(e->profile_id, 1, "about:blank", &id) == REARC_OK);
    if (e->kind == 1) {
      // Claude asks for its window focused: selected in the space on screen, so its window has
      // the keyboard. OpenAI's agent asks for it unfocused: the shell opens it behind (FX-02),
      // with its one tab active in it.
      assert(e->active || openai());
      agent_window_tab = id;
      if (e->active) {
        focused_window = kAgentWindow;
        // The other windows' tabs lose focus as the shell's reporter sends it.
        set_window(tab, kSpace, true, false);
      }
    }
    set_window(id, target, e->kind == 1 ? true : e->active, target == focused_window);
    if (e->kind == 1) {
      // Shown, as the shell shows it: the selected tab of the space on screen (or a Little Darni window).
      assert(ReArcViewAttach(id, 1, 400, 300, 1, &agent_lease) == REARC_OK);
      [window.contentView addSubview:(__bridge NSView*)agent_lease.native_view];
      assert(ReArcViewSetVisible(id, agent_lease.attachment_id, true) == REARC_OK);
      assert(ReArcTabGetExtensionState(id, &agent_state) == REARC_OK);
    }
  }
  assert(ReArcExtensionTabRequestRespond(e->request_id, id) == REARC_OK);
}

static void finish() {
  ReArcEngineSetExtensionTabRequestCallback(nullptr, nullptr);
  if (ReArcEngineHasFeature("extension_side_panels")) ReArcEngineSetSidePanelCallback(nullptr, nullptr);
  if (getenv("REARC_AGENT_SKIP_SHUTDOWN")) {
    puts("AGENT shutdown not run (REARC_AGENT_SKIP_SHUTDOWN: a release engine with --load-extension ends in Chromium's teardown watchdog)");
    puts("AGENT COMPAT PASS");
    fflush(stdout);
    _exit(0);
  }
  assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) {
    assert(s == REARC_OK && !c);
    ReArcViewRelease(lease.native_view);
    if (agent_lease.native_view) ReArcViewRelease(agent_lease.native_view);
    stopped = true;
    puts("AGENT COMPAT PASS");
  }, nullptr) == REARC_OK);
}

static NSString* describe(id value) {
  if (!value) return @"(missing)";
  if ([value isKindOfClass:NSString.class]) return value;
  NSData* data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys | NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : [value description];
}
static bool ok(NSDictionary* r, NSString* step) {
  NSDictionary* entry = r[step];
  return [entry isKindOfClass:NSDictionary.class] && [entry[@"ok"] boolValue];
}
static id value(NSDictionary* r, NSString* step) { return ok(r, step) ? r[step][@"value"] : nil; }

// OpenAI's ChatGPT extension (REARC_AGENT_VARIANT=openai), then tab/113 and tab/114 when the engine has them.
static void openai_moves(NSDictionary* r) {
  if (ReArcEngineHasFeature("extension_tab_move")) {
    NSDictionary* reorder = value(r, @"tabsMoveReorder");
    assert(reorder && [reorder[@"index"] intValue] == 0 && ![reorder[@"active"] boolValue] && routes[5] >= 2);
    assert(!ok(r, @"tabsMoveOtherWindow") && [r[@"tabsMoveOtherWindow"][@"error"] containsString:@"cancelled"]);
    assert(!ok(r, @"tabsMoveOtr") && [r[@"tabsMoveOtr"][@"error"] containsString:@"No matching shell window"]);
    puts("AGENT tab/114: tabs.move reorders with the host's yes, keeps the tab unselected, another window is the host's call, "
         "and an off-the-record window is refused before the host is asked PASS");
  }
  puts("AGENT note: the host received no event for chrome.debugger.attach (the ABI has none)");
  finish();
}

static void openai_checks(NSDictionary* r) {
  // Its session tab: opened unselected in the window it was asked for, then driven by chrome.debugger.
  NSDictionary* session = value(r, @"tabsCreateUnselected");
  assert(session && [session[@"windowId"] intValue] == [r[@"clicked"][@"windowId"] intValue] && ![session[@"active"] boolValue]);
  puts("AGENT openai: tabs.create({windowId, active:false}) opens its session tab unselected in that window PASS");
  NSDictionary* created = value(r, @"windowsCreateUnfocused");
  assert(created && [created[@"found"] intValue] == agent_state.tab_id && routes[1] == 1);
  puts("AGENT openai: windows.create({focused:false}) answers a window whose tabs hold the new tab PASS");
  assert([value(r, @"debuggerAttach") intValue] == 42);
  puts("AGENT openai: chrome.debugger attach and Runtime.evaluate on its session tab PASS");
  if (!ReArcEngineHasFeature("extension_tab_size")) {
    openai_moves(r);
    return;
  }
  NSDictionary* page = value(r, @"sessionTabPage");
  // The page's own counter (its main world), present and still 0.
  assert(page && [page[@"state"] isEqualToString:@"hidden"] && [page[@"changes"] isKindOfClass:NSNumber.class] &&
         [page[@"changes"] intValue] == 0 &&
         [page[@"w"] intValue] == 400 && [page[@"h"] intValue] == 300);
  assert([value(r, @"cdpScreenshot")[@"bytes"] intValue] > 100);
  puts("AGENT tab/113: the unselected session tab has its window's size (400 x 300), stays hidden with no visibilitychange, and CDP screenshots it PASS");
  // CDP mouse input on the hidden session tab reaches the page. A move waits for the renderer's
  // fallback frame (kMaxRafDelay, 5 s: a hidden page draws none), as for a background tab in
  // Chrome; a press and a release go at once.
  NSDictionary* mouse = value(r, @"cdpMouseTiming");
  assert(mouse && [mouse[@"size"] isEqualToString:@"400x300"]);
  NSDictionary* got = [NSJSONSerialization JSONObjectWithData:[mouse[@"page"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  assert([got[@"move"] intValue] == 2 && [got[@"down"] intValue] == 1 && [got[@"up"] intValue] == 1 && [got[@"click"] intValue] == 1);
  for (NSString* key in @[ @"mouseMoved", @"mouseMoved2", @"mousePressed", @"mouseReleased" ]) {
    assert([mouse[key] isKindOfClass:NSNumber.class]);
  }
  assert([mouse[@"mousePressed"] intValue] < 2000 && [mouse[@"mouseReleased"] intValue] < 2000);
  assert([mouse[@"mouseMoved"] intValue] < 8000 && [mouse[@"mouseMoved2"] intValue] < 8000);
  printf("AGENT openai: CDP mouse on the hidden session tab reaches the page (move %d ms, %d ms; press %d ms; release %d ms) PASS\n",
         [mouse[@"mouseMoved"] intValue], [mouse[@"mouseMoved2"] intValue], [mouse[@"mousePressed"] intValue],
         [mouse[@"mouseReleased"] intValue]);
  // The host's own never-shown tab: no extension asked for it, so this path leaves it unsized.
  evaluate(hidden_tab, "innerWidth + 'x' + innerHeight", [r](std::string json) {
    printf("AGENT the host's never-shown tab is %s\n", json.c_str());
    assert(json == "\"0x0\"");
    puts("AGENT tab/113: a tab no extension asked for, never shown, is not sized by this path PASS");
    openai_moves(r);
  });
}

static void check(NSString* raw) {
  NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  assert([r isKindOfClass:NSDictionary.class]);
  // The table, every call as the extension saw it.
  for (NSString* key in [r.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    if ([key isEqualToString:@"events"]) continue;
    printf("AGENT %-30s %s\n", key.UTF8String, describe(r[key]).UTF8String);
  }
  NSDictionary* events = r[@"events"];
  for (NSString* key in [events.allKeys sortedArrayUsingSelector:@selector(compare:)])
    printf("AGENT event %-28s %s\n", key.UTF8String,
           [events[key] isKindOfClass:NSNumber.class] ? [NSString stringWithFormat:@"listens, fired %@", events[key]].UTF8String
                                                       : describe(events[key]).UTF8String);
  printf("AGENT routes: tabs.create %d, windows.create %d, activate %d; side panel open requests %d\n", routes[0], routes[1], routes[3],
         side_panel_open_requests);

  if (openai()) {
    openai_checks(r);
    return;
  }

  // windows.create: a window of its own whose tabs[0] is the new tab (Claude groups and drives tabs[0]).
  NSDictionary* created = value(r, @"windowsCreate");
  assert(created && [created[@"id"] intValue] != [r[@"clicked"][@"windowId"] intValue]);
  NSArray* tabs = created[@"tabs"];
  assert(tabs.count == 1 && [tabs[0] intValue] == agent_state.tab_id && [created[@"id"] intValue] == agent_state.window_id);
  puts("AGENT windows.create answers a window holding only the new tab, tabs[0] PASS");
  NSDictionary* second = value(r, @"tabsCreateInWindow");
  assert(second && [second[@"windowId"] intValue] == [created[@"id"] intValue] && routes[1] == 1 && routes[0] >= 1);
  puts("AGENT tabs.create({windowId}) on the extension's window opens its tab there PASS");
  NSDictionary* group = value(r, @"tabGroupsUpdate");
  assert(ok(r, @"tabsGroup") && [group[@"title"] isEqualToString:@"Agent"] && [group[@"color"] isEqualToString:@"yellow"]);
  assert([value(r, @"tabGroupsQuery") intValue] == 1 && [value(r, @"tabsQueryGroup") intValue] == 2 && [value(r, @"tabsUngroup") intValue] == -1);
  puts("AGENT tabs.group, tabGroups.update/query, tabs.query({groupId}) and tabs.ungroup PASS");
  assert([value(r, @"debuggerAttach") intValue] == 42 && ok(r, @"debuggerDetach"));
  puts("AGENT chrome.debugger attach, Runtime.evaluate and detach on the agent's tab PASS");
  assert([value(r, @"debuggerScreenshot") intValue] > 100);
  puts("AGENT chrome.debugger Page.captureScreenshot of the agent's tab on screen PASS");
  // Not asserted, for the report: a debugger attach has no host event (no infobar, no notice).
  puts("AGENT note: the host received no event for chrome.debugger.attach (the ABI has none)");
  finish();
}

static void read_report(int tries = 0) {
  evaluate(tab, "document.documentElement.dataset.agentCompat || ''", [tries](std::string json) {
    NSString* text = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()]
                                                    options:NSJSONReadingFragmentsAllowed error:nil];
    if (![text isKindOfClass:NSString.class] || !text.length) {
      assert(tries < 400);
      later(0.2, [tries] { read_report(tries + 1); });
      return;
    }
    check(text);
  });
}

static void click_stage() {
  uint32_t result = 9;
  uint64_t popup = 9;
  assert(ReArcTabRunExtensionAction(tab, agent_id.c_str(), &result, &popup) == REARC_OK && result == 0 && popup == 0);
  read_report();
}

// The tab's action list gives the probe's ID.
static void ids_stage(int tries = 0) {
  assert(ReArcTabGetExtensionActions(tab, 1, [](void* context, ReArcStatus s, const ReArcExtensionActionList* list) {
    assert(s == REARC_OK);
    for (size_t i = 0; i < list->count; ++i)
      if (std::string(list->actions[i].name) == "ReArc agent compatibility probe") agent_id = list->actions[i].extension_id;
    const int tries = (int)(intptr_t)context;
    if (agent_id.empty()) {
      assert(tries < 100);
      later(0.2, [tries] { ids_stage(tries + 1); });
      return;
    }
    printf("AGENT probe %s\n", agent_id.c_str());
    ReArcEngineSetExtensionTabRequestCallback(route, nullptr);
    if (ReArcEngineHasFeature("extension_side_panels")) ReArcEngineSetSidePanelCallback(side_panel, nullptr);
    later(1, click_stage);
  }, (void*)(intptr_t)tries) == REARC_OK);
}

static void event(void*, const ReArcTabEvent* e) {
  assert(!e->is_crashed);
  static std::map<uint64_t, bool> committed;
  if (e->kind == 3 && e->is_main_frame && !e->is_same_document) committed[e->tab_id] = true;
  if (e->kind == 1 && (e->changes & 4) && !e->is_loading && committed[e->tab_id]) loaded[e->tab_id] = true;
}

static void ready(void*, uint64_t p) {
  profile = p;
  assert(ReArcEngineABIMinorVersion() >= 50 && ReArcEngineHasFeature("extension_actions") &&
         ReArcEngineHasFeature("extension_windows") && ReArcEngineHasFeature("extension_tab_groups"));
  printf("AGENT engine ABI 1.%u side panels %d\n", ReArcEngineABIMinorVersion(), ReArcEngineHasFeature("extension_side_panels"));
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
  printf("WINDOW frame %s on screen %d\n", NSStringFromRect(window.frame).UTF8String, window.screen != nil);
  assert(ReArcTabCreate(profile, 1, (base + "/agent/home").c_str(), &tab) == REARC_OK);
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  set_window(tab, kSpace, true, true);
  // The other space's tab: loaded, never attached.
  assert(ReArcTabCreate(profile, 1, (base + "/agent/other-space").c_str(), &hidden_tab) == REARC_OK);
  set_window(hidden_tab, kOtherSpace, true, false);
  // A private window (5) of off-the-record tabs: an extension not allowed in Incognito may not move a tab there.
  assert(ReArcProfileCreateOffTheRecord(profile, [](void*, ReArcStatus s, uint64_t id, bool otr) {
    assert(s == REARC_OK && otr);
    otr_profile = id;
    assert(ReArcTabCreate(otr_profile, 2, (base + "/agent/otr").c_str(), &otr_tab) == REARC_OK);
    set_window(otr_tab, 5, true, false);
  }, nullptr) == REARC_OK);
  after([] { return loaded[tab] && loaded[hidden_tab] && otr_tab && loaded[otr_tab]; }, [] { ids_stage(); });
}

int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
  // No Dock tile and no menu bar, before Chromium makes the application.
  ProcessSerialNumber process = {0, kCurrentProcess};
  TransformProcessType(&process, kProcessTransformToUIElementApplication);
  base = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
  ReArcCallbacks c{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &c, nullptr) == REARC_OK);
  // A release engine drops --load-extension and --host-resolver-rules without this (ABI 1.56).
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int r = ReArcEngineRun(argc, argv);
  assert(r == 0 && stopped);
  return r;
}}
