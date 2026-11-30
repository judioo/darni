#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <unistd.h>
#include <functional>
#include <map>
#include <string>
#include <vector>

// Extension toolbar actions and popups for an off-the-record tab (tab/051),
// as a private window's toolbar uses them. run_c_abi.py loads the local
// unpacked "act" (popup) and "click" (onClicked) fixtures of the extensions
// host with --load-extension.
//
// 1. Not allowed in Incognito (the default): the OTR tab's list has neither,
//    and a run is not_found.
// 2. Allowed (chrome.developerPrivate.updateExtensionConfiguration on
//    chrome://extensions, what its "Allow in Incognito" switch calls): the
//    OTR tab lists both, with title, popup flag and icon.
// 3. A click on the onClicked action grants activeTab on the OTR tab and
//    scripts it.
// 4. A click on the popup action makes a popup registry tab whose opener is
//    the OTR tab; it attaches, sizes itself and closes itself.
// 5. Allowed no longer: the action leaves the OTR tab's list and a run is
//    not_found again.
//
// Nothing is shown: a borderless window far off every screen, transparent,
// ordered behind, in a process with no Dock tile or menu bar (as the
// display_capture host).
//
// The switch is pressed as an assistive client presses it: the page's own
// "Allow in Incognito" toggle on chrome://extensions/?id=…, found in the
// page's accessibility tree and pressed there. The ABI refuses script
// evaluation on chrome:// pages and a release engine has no DevTools socket,
// and this way the host runs on a release engine too, the one that ships.
//
// A release engine with --load-extension does not finish ReArcEngineShutdown
// in a host: Chromium's teardown watchdog ends the process (exit code 2)
// about ten seconds after the shell keepalive is released. Seen 2026-11-30
// on 156.0.8078.114 with and without an off-the-record profile, so it is not
// this host's subject: REARC_OTR_SKIP_SHUTDOWN=1 (set by run_c_abi.py for a
// release engine) leaves after the last check without it.

static uint64_t profile, tab, ext_tab, otr_profile, otr_tab, popup_tab;
static NSWindow* window;
static ReArcAttachment lease{}, otr_lease{}, popup_lease{};
static std::string base, act_id, click_id;
static bool stopped, popup_created, popup_closed, popup_titled;
static int popup_resizes, otr_action_events;
static int32_t popup_width, popup_height;
static uint64_t popup_profile;
static std::map<uint64_t, bool> loaded;

static std::string field(const std::string& json, const std::string& key) {
  auto at = json.find("\"" + key + "\":\"");
  if (at == std::string::npos) return "";
  at += key.size() + 4;
  std::string out;
  for (; at < json.size() && json[at] != '"'; ++at) {
    if (json[at] == '\\') ++at;
    out += json[at];
  }
  return out;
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
    if (s) printf("OTR eval status=%d %s\n", s, error ? error : "");
    assert(s == REARC_OK);
    auto done = std::move(eval_done);
    done(json);
  }, nullptr) == REARC_OK);
}

// --- The page's own switch, pressed through accessibility -----------------
static ReArcAttachment ext_lease{};
static NSString* ax_string(id node, SEL getter) {
  if (![node respondsToSelector:getter]) return nil;
  id value = ((id (*)(id, SEL))[node methodForSelector:getter])(node, getter);
  return [value isKindOfClass:NSString.class] ? value : nil;
}
// The toggle whose name starts with `wanted_toggle`: "Allow in Incognito" (its
// name is its row's label, that title and the warning under it) or
// "Developer mode".
static NSString* wanted_toggle = @"Allow in Incognito";
static id find_toggle(id node, int depth, int* seen) {
  if (!node || depth > 120) return nil;
  ++*seen;
  NSString* role = ax_string(node, @selector(accessibilityRole));
  NSString* label = ax_string(node, @selector(accessibilityLabel));
  if (!label.length) label = ax_string(node, @selector(accessibilityTitle));
  if ([label hasPrefix:wanted_toggle] &&
      ([role isEqualToString:NSAccessibilityCheckBoxRole] || [role isEqualToString:NSAccessibilityButtonRole] ||
       [role isEqualToString:@"AXSwitch"])) {
    return node;
  }
  NSArray* children = [node respondsToSelector:@selector(accessibilityChildren)] ? [node accessibilityChildren] : nil;
  for (id child in children) {
    if (id found = find_toggle(child, depth + 1, seen)) return found;
  }
  return nil;
}
static bool toggle_is_on(id toggle) {
  id value = [toggle respondsToSelector:@selector(accessibilityValue)] ? [toggle accessibilityValue] : nil;
  return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}
