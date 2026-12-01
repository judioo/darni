#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>
#include <functional>
#include <map>
#include <string>
#include <vector>

// Debugger sessions (debugger_sessions, ABI 1.78, tab/112; security DB-01 and
// PRE-debugger-sessions-and-extension-tabs.md). run_c_abi.py loads two local
// unpacked fixtures with --load-extension and passes
// --silent-debugger-extension-api, which must not hide anything here.
//
// 1. "dbg two" attaches to the tab on screen and holds it: one session.
// 2. "dbg one" attaches to the same tab: a second session, two extensions;
//    its attach event reaches the host before the extension's first command
//    (a same-document navigation it makes at once).
// 3. ReArcDebuggerGetSessions lists both; the host stops dbg one's session:
//    the extension sees onDetach "canceled_by_user", the detach says 1.
// 4. dbg one attaches again (a new session) and detaches itself: reason 0.
// 5. {targetId} of the tab in the other space: the event names that tab.
// 6. A shared worker of the page belongs to no tab: tab_id 0.
// 7. An off-the-record tab: dbg one is not allowed in Incognito, so the tab is
//    in none of its targets and no session ever names it.
// 8. ReArcDebuggerStop of an unknown session: OK, nothing.
//
// Nothing is shown: a borderless window far off every screen, transparent,
// ordered behind, in a process with no Dock tile or menu bar. A release engine
// with --load-extension ends ReArcEngineShutdown in Chromium's teardown
// watchdog: REARC_DBG_SKIP_SHUTDOWN=1 leaves with _exit(0) after the checks.

static uint64_t profile, tab, hidden_tab, otr_profile, otr_tab;
static NSWindow* window;
static ReArcAttachment lease{};
static std::string base, one_id, two_id;
static bool stopped;
static std::map<uint64_t, bool> loaded;
static int sequence = 0;
static int cmd1_seen_at = 0;

struct Seen {
  int at;
  ReArcDebuggerEvent event;
  std::string extension_id, extension_name;
};
static std::vector<Seen> seen;

static void later(double seconds, std::function<void()> f) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ f(); });
}
static void after(std::function<bool()> condition, std::function<void()> then, int tries = 300) {
  if (condition()) { then(); return; }
  assert(tries > 0);
  later(0.1, [condition, then, tries] { after(condition, then, tries - 1); });
}
static std::function<void(std::string)> eval_done;
static void evaluate(uint64_t id, const char* source, std::function<void(std::string)> done) {
  eval_done = std::move(done);
  assert(ReArcTabEvaluateScript(id, source, 1, nullptr, 20000, [](void*, ReArcStatus s, uint64_t, uint64_t, const char* json, const char* error) {
    if (s) printf("DBG eval status=%d %s\n", s, error ? error : "");
    assert(s == REARC_OK);
    auto done = std::move(eval_done);
    done(json);
  }, nullptr) == REARC_OK);
}

static const Seen* find(uint32_t kind, const std::string& extension_id, uint64_t tab_id, int after_index = -1) {
  for (size_t i = after_index + 1; i < seen.size(); ++i) {
    const Seen& s = seen[i];
    if (s.event.kind == kind && s.extension_id == extension_id && s.event.tab_id == tab_id) return &seen[i];
  }
  return nullptr;
}
static int index_of(const Seen* s) { return s ? (int)(s - seen.data()) : -1; }

static void debugger_event(void*, const ReArcDebuggerEvent* e) {
  Seen s{++sequence, *e, e->extension_id ? e->extension_id : "", e->extension_name ? e->extension_name : ""};
  printf("DBG event #%d kind=%u session=%llu tab=%llu profile=%llu reason=%u extension=%s name=%s\n", s.at, e->kind,
         e->session_id, e->tab_id, e->profile_id, e->detach_reason, s.extension_id.c_str(), s.extension_name.c_str());
  assert(e->session_id != 0);
  seen.push_back(s);
  // Step 3: once dbg one's command has run on a tab two extensions hold, stop its session.
  if (e->kind == 0 && s.extension_id == one_id && e->tab_id == tab && !find(1, one_id, tab)) {
    const uint64_t session = e->session_id;
    after([] { return cmd1_seen_at > 0; }, [session] {
      std::vector<ReArcDebuggerEvent> listed;
      assert(ReArcDebuggerGetSessions([](void* context, const ReArcDebuggerEvent* each) {
        static_cast<std::vector<ReArcDebuggerEvent>*>(context)->push_back(*each);
      }, &listed) == REARC_OK);
      int on_tab = 0;
      for (auto& l : listed) on_tab += l.tab_id == tab && l.kind == 0;
      printf("DBG GetSessions: %zu open, %d on the tab on screen\n", listed.size(), on_tab);
      assert(on_tab == 2);
      puts("DBG two extensions on one tab are two sessions, listed by ReArcDebuggerGetSessions PASS");
      assert(ReArcDebuggerStop(session) == REARC_OK);
    });
  }
}