static void close_extensions_page(std::function<void()> then) {
  static std::function<void()> closed;
  closed = std::move(then);
  ReArcViewDetach(ext_tab, ext_lease.attachment_id);
  [(__bridge NSView*)ext_lease.native_view removeFromSuperview];
  ReArcViewRelease(ext_lease.native_view);
  ext_lease = {};
  assert(ReArcTabClose(ext_tab, true, [](void*, ReArcStatus s, bool) {
    assert(s == REARC_OK);
    ext_tab = 0;
    auto done = std::move(closed);
    done();
  }, nullptr) == REARC_OK);
}
static void press_when_found(bool allowed, std::function<void()> then, int tries) {
  int seen = 0;
  id toggle = ext_lease.native_view ? find_toggle((__bridge NSView*)ext_lease.native_view, 0, &seen) : nil;
  if (!toggle) {
    if (tries % 10 == 0) printf("OTR waiting for the %s toggle (%d accessibility nodes so far)\n", wanted_toggle.UTF8String, seen);
    assert(tries < 150);
    later(0.2, [allowed, then, tries] { press_when_found(allowed, then, tries + 1); });
    return;
  }
  printf("OTR toggle \"%s\" role=%s on=%d, wanted %d\n", (ax_string(toggle, @selector(accessibilityLabel)) ?: @"").UTF8String,
         (ax_string(toggle, @selector(accessibilityRole)) ?: @"").UTF8String, toggle_is_on(toggle), allowed);
  assert(toggle_is_on(toggle) != allowed);
  assert([toggle respondsToSelector:@selector(accessibilityPerformPress)] && [toggle accessibilityPerformPress]);
  // The page flips its switch at once and then tells the browser: it stays open while that
  // call is on its way (closed at the press, the call was lost and nothing changed).
  after([allowed] {
    int seen = 0;
    id now = find_toggle((__bridge NSView*)ext_lease.native_view, 0, &seen);
    return now && toggle_is_on(now) == allowed;
  }, [then] { later(2, [then] { close_extensions_page(then); }); });
}
static void open_extensions_page(const std::string& id);
// The switch as the page shows it when opened afresh: what the browser holds.
static void read_when_found(std::function<void(bool)> then, int tries) {
  int seen = 0;
  id toggle = ext_lease.native_view ? find_toggle((__bridge NSView*)ext_lease.native_view, 0, &seen) : nil;
  if (!toggle) {
    assert(tries < 150);
    later(0.2, [then, tries] { read_when_found(then, tries + 1); });
    return;
  }
  const bool on = toggle_is_on(toggle);
  close_extensions_page([then, on] { then(on); });
}
static void read_incognito(const std::string& id, std::function<void(bool)> then) {
  open_extensions_page(id);
  read_when_found(then, 0);
}
// chrome://extensions' "Allow in Incognito" switch for one extension.
static void set_incognito(const std::string& id, bool allowed, std::function<void()> then) {
  open_extensions_page(id);
  press_when_found(allowed, [id, allowed, then] {
    read_incognito(id, [id, allowed, then](bool on) {
      printf("OTR chrome://extensions shows Allow in Incognito %s for %s\n", on ? "on" : "off", id.c_str());
      assert(on == allowed);
      then();
    });
  }, 0);
}
// Developer mode, on chrome://extensions' toolbar. With it off Chromium disables an unpacked
// extension that is loaded again, and "Allow in Incognito" loads the extension again: the
// fixtures would leave every tab's list for good (seen 2026-11-30: removed, never added).
static void set_developer_mode(std::function<void()> then) {
  wanted_toggle = @"Developer mode";
  open_extensions_page("");
  press_when_found(true, [then] {
    wanted_toggle = @"Allow in Incognito";
    puts("OTR Developer mode on");
    then();
  }, 0);
}
static void open_extensions_page(const std::string& id) {
  assert(!ext_tab);
  assert(ReArcTabCreate(profile, 1, id.empty() ? "chrome://extensions/" : ("chrome://extensions/?id=" + id).c_str(), &ext_tab) == REARC_OK);
  assert(ReArcViewAttach(ext_tab, 1, 900, 1400, 1, &ext_lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)ext_lease.native_view];
  assert(ReArcViewSetVisible(ext_tab, ext_lease.attachment_id, true) == REARC_OK);
  // Chromium builds a page's accessibility tree for an assistive client only; it takes
  // the request about two seconds after it is made (chrome_browser_application_mac.mm).
  static bool asked;
  if (!asked) {
    asked = true;
    [NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
  }
}

struct Action { std::string id, name, title; bool visible, popup; size_t icon; };
static std::function<void(std::vector<Action>)> actions_done;
static uint64_t actions_tab, actions_profile;
static void query_actions(uint64_t id, uint64_t expected_profile, std::function<void(std::vector<Action>)> done) {
  actions_done = std::move(done);
  actions_tab = id;
  actions_profile = expected_profile;
  assert(ReArcTabGetExtensionActions(id, 2, [](void*, ReArcStatus s, const ReArcExtensionActionList* list) {
    assert(s == REARC_OK && list->tab_id == actions_tab && list->profile_id == actions_profile);
    std::vector<Action> out;
    for (size_t i = 0; i < list->count; ++i) {
      const ReArcExtensionAction& a = list->actions[i];
      out.push_back({a.extension_id, a.name, a.title, a.visible, a.has_popup, a.icon_png_size});
    }
    auto done = std::move(actions_done);
    done(out);
  }, nullptr) == REARC_OK);
}
static const Action* find(const std::vector<Action>& list, const std::string& id) {
  for (const auto& a : list) if (a.id == id) return &a;
  return nullptr;
}
static void print(const char* what, const std::vector<Action>& list) {
  printf("OTR %s: %zu action(s)\n", what, list.size());
  for (const auto& a : list)
    printf("OTR   id=%s name=%s title=%s visible=%d popup=%d icon=%zu\n", a.id.c_str(), a.name.c_str(), a.title.c_str(), a.visible, a.popup, a.icon);
}

static void finish() {
  ReArcEngineSetExtensionActionCallback(nullptr, nullptr);
  if (getenv("REARC_OTR_SKIP_SHUTDOWN")) {
    puts("OTR shutdown not run (REARC_OTR_SKIP_SHUTDOWN: a release engine with --load-extension ends in Chromium's teardown watchdog)");
    puts("OTR ACTIONS PASS");
    fflush(stdout);
    _exit(0);
  }
  // The private session ends first, as the shell ends it when its last window closes.
  assert(ReArcProfileClose(otr_profile, true, [](void*, ReArcStatus s, bool cancelled) {
    printf("OTR off-the-record profile closed status=%d cancelled=%d\n", s, cancelled);
    assert(s == REARC_OK && !cancelled);
    assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) {
      assert(s == REARC_OK && !c);
      ReArcViewRelease(otr_lease.native_view);
      ReArcViewRelease(lease.native_view);
      stopped = true;
      puts("OTR ACTIONS PASS");
    }, nullptr) == REARC_OK);
  }, nullptr) == REARC_OK);
}

// 5. Allowed no longer.
static void revoked_stage(int tries = 0) {
  query_actions(otr_tab, otr_profile, [tries](std::vector<Action> list) {
    if (find(list, act_id) && tries < 100) { later(0.2, [tries] { revoked_stage(tries + 1); }); return; }
    print("OTR tab after Allow in Incognito was turned off for the popup fixture", list);
    assert(!find(list, act_id) && find(list, click_id));
    uint32_t result = 9;
    uint64_t popup = 9;
    assert(ReArcTabRunExtensionAction(otr_tab, act_id.c_str(), &result, &popup) == REARC_NOT_FOUND && !result && !popup);
    puts("OTR allowed no longer: the action left the OTR tab's list and a run is not_found PASS");
    finish();
  });
}

// 4. The popup action.
static void finish_popup() {
  assert(popup_created && popup_closed && popup_titled && popup_resizes >= 1);
  assert(popup_width >= 318 && popup_width <= 322 && popup_height >= 178 && popup_height <= 182);
  ReArcViewRelease(popup_lease.native_view);
  printf("OTR popup profile=%llu (the original profile is %llu, the off-the-record one %llu)\n", popup_profile, profile, otr_profile);
  puts("OTR action popup for an off-the-record tab: popup registry tab with the OTR tab as opener, attached, auto-resized, closed by window.close() PASS");
  set_incognito(act_id, false, [] { revoked_stage(); });
}
static void run_popup() {
  uint32_t result = 9;
  assert(ReArcTabRunExtensionAction(otr_tab, act_id.c_str(), &result, &popup_tab) == REARC_OK);
  printf("OTR run popup action result=%u popup_tab=%llu\n", result, popup_tab);
  assert(result == 1 && popup_tab && popup_tab != otr_tab && popup_tab != tab);
}