static void event(void*, const ReArcTabEvent* e) {
  assert(!e->is_crashed);
  static std::map<uint64_t, bool> committed;
  if (e->kind == 3 && e->is_main_frame && !e->is_same_document) committed[e->tab_id] = true;
  if (e->kind == 1 && (e->changes & 4) && !e->is_loading && committed[e->tab_id]) loaded[e->tab_id] = true;
  // dbg one's first command: a same-document navigation to #cmd1 on the tab on screen.
  if (e->kind == 3 && e->tab_id == tab && e->is_same_document && e->url && std::string(e->url).find("#cmd1") != std::string::npos &&
      !cmd1_seen_at) {
    cmd1_seen_at = ++sequence;
    printf("DBG #%d the extension's first command ran (#cmd1)\n", cmd1_seen_at);
  }
}

static void finish() {
  ReArcEngineSetDebuggerCallback(nullptr, nullptr);
  if (getenv("REARC_DBG_SKIP_SHUTDOWN")) {
    puts("DBG shutdown not run (REARC_DBG_SKIP_SHUTDOWN: a release engine with --load-extension ends in Chromium's teardown watchdog)");
    puts("DEBUGGER SESSIONS PASS");
    fflush(stdout);
    _exit(0);
  }
  assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) {
    assert(s == REARC_OK && !c);
    ReArcViewRelease(lease.native_view);
    stopped = true;
    puts("DEBUGGER SESSIONS PASS");
  }, nullptr) == REARC_OK);
}