// 3. The onClicked action.
static void run_click() {
  uint32_t result = 9;
  uint64_t popup = 9;
  assert(ReArcTabRunExtensionAction(otr_tab, click_id.c_str(), &result, &popup) == REARC_OK && result == 0 && popup == 0);
  evaluate(otr_tab, "(async()=>{for(let i=0;i<100&&!document.documentElement.dataset.rearcClicked;++i)"
                    "await new Promise(r=>setTimeout(r,100));return {...document.documentElement.dataset}})()", [](std::string json) {
    printf("OTR after click %s\n", json.c_str());
    assert(field(json, "rearcClicked") == "yes");
    evaluate(tab, "({...document.documentElement.dataset})", [](std::string normal) {
      assert(field(normal, "rearcClicked").empty());
      puts("OTR run action: the onClicked extension was granted activeTab on the off-the-record tab and scripted it, and not the normal tab PASS");
      run_popup();
    });
  });
}

// 2. Allowed in Incognito.
static void allowed_stage(int tries = 0) {
  query_actions(otr_tab, otr_profile, [tries](std::vector<Action> list) {
    const Action* act = find(list, act_id);
    const Action* click = find(list, click_id);
    if ((!act || !click || !act->icon) && tries < 100) { later(0.2, [tries] { allowed_stage(tries + 1); }); return; }
    print("OTR tab after Allow in Incognito", list);
    assert(act && click && list.size() == 2);
    assert(act->title == "ReArc popup" && act->visible && act->popup && act->icon);
    assert(click->title == "ReArc click" && click->visible && !click->popup);
    printf("OTR action events for the off-the-record profile so far: %d\n", otr_action_events);
    puts("OTR tab lists the actions of extensions allowed in Incognito: title, popup flag, icon PASS");
    run_click();
  });
}

// 1. Not allowed in Incognito.
static void refused_stage() {
  query_actions(otr_tab, otr_profile, [](std::vector<Action> list) {
    print("OTR tab before Allow in Incognito", list);
    assert(list.empty());
    uint32_t result = 9;
    uint64_t popup = 9;
    assert(ReArcTabRunExtensionAction(otr_tab, act_id.c_str(), &result, &popup) == REARC_NOT_FOUND && !result && !popup);
    assert(ReArcTabRunExtensionAction(otr_tab, click_id.c_str(), &result, &popup) == REARC_NOT_FOUND && !result && !popup);
    puts("OTR tab lists no action of an extension that is not allowed in Incognito, and a run is not_found PASS");
    set_developer_mode([] { set_incognito(act_id, true, [] { set_incognito(click_id, true, [] { allowed_stage(); }); }); });
  });
}

static void otr_stage() {
  assert(ReArcProfileCreateOffTheRecord(profile, [](void*, ReArcStatus s, uint64_t id, bool otr) {
    assert(s == REARC_OK && otr);
    otr_profile = id;
    assert(ReArcTabCreate(otr_profile, 2, (base + "/ext").c_str(), &otr_tab) == REARC_OK);
    assert(ReArcViewAttach(otr_tab, 1, 400, 300, 1, &otr_lease) == REARC_OK);
    [window.contentView addSubview:(__bridge NSView*)otr_lease.native_view];
    assert(ReArcViewSetVisible(otr_tab, otr_lease.attachment_id, true) == REARC_OK);
    after([] { return loaded[otr_tab]; }, [] { refused_stage(); });
  }, nullptr) == REARC_OK);
}

// The normal tab's list gives the fixtures' IDs.
static void ids_stage(int tries = 0) {
  query_actions(tab, profile, [tries](std::vector<Action> list) {
    for (const auto& a : list) {
      if (a.name == "ReArc popup action fixture") act_id = a.id;
      if (a.name == "ReArc click action fixture") click_id = a.id;
    }
    if ((act_id.empty() || click_id.empty()) && tries < 100) { later(0.2, [tries] { ids_stage(tries + 1); }); return; }
    print("normal tab", list);
    assert(!act_id.empty() && !click_id.empty());
    otr_stage();
  });
}

static void action_event(void*, const ReArcExtensionActionEvent* e) {
  printf("OTR action event kind=%u profile=%llu tab=%llu ext=%s popup=%llu size=%dx%d\n", e->kind, e->profile_id, e->tab_id,
         e->extension_id, e->popup_tab_id, e->width, e->height);
  if (otr_profile && e->profile_id == otr_profile) ++otr_action_events;
  if (e->kind == 3) {
    // The resize names the tab the popup was opened for: the off-the-record one.
    assert(e->tab_id == otr_tab && e->popup_tab_id == popup_tab && std::string(e->extension_id) == act_id);
    popup_width = e->width;
    popup_height = e->height;
    ++popup_resizes;
    assert(ReArcViewResize(popup_tab, popup_lease.attachment_id, e->width, e->height, 1) == REARC_OK);
  }
}

static void event(void*, const ReArcTabEvent* e) {
  assert(!e->is_crashed);
  if (popup_tab && e->tab_id == popup_tab) {
    if (e->kind == 0) {
      printf("OTR popup created disposition=%u opener=%llu profile=%llu\n", e->disposition, e->opener_tab_id, e->profile_id);
      assert(e->disposition == 3 && e->opener_tab_id == otr_tab);
      // A spanning-mode extension's popup runs in the original profile, as Chrome's does.
      assert(e->profile_id == profile || e->profile_id == otr_profile);
      popup_profile = e->profile_id;
      popup_created = true;
      assert(ReArcViewAttach(popup_tab, 1, 100, 100, 1, &popup_lease) == REARC_OK);
      [window.contentView addSubview:(__bridge NSView*)popup_lease.native_view];
      assert(ReArcViewSetVisible(popup_tab, popup_lease.attachment_id, true) == REARC_OK);
    }
    if (e->kind == 1 && (e->changes & 2)) {
      printf("OTR popup title %s\n", e->title);
      if (std::string(e->title) == "popup:1") popup_titled = true;
    }
    if (e->kind == 2) {
      printf("OTR popup closed reason=%u\n", e->closed_reason);
      assert(popup_created && e->closed_reason == 1);
      popup_closed = true;
      later(0.2, finish_popup);
    }
    return;
  }
  static std::map<uint64_t, bool> committed;
  if (e->kind == 3 && e->is_main_frame && !e->is_same_document) committed[e->tab_id] = true;
  if (e->kind == 1 && (e->changes & 4) && !e->is_loading && committed[e->tab_id]) loaded[e->tab_id] = true;
}

static void ready(void*, uint64_t p) {
  profile = p;
  assert(ReArcEngineABIMinorVersion() >= 33 && ReArcEngineHasFeature("extension_actions") &&
         ReArcEngineHasFeature("profile_off_the_record"));
  ReArcEngineSetExtensionActionCallback(action_event, nullptr);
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
  assert(ReArcTabCreate(profile, 1, (base + "/ext").c_str(), &tab) == REARC_OK);
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  after([] { return loaded[tab]; }, [] { ids_stage(); });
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