// tab/115 (extension_disable, ABI 1.80): Turn Off on the strip. dbg two still holds its first
// session on the tab on screen: turning it off ends that session (a detach, reason 0); a second
// call is OK and does nothing (the extension is still installed: an uninstall would be not_found);
// no call turns one on; a component (Chromium's PDF viewer) is refused.
static void turn_off_checks() {
  const Seen* held = find(0, two_id, tab);
  assert(held && !find(1, two_id, tab));
  const size_t before = seen.size();
  // Disable only by its shape: no call that turns an extension on is exported at all.
  assert(!dlsym(RTLD_DEFAULT, "ReArcProfileSetExtensionEnabled") && !dlsym(RTLD_DEFAULT, "ReArcProfileEnableExtension"));
  puts("DBG tab/115: the ABI has no call that turns an extension on PASS");
  assert(ReArcProfileDisableExtension(profile, two_id.c_str()) == REARC_OK);
  const uint64_t session = held->event.session_id;
  after([] { return find(1, two_id, tab) != nullptr; }, [session, before] {
    const Seen* gone = find(1, two_id, tab);
    assert(gone->event.session_id == session && gone->event.detach_reason == 0);
    puts("DBG tab/115: Turn Off disables the extension and its session ends (detach, reason 0) PASS");
    const size_t after_off = seen.size();
    assert(ReArcProfileDisableExtension(profile, two_id.c_str()) == REARC_OK);
    later(1.0, [after_off, before] {
      assert(seen.size() == after_off && after_off == before + 1);
      puts("DBG tab/115: a second Turn Off is OK and does nothing; the extension is still installed (not not_found) PASS");
      const ReArcStatus component = ReArcProfileDisableExtension(profile, "mhjfbmdgcfjbbpaeojofohoefgiehjai");
      printf("DBG tab/115: the PDF viewer (a component) -> %d\n", component);
      assert(component == REARC_INVALID_ARGUMENT);
      assert(ReArcProfileDisableExtension(profile, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") == REARC_NOT_FOUND);
      assert(ReArcProfileDisableExtension(987654, two_id.c_str()) == REARC_NOT_FOUND);
      puts("DBG tab/115: a component is refused, an unknown extension or profile is not_found PASS");
      finish();
    });
  });
}

static void check(NSString* raw) {
  NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  assert([r isKindOfClass:NSDictionary.class]);
  for (NSString* key in [r.allKeys sortedArrayUsingSelector:@selector(compare:)])
    printf("DBG report %-18s %s\n", key.UTF8String, [[r[key] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);

  // 1-2: two attaches on the tab on screen, dbg two first; dbg one's event before its first command.
  const Seen* two_on = find(0, two_id, tab);
  const Seen* one_on = find(0, one_id, tab);
  assert(two_on && one_on && two_on->at < one_on->at);
  assert(one_on->extension_name == "ReArc dbg one" && one_on->event.profile_id == profile);
  assert(cmd1_seen_at > one_on->at);
  puts("DBG an attach is told to the host before the extension's first command PASS");
  // 3: Stop, canceled_by_user, reason 1.
  const Seen* one_off = find(1, one_id, tab);
  assert(one_off && one_off->event.session_id == one_on->event.session_id && one_off->event.detach_reason == 1);
  assert([r[@"stopReason"] isEqualToString:@"canceled_by_user"]);
  puts("DBG ReArcDebuggerStop ends the session as Chrome's Cancel: onDetach canceled_by_user, detach reason 1 PASS");
  // 4: reattach, a new session; the extension's own detach is reason 0.
  const Seen* again_on = find(0, one_id, tab, index_of(one_off));
  const Seen* again_off = again_on ? find(1, one_id, tab, index_of(again_on)) : nullptr;
  assert(again_on && again_on->event.session_id != one_on->event.session_id && again_off && again_off->event.detach_reason == 0);
  assert([r[@"reattach"] isEqualToString:@"ok"]);
  puts("DBG a reattach after Stop is a new session at once; the extension's own detach is reason 0 PASS");
  // 5: {targetId} of the other space's tab names that tab.
  assert([r[@"targetAttach"] isEqualToString:@"ok"] && find(0, one_id, hidden_tab) && find(1, one_id, hidden_tab));
  puts("DBG attach({targetId}) of a tab in another space names that tab PASS");
  // 6: a shared worker belongs to no tab.
  assert([r[@"workerAttach"] isEqualToString:@"ok"] && find(0, one_id, 0) && find(1, one_id, 0));
  puts("DBG a target with no tab (a shared worker) gives tab_id 0 PASS");
  // 7: the off-the-record tab is out of reach of an extension not allowed in Incognito.
  assert([r[@"otrTargets"] intValue] == 0 && [r[@"otrTabs"] intValue] == 0);
  for (auto& s : seen) assert(s.event.tab_id != otr_tab && s.event.profile_id != otr_profile);
  puts("DBG an extension not allowed in Incognito reaches no off-the-record tab and no session names one PASS");
  // --silent-debugger-extension-api was on the command line the whole time.
  puts("DBG --silent-debugger-extension-api hides no event PASS");
  // 8: an unknown session.
  assert(ReArcDebuggerStop(987654321) == REARC_OK);
  puts("DBG ReArcDebuggerStop of an unknown session is OK and does nothing PASS");
  if (ReArcEngineHasFeature("extension_disable")) {
    turn_off_checks();
  } else {
    finish();
  }
}

static void read_report(int tries = 0) {
  evaluate(tab, "document.documentElement.dataset.dbg || ''", [tries](std::string json) {
    NSString* text = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()]
                                                    options:NSJSONReadingFragmentsAllowed error:nil];
    if (![text isKindOfClass:NSString.class] || !text.length) {
      assert(tries < 600);
      later(0.2, [tries] { read_report(tries + 1); });
      return;
    }
    check(text);
  });
}

static void click(const std::string& id) {
  uint32_t result = 9;
  uint64_t popup = 9;
  assert(ReArcTabRunExtensionAction(tab, id.c_str(), &result, &popup) == REARC_OK && result == 0 && popup == 0);
}

static void ids_stage(int tries = 0) {
  assert(ReArcTabGetExtensionActions(tab, 1, [](void* context, ReArcStatus s, const ReArcExtensionActionList* list) {
    assert(s == REARC_OK);
    for (size_t i = 0; i < list->count; ++i) {
      if (std::string(list->actions[i].name) == "ReArc dbg one") one_id = list->actions[i].extension_id;
      if (std::string(list->actions[i].name) == "ReArc dbg two") two_id = list->actions[i].extension_id;
    }
    const int tries = (int)(intptr_t)context;
    if (one_id.empty() || two_id.empty()) {
      assert(tries < 100);
      later(0.2, [tries] { ids_stage(tries + 1); });
      return;
    }
    printf("DBG fixtures one=%s two=%s\n", one_id.c_str(), two_id.c_str());
    ReArcEngineSetDebuggerCallback(debugger_event, nullptr);
    // dbg two holds the tab first, then dbg one runs its steps. A click is sent again every 5 s
    // until its attach is seen: a first click can reach its worker before it is ready.
    click(two_id);
    for (int again = 1; again <= 4; ++again)
      later(5.0 * again, [] { if (!find(0, two_id, tab)) { puts("DBG dbg two not attached yet: click again"); click(two_id); } });
    after([] { return find(0, two_id, tab) != nullptr; }, [] {
      click(one_id);
      read_report();
    });
  }, (void*)(intptr_t)tries) == REARC_OK);
}

static void ready(void*, uint64_t p) {
  profile = p;
  assert(ReArcEngineHasFeature("debugger_sessions") && ReArcEngineABIMinorVersion() >= 78);
  printf("DBG engine ABI 1.%u bridge %s\n", ReArcEngineABIMinorVersion(), ReArcEngineBridgeVersion());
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
  assert(ReArcTabCreate(profile, 1, (base + "/dbg/home").c_str(), &tab) == REARC_OK);
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(tab, 1, true, true) == REARC_OK);
  // The other space's tab: loaded, never attached.
  assert(ReArcTabCreate(profile, 1, (base + "/dbg/other-space").c_str(), &hidden_tab) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(hidden_tab, 2, true, false) == REARC_OK);
  // An off-the-record tab of the same profile.
  assert(ReArcProfileCreateOffTheRecord(profile, [](void*, ReArcStatus s, uint64_t id, bool otr) {
    assert(s == REARC_OK && otr);
    otr_profile = id;
    assert(ReArcTabCreate(otr_profile, 2, (base + "/dbg/otr").c_str(), &otr_tab) == REARC_OK);
  }, nullptr) == REARC_OK);
  after([] { return loaded[tab] && loaded[hidden_tab] && otr_tab && loaded[otr_tab]; }, [] { ids_stage(); });
}

int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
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
