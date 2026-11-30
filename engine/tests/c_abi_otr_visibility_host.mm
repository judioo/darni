#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <unistd.h>
#include <functional>
#include <map>
#include <string>
#include <vector>

// What extensions see of a private window (security PW-T1,
// MERGE-dbdb0c55..70379617). The shell reports a private window to the
// engine as an extension window of its own, focused while it has the
// keyboard (ABI 1.36, ReArcTabSetExtensionWindow). The engine must show it
// only to an extension that is allowed in Incognito.
//
// run_c_abi.py loads two copies of one local unpacked "watcher" fixture with
// --load-extension: both have the tabs permission, log every tabs.onCreated,
// onUpdated and onActivated they receive, and on a click on their action
// write what tabs.query({}), windows.getAll({populate:true}),
// windows.getCurrent(), windows.getLastFocused() and tabs.get(<the private
// tab's id>) give them
// into the clicked (normal) tab, where the host reads it. One is then allowed
// in Incognito (its switch on chrome://extensions, pressed through the page's
// accessibility tree as in the otr_actions host); the other is not.
//
// The host, as the shell: a normal tab in window 1; then a private window,
// window 2, with two off-the-record tabs, the first on a page with a known
// URL and title, and window 2 focused. The private page navigates once more
// and the window's other tab is made active and back, so there are tab events
// to receive.
//
// Not allowed: no off-the-record tab, no window 2, the private URL and title
// nowhere in what it was given; tabs.get of the private tab fails; no event
// for either private tab; no window of its own is focused. Its current window
// is the browser window, with the browser window's tab.
// Allowed: the private tab with its URL and title, window 2 as an incognito,
// focused window holding it; tabs.get succeeds; onUpdated with the URL and
// onActivated for the private tabs.
//
// The current window (engine tab/110, feature
// extension_current_window_incognito; before it the engine took it from the
// extension's own, original profile, so an allowed extension asked from a
// focused private window was given the browser window's tab):
// - The private window focused. The allowed watcher's service worker, clicked
//   in the normal tab and then in the private tab itself, as from the private
//   window's toolbar: tabs.query({active:true,currentWindow:true}) and
//   {lastFocusedWindow:true} give the private tab, windows.getCurrent and
//   windows.getLastFocused the private window.
// - Its popup, opened on the private tab: the same.
// - The keyboard goes to the browser window. The popup, opened on the private
//   tab again: its current window is still the private window (a popup's
//   window is its tab's) and the last focused one is the browser window. The
//   service worker, which has no window: the browser window for both.
// - Outside private windows: a third window of the browser's own profile,
//   not focused, as a Little Darni window or another space is to the engine.
//   The watcher that is not allowed in Incognito, clicked there: its service
//   worker's current window is the focused browser window; its popup's is the
//   third window, with that window's tab. Nothing off-the-record in either.
//
// Last, a private page's own window.close(): the tab closes with reason 1
// (page), which the shell takes as the row's end.
//
// Nothing is shown: a borderless window far off every screen, transparent,
// ordered behind, in a process with no Dock tile or menu bar. On a release
// engine REARC_OTR_SKIP_SHUTDOWN=1 leaves without ReArcEngineShutdown (see
// c_abi_otr_actions_host.mm).

static uint64_t profile, tab, ext_tab, otr_profile, private_tab, other_private_tab, third_tab;
static NSWindow* window;
static ReArcAttachment lease{}, private_lease{};
static std::string base, allowed_id, blind_id;
static bool stopped;
static std::map<uint64_t, bool> loaded;
static std::map<uint64_t, uint32_t> closed_reason;
static const int kNormalWindow = 1, kPrivateWindow = 2, kThirdWindow = 3;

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
    if (s) printf("VIS eval status=%d %s\n", s, error ? error : "");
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
    if (tries % 10 == 0) printf("VIS waiting for the %s toggle (%d accessibility nodes so far)\n", wanted_toggle.UTF8String, seen);
    assert(tries < 150);
    later(0.2, [allowed, then, tries] { press_when_found(allowed, then, tries + 1); });
    return;
  }
  printf("VIS toggle \"%s\" role=%s on=%d, wanted %d\n", (ax_string(toggle, @selector(accessibilityLabel)) ?: @"").UTF8String,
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
      printf("VIS chrome://extensions shows Allow in Incognito %s for %s\n", on ? "on" : "off", id.c_str());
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
    puts("VIS Developer mode on");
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
  printf("VIS %s: %zu action(s)\n", what, list.size());
  for (const auto& a : list)
    printf("VIS   id=%s name=%s title=%s visible=%d popup=%d icon=%zu\n", a.id.c_str(), a.name.c_str(), a.title.c_str(), a.visible, a.popup, a.icon);
}

static void finish() {
  if (getenv("REARC_OTR_SKIP_SHUTDOWN")) {
    puts("VIS shutdown not run (REARC_OTR_SKIP_SHUTDOWN: a release engine with --load-extension ends in Chromium's teardown watchdog)");
    puts("OTR VISIBILITY PASS");
    fflush(stdout);
    _exit(0);
  }
  // The private session ends first, as the shell ends it when its last window closes.
  assert(ReArcProfileClose(otr_profile, true, [](void*, ReArcStatus s, bool cancelled) {
    assert(s == REARC_OK && !cancelled);
    assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) {
      assert(s == REARC_OK && !c);
      ReArcViewRelease(private_lease.native_view);
      ReArcViewRelease(lease.native_view);
      stopped = true;
      puts("OTR VISIBILITY PASS");
    }, nullptr) == REARC_OK);
  }, nullptr) == REARC_OK);
}

static NSString* const kPrivatePath = @"/pwt1/private";
static NSString* const kPrivateTitle = @"PWT1 private page title";
static int32_t private_ext_id, other_ext_id, normal_ext_id, third_ext_id;
static uint64_t popup_tab;

// A page's own window.close() in a private tab: the engine closes the tab and says the page did it.
static ReArcAttachment other_lease{};
static void window_close_stage() {
  // On screen for the engine, as the tab a person is looking at when its page closes itself.
  assert(ReArcViewAttach(other_private_tab, 1, 400, 300, 1, &other_lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)other_lease.native_view];
  assert(ReArcViewSetVisible(other_private_tab, other_lease.attachment_id, true) == REARC_OK);
  later(1, [] {
    evaluate(other_private_tab, "(setTimeout(() => window.close(), 100), 'history ' + history.length + ' opener ' + !!window.opener)", [](std::string state) {
      printf("VIS window.close() asked in a private tab (%s)\n", state.c_str());
      after([] { return closed_reason.contains(other_private_tab); }, [] {
        printf("VIS window.close() in a private tab: tab closed, reason %u\n", closed_reason[other_private_tab]);
        assert(closed_reason[other_private_tab] == 1);
        ReArcExtensionTabState state{};
        assert(ReArcTabGetExtensionState(other_private_tab, &state) != REARC_OK);
        puts("VIS a private page's own window.close() closes its tab with reason 1 (page) PASS");
        finish();
      });
    });
  });
}

// A window as the watchers report one: {id, incognito, focused}, or {error}.
static NSString* window_text(NSDictionary* w) {
  return w[@"error"] ? [NSString stringWithFormat:@"none (%@)", w[@"error"]]
      : [NSString stringWithFormat:@"window %@ incognito=%d focused=%d", w[@"id"], [w[@"incognito"] boolValue], [w[@"focused"] boolValue]];
}
static bool is_window(NSDictionary* w, int id, bool incognito, bool focused) {
  return [w isKindOfClass:NSDictionary.class] && !w[@"error"] && [w[@"id"] intValue] == id &&
         [w[@"incognito"] boolValue] == incognito && [w[@"focused"] boolValue] == focused;
}
static bool is_only_tab(NSArray* tabs, int id) {
  return [tabs isKindOfClass:NSArray.class] && tabs.count == 1 && [tabs[0][@"id"] intValue] == id;
}
static const char* tabs_text(NSArray* tabs) {
  if (!tabs.count) return "nothing";
  return [NSString stringWithFormat:@"%lu tab(s), the first tab %@ %@", (unsigned long)tabs.count, tabs[0][@"id"], tabs[0][@"url"]].UTF8String;
}

static int count(NSArray* list, BOOL (^test)(NSDictionary*)) {
  int n = 0;
  for (NSDictionary* item in list) if (test(item)) ++n;
  return n;
}
static bool is_private_id(NSDictionary* item) {
  const int id = [item[@"id"] intValue];
  return id == private_ext_id || id == other_ext_id;
}
// What one watcher was given. `raw` is its whole report as text: the private page's URL and
// title are looked for anywhere in it.
static void check_report(NSString* raw, bool allowed) {
  NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  assert([r isKindOfClass:NSDictionary.class]);
  NSArray* tabs = r[@"tabs"];
  NSArray* windows = r[@"windows"];
  NSArray* events = r[@"events"];
  NSDictionary* get = r[@"get"];
  NSDictionary* focused = r[@"lastFocused"];
  NSDictionary* current = r[@"current"];
  const int incognito_tabs = count(tabs, ^BOOL(NSDictionary* t) { return [t[@"incognito"] boolValue]; });
  const int private_tabs = count(tabs, ^BOOL(NSDictionary* t) { return is_private_id(t); });
  const int incognito_windows = count(windows, ^BOOL(NSDictionary* w) { return [w[@"incognito"] boolValue]; });
  const int windows_with_private = count(windows, ^BOOL(NSDictionary* w) {
    return count(w[@"tabs"], ^BOOL(NSDictionary* t) { return is_private_id(t); }) > 0;
  });
  const int updated = count(events, ^BOOL(NSDictionary* e) { return [e[@"type"] isEqual:@"updated"] && is_private_id(e); });
  const int activated = count(events, ^BOOL(NSDictionary* e) { return [e[@"type"] isEqual:@"activated"] && is_private_id(e); });
  const int created = count(events, ^BOOL(NSDictionary* e) { return [e[@"type"] isEqual:@"created"] && is_private_id(e); });
  const bool names_url = [raw containsString:kPrivatePath];
  const bool names_title = [raw containsString:kPrivateTitle];
  const bool get_ok = [get[@"ok"] boolValue];
  NSString* focus = focused[@"error"] ? [NSString stringWithFormat:@"none (%@)", focused[@"error"]]
      : [NSString stringWithFormat:@"window %@ incognito=%d focused=%d", focused[@"id"], [focused[@"incognito"] boolValue], [focused[@"focused"] boolValue]];
  const char* who = allowed ? "allowed in Incognito" : "NOT allowed in Incognito";
  printf("VIS extension %s (isAllowedIncognitoAccess=%d):\n", who, [r[@"allowed"] boolValue]);
  printf("VIS   tabs.query({}): %lu tab(s), %d off-the-record, %d of the private window's\n", (unsigned long)tabs.count, incognito_tabs, private_tabs);
  printf("VIS   windows.getAll({populate:true}): %lu window(s), %d incognito, %d holding a private tab\n", (unsigned long)windows.count,
         incognito_windows, windows_with_private);
  printf("VIS   tabs.get(%d): %s\n", private_ext_id,
         get_ok ? [NSString stringWithFormat:@"ok, url %@ title %@", get[@"url"], get[@"title"]].UTF8String
                : [NSString stringWithFormat:@"failed: %@", get[@"error"]].UTF8String);
  printf("VIS   events for the private tabs: %d onUpdated, %d onActivated, %d onCreated (of %lu events in all)\n", updated, activated, created,
         (unsigned long)events.count);
  printf("VIS   windows.getLastFocused(): %s\n", focus.UTF8String);
  printf("VIS   windows.getCurrent(): %s\n", window_text(current).UTF8String);
  NSArray* active_current = r[@"activeCurrent"];
  NSArray* active_last = r[@"activeLastFocused"];
  const int current_private = count(active_current, ^BOOL(NSDictionary* t) { return is_private_id(t); });
  const int last_private = count(active_last, ^BOOL(NSDictionary* t) { return is_private_id(t); });
  printf("VIS   tabs.query({active:true,currentWindow:true}): %lu tab(s), %d private; {active:true,lastFocusedWindow:true}: %lu tab(s), %d private\n",
         (unsigned long)active_current.count, current_private, (unsigned long)active_last.count, last_private);
  printf("VIS   the private page's URL in the report: %s; its title: %s\n", names_url ? "yes" : "no", names_title ? "yes" : "no");
  if (allowed) {
    assert([r[@"allowed"] boolValue]);
    assert(private_tabs == 2 && incognito_tabs == 2);
    assert(count(tabs, ^BOOL(NSDictionary* t) {
      return [t[@"id"] intValue] == private_ext_id && [t[@"url"] containsString:kPrivatePath] && [t[@"title"] isEqual:kPrivateTitle] &&
             [t[@"incognito"] boolValue] && [t[@"active"] boolValue];
    }) == 1);
    assert(incognito_windows == 1 && windows_with_private == 1);
    assert(count(windows, ^BOOL(NSDictionary* w) {
      return [w[@"incognito"] boolValue] && [w[@"focused"] boolValue] && [(NSArray*)w[@"tabs"] count] == 2;
    }) == 1);
    assert(get_ok && [get[@"url"] containsString:kPrivatePath] && [get[@"title"] isEqual:kPrivateTitle] && [get[@"incognito"] boolValue]);
    assert(count(events, ^BOOL(NSDictionary* e) {
      return [e[@"type"] isEqual:@"updated"] && [e[@"id"] intValue] == private_ext_id && [e[@"url"] containsString:kPrivatePath];
    }) >= 1);
    assert(activated >= 1);
    // The private window is the focused one: the active tab of the last focused window is the private tab.
    assert(active_last.count == 1 && last_private == 1 && [active_last[0][@"id"] intValue] == private_ext_id);
    // tab/110: and it is this extension's current window, for its service worker (which has no window of its own) too.
    assert(is_only_tab(active_current, private_ext_id) && [active_current[0][@"url"] containsString:kPrivatePath]);
    assert(is_window(focused, kPrivateWindow, true, true));
    assert(is_window(current, kPrivateWindow, true, true));
    puts("VIS an extension allowed in Incognito sees the private window: its tabs, URL and title, tabs.get, onUpdated and onActivated, and its tab as the last focused window's PASS");
    puts("VIS the focused private window is the allowed extension's current and last focused window: currentWindow, windows.getCurrent, windows.getLastFocused PASS");
  } else {
    assert(![r[@"allowed"] boolValue]);
    assert(private_tabs == 0 && incognito_tabs == 0);
    assert(incognito_windows == 0 && windows_with_private == 0 && windows.count == 1);
    assert(!get_ok);
    assert(updated == 0 && activated == 0 && created == 0);
    assert(count(events, ^BOOL(NSDictionary* e) { return [e[@"incognito"] boolValue]; }) == 0);
    assert(!names_url && !names_title);
    assert(current_private == 0 && last_private == 0);
    // Its own window is not the focused one while the private window has the keyboard, and nothing says which is.
    assert(focused[@"error"] || (![focused[@"incognito"] boolValue] && ![focused[@"focused"] boolValue]));
    // Its current window is the browser window, with the browser window's tab, whatever has the keyboard.
    assert(is_only_tab(active_current, normal_ext_id) && ![active_current[0][@"incognito"] boolValue]);
    assert(is_window(current, kNormalWindow, false, false));
    assert(focused[@"error"] || [focused[@"id"] intValue] == kNormalWindow);
    puts("VIS an extension not allowed in Incognito gets no private tab, window, URL or title, tabs.get fails, and no tab event reaches it PASS");
  }
}

// The watcher's report, once its click handler has written it into the normal tab.
static void read_report(uint64_t from, std::string key, std::function<void(NSString*)> then, int tries = 0) {
  const std::string source = "document.documentElement.dataset." + key + " || ''";
  evaluate(from, source.c_str(), [from, key, then, tries](std::string json) {
    NSString* text = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()]
                                                    options:NSJSONReadingFragmentsAllowed error:nil];
    if (![text isKindOfClass:NSString.class] || !text.length) {
      assert(tries < 100);
      later(0.2, [from, key, then, tries] { read_report(from, key, then, tries + 1); });
      return;
    }
    then(text);
  });
}
static void click(uint64_t on, const std::string& id) {
  uint32_t result = 9;
  uint64_t popup = 9;
  assert(ReArcTabRunExtensionAction(on, id.c_str(), &result, &popup) == REARC_OK && result == 0 && popup == 0);
}
static NSDictionary* parse(NSString* raw) {
  NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  assert([r isKindOfClass:NSDictionary.class]);
  return r;
}
static void forget_report(uint64_t from, std::string key, std::function<void()> then) {
  const std::string source = "(delete document.documentElement.dataset." + key + ", 'forgotten')";
  evaluate(from, source.c_str(), [then](std::string) { then(); });
}
// A watcher's popup, opened on a tab as from that window's toolbar (its service worker gave the
// tab a popup when it was clicked there). It is not shown: its page runs in a registry tab the
// host never attaches, and the host closes it once it has reported into the tab.
static void run_popup(uint64_t on, const std::string& id, std::string key, std::function<void(NSDictionary*)> then) {
  forget_report(on, key, [on, id, key, then] {
    uint32_t result = 9;
    popup_tab = 0;
    const ReArcStatus status = ReArcTabRunExtensionAction(on, id.c_str(), &result, &popup_tab);
    printf("VIS action of %s run in tab %llu: status %d result %u popup tab %llu\n", id.c_str(), on, status, result, popup_tab);
    assert(status == REARC_OK && result == 1 && popup_tab && popup_tab != on);
    read_report(on, key, [then](NSString* raw) {
      NSDictionary* r = parse(raw);
      assert([r[@"from"] isEqual:@"popup"]);
      static std::function<void()> closed;
      closed = [then, r] { then(r); };
      assert(ReArcTabClose(popup_tab, true, [](void*, ReArcStatus s, bool) {
        assert(s == REARC_OK);
        auto done = std::move(closed);
        done();
      }, nullptr) == REARC_OK);
    });
  });
}
static void print_current(const char* who, NSDictionary* r) {
  printf("VIS %s:\n", who);
  printf("VIS   windows.getCurrent(): %s\n", window_text(r[@"current"]).UTF8String);
  printf("VIS   windows.getLastFocused(): %s\n", window_text(r[@"lastFocused"]).UTF8String);
  printf("VIS   tabs.query({active:true,currentWindow:true}): %s\n", tabs_text(r[@"activeCurrent"]));
  printf("VIS   tabs.query({active:true,lastFocusedWindow:true}): %s\n", tabs_text(r[@"activeLastFocused"]));
}
static void set_window(uint64_t id, int window_id, bool active, bool focused);
static bool none_incognito(NSDictionary* r) {
  for (NSString* key in @[@"current", @"lastFocused"]) if ([r[key][@"incognito"] boolValue]) return false;
  for (NSString* key in @[@"activeCurrent", @"activeLastFocused"])
    for (NSDictionary* t in r[key]) if ([t[@"incognito"] boolValue] || is_private_id(t)) return false;
  return true;
}
// Outside private windows: a third window of the browser's own profile, behind the focused
// browser window, as a Little Darni window or another space is to the engine. The watcher that
// is not allowed in Incognito is clicked there.
static void group_stage();
static void third_window_stage() {
  assert(ReArcTabCreate(profile, 1, (base + "/pwt1/home?popup").c_str(), &third_tab) == REARC_OK);
  set_window(third_tab, kThirdWindow, true, false);
  after([] { return loaded[third_tab]; }, [] {
    ReArcExtensionTabState third{};
    assert(ReArcTabGetExtensionState(third_tab, &third) == REARC_OK && third.window_id == kThirdWindow && third.active && !third.focused);
    third_ext_id = third.tab_id;
    click(third_tab, blind_id);
    read_report(third_tab, "pwt1Blind", [](NSString* raw) {
      NSDictionary* r = parse(raw);
      print_current("extension not allowed in Incognito, service worker, clicked in a third window behind the browser window", r);
      assert([r[@"clicked"][@"id"] intValue] == third_ext_id);
      // No window of its own: the focused one, as before tab/110.
      assert(is_window(r[@"current"], kNormalWindow, false, true) && is_window(r[@"lastFocused"], kNormalWindow, false, true));
      assert(is_only_tab(r[@"activeCurrent"], normal_ext_id) && is_only_tab(r[@"activeLastFocused"], normal_ext_id));
      assert(none_incognito(r) && ![raw containsString:kPrivatePath] && ![raw containsString:kPrivateTitle]);
      run_popup(third_tab, blind_id, "pwt1BlindPopup", [](NSDictionary* r) {
        print_current("extension not allowed in Incognito, popup on the third window's tab", r);
        // A popup's current window is its tab's window; the last focused one is where the keyboard is.
        assert(is_window(r[@"current"], kThirdWindow, false, false) && is_only_tab(r[@"activeCurrent"], third_ext_id));
        assert(is_window(r[@"lastFocused"], kNormalWindow, false, true) && is_only_tab(r[@"activeLastFocused"], normal_ext_id));
        assert(none_incognito(r));
        puts("VIS in a third window of the browser's profile a popup's current window is its tab's window and a service worker's the focused one; nothing off-the-record for an extension not allowed in Incognito PASS");
        if (ReArcEngineHasFeature("extension_tab_groups_host")) group_stage(); else window_close_stage();
      });
    });
  });
}
// tab/116 (security PRE-extension-tab-groups.md §4): a group in the private window. The allowed
// watcher groups the private tab; the host hears of it in the off-the-record profile and window 2;
// the watcher that is not allowed in Incognito sees no group and cannot read it. The browser
// window's page sends both messages (externally_connectable).
static std::vector<ReArcTabGroupEvent> group_events;
static std::function<void(NSDictionary*)> message_done;
static void message(const std::string& id, NSString* body, std::function<void(NSDictionary*)> done) {
  message_done = std::move(done);
  NSString* source = [NSString stringWithFormat:@"chrome.runtime.sendMessage('%s', %@)", id.c_str(), body];
  assert(ReArcTabEvaluateScript(tab, source.UTF8String, 1, nullptr, 20000,
      [](void*, ReArcStatus s, uint64_t, uint64_t, const char* json, const char*) {
        assert(s == REARC_OK && json);
        NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
        assert([r isKindOfClass:NSDictionary.class]);
        auto done = std::move(message_done);
        done(r);
      }, nullptr) == REARC_OK);
}
static void group_stage() {
  ReArcEngineSetTabGroupCallback([](void*, const ReArcTabGroupEvent* e) {
    printf("VIS group event kind=%u group=%d window=%d tab=%llu profile=%llu\n", e->kind, e->group_id, e->window_id, e->tab_id, e->profile_id);
    group_events.push_back(*e);
  }, nullptr);
  message(allowed_id, [NSString stringWithFormat:@"{op:'group',tabId:%d}", private_ext_id], [](NSDictionary* r) {
    printf("VIS allowed watcher groups the private tab: %s\n", [[r description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    assert([r[@"ok"] boolValue]);
    const int group = [r[@"value"] intValue];
    after([] { return group_events.size() >= 2; }, [group] {
      assert(group_events[0].kind == 0 && group_events[0].group_id == group && group_events[0].profile_id == otr_profile &&
             group_events[0].window_id == kPrivateWindow);
      assert(group_events[1].kind == 3 && group_events[1].tab_id == private_tab);
      puts("VIS tab/116: a group in the private window is told to the host in the off-the-record profile and the private window PASS");
      message(blind_id, @"{op:'groups'}", [group](NSDictionary* b) {
        assert([b[@"ok"] boolValue] && [b[@"value"] count] == 0);
        message(blind_id, [NSString stringWithFormat:@"{op:'get',groupId:%d}", group], [group](NSDictionary* g) {
          assert(![g[@"ok"] boolValue]);
          message(allowed_id, @"{op:'groups'}", [group](NSDictionary* a) {
            assert([a[@"ok"] boolValue]);
            bool seen = false;
            for (NSDictionary* x in a[@"value"]) seen = seen || [x[@"id"] intValue] == group;
            assert(seen);
            puts("VIS tab/116: an extension not allowed in Incognito sees no private window's group and cannot read it; the allowed one does PASS");
            message(allowed_id, [NSString stringWithFormat:@"{op:'ungroup',tabId:%d}", private_ext_id], [](NSDictionary* u) {
              assert([u[@"ok"] boolValue]);
              after([] { return group_events.size() >= 4; }, [] {
                assert(group_events[2].kind == 4 && group_events[3].kind == 2);
                ReArcEngineSetTabGroupCallback(nullptr, nullptr);
                window_close_stage();
              });
            });
          });
        });
      });
    });
  });
}
// The keyboard in the browser window, the private window open behind it.
static void behind_stage() {
  set_window(tab, kNormalWindow, true, true);
  set_window(private_tab, kPrivateWindow, true, false);
  set_window(other_private_tab, kPrivateWindow, false, false);
  ReArcExtensionTabState normal{}, state{};
  assert(ReArcTabGetExtensionState(tab, &normal) == REARC_OK && ReArcTabGetExtensionState(private_tab, &state) == REARC_OK);
  assert(normal.focused && normal.active && !state.focused && state.active && state.window_id == kPrivateWindow);
  run_popup(private_tab, allowed_id, "pwt1AllowedPopup", [](NSDictionary* r) {
    print_current("allowed extension's popup on the private tab, the browser window focused", r);
    // A popup's current window is its tab's window, as in Chrome; the last focused one is where the keyboard is.
    assert(is_window(r[@"current"], kPrivateWindow, true, false));
    assert(is_only_tab(r[@"activeCurrent"], private_ext_id));
    assert(is_window(r[@"lastFocused"], kNormalWindow, false, true));
    assert(is_only_tab(r[@"activeLastFocused"], normal_ext_id));
    puts("VIS a popup opened on the private tab keeps the private window as its current window while the browser window is focused PASS");
    forget_report(tab, "pwt1Allowed", [] {
      click(tab, allowed_id);
      read_report(tab, "pwt1Allowed", [](NSString* raw) {
        NSDictionary* r = parse(raw);
        print_current("allowed extension's service worker, the browser window focused", r);
        // No window of its own: the focused one, which is the browser window now. Not the private window for good.
        assert(is_window(r[@"current"], kNormalWindow, false, true) && is_window(r[@"lastFocused"], kNormalWindow, false, true));
        assert(is_only_tab(r[@"activeCurrent"], normal_ext_id) && is_only_tab(r[@"activeLastFocused"], normal_ext_id));
        puts("VIS the allowed extension's service worker follows the focus back to the browser window PASS");
        third_window_stage();
      });
    });
  });
}
static void popup_stage() {
  run_popup(private_tab, allowed_id, "pwt1AllowedPopup", [](NSDictionary* r) {
    print_current("allowed extension's popup on the private tab, the private window focused", r);
    assert(is_window(r[@"current"], kPrivateWindow, true, true) && is_window(r[@"lastFocused"], kPrivateWindow, true, true));
    assert(is_only_tab(r[@"activeCurrent"], private_ext_id) && [r[@"activeCurrent"][0][@"url"] containsString:kPrivatePath]);
    assert(is_only_tab(r[@"activeLastFocused"], private_ext_id));
    puts("VIS a popup opened on the private tab has the private window as its current and last focused window, and its tab as the active one PASS");
    behind_stage();
  });
}
// The allowed watcher clicked in the private tab, as from the private window's toolbar.
static void private_click_stage() {
  uint32_t result = 9;
  uint64_t popup = 9;
  assert(ReArcTabRunExtensionAction(private_tab, blind_id.c_str(), &result, &popup) == REARC_NOT_FOUND);
  click(private_tab, allowed_id);
  read_report(private_tab, "pwt1Allowed", [](NSString* raw) {
    NSDictionary* r = parse(raw);
    NSDictionary* clicked = r[@"clicked"];
    NSArray* current = r[@"activeCurrent"];
    NSArray* last = r[@"activeLastFocused"];
    printf("VIS allowed extension clicked in the private tab: onClicked tab %d incognito=%d url %s\n", [clicked[@"id"] intValue],
           [clicked[@"incognito"] boolValue], [clicked[@"url"] UTF8String]);
    print_current("allowed extension's service worker, clicked in the private tab, the private window focused", r);
    assert([clicked[@"id"] intValue] == private_ext_id && [clicked[@"incognito"] boolValue] && [clicked[@"url"] containsString:kPrivatePath]);
    assert(last.count == 1 && [last[0][@"id"] intValue] == private_ext_id);
    puts("VIS a click in the private tab hands the extension the private tab, and the last focused window's active tab is it PASS");
    // tab/110: before it these three named the browser window and its tab.
    assert(is_only_tab(current, private_ext_id) && [current[0][@"url"] containsString:kPrivatePath]);
    assert(is_window(r[@"current"], kPrivateWindow, true, true) && is_window(r[@"lastFocused"], kPrivateWindow, true, true));
    puts("VIS clicked in the private tab, the allowed extension's current window is the private window and its active tab the private tab PASS");
    popup_stage();
  });
}
static void report_stage() {
  click(tab, blind_id);
  read_report(tab, "pwt1Blind", [](NSString* blind) {
    check_report(blind, false);
    click(tab, allowed_id);
    read_report(tab, "pwt1Allowed", [](NSString* allowed) {
      check_report(allowed, true);
      private_click_stage();
    });
  });
}

static void set_window(uint64_t id, int window_id, bool active, bool focused) {
  const ReArcStatus status = ReArcTabSetExtensionWindow(id, window_id, active, focused);
  if (status != REARC_OK) printf("VIS ReArcTabSetExtensionWindow(%llu, %d, %d, %d) -> %d\n", id, window_id, active, focused, status);
  assert(status == REARC_OK);
}

// Tab events to receive: the private page navigates again, and the private window's other tab is made active and back.
static void events_stage() {
  loaded[private_tab] = false;
  assert(ReArcTabNavigate(private_tab, (base + "/pwt1/private?again").c_str(), 0) == REARC_OK);
  after([] { return loaded[private_tab]; }, [] {
    set_window(other_private_tab, kPrivateWindow, true, true);
    later(0.5, [] {
      set_window(private_tab, kPrivateWindow, true, true);
      later(0.5, [] {
        ReArcExtensionTabState state{}, other{};
        assert(ReArcTabGetExtensionState(private_tab, &state) == REARC_OK && ReArcTabGetExtensionState(other_private_tab, &other) == REARC_OK);
        printf("VIS private tab: extension tab %d in window %d active=%d focused=%d; the window's other tab: %d active=%d\n", state.tab_id,
               state.window_id, state.active, state.focused, other.tab_id, other.active);
        assert(state.window_id == kPrivateWindow && state.active && state.focused && other.window_id == kPrivateWindow && !other.active);
        private_ext_id = state.tab_id;
        other_ext_id = other.tab_id;
        ReArcExtensionTabState normal{};
        assert(ReArcTabGetExtensionState(tab, &normal) == REARC_OK && normal.window_id == kNormalWindow && normal.active && !normal.focused);
        normal_ext_id = normal.tab_id;
        // The watchers read the private tab's id from the clicked tab's address.
        loaded[tab] = false;
        assert(ReArcTabNavigate(tab, (base + "/pwt1/home?probe=" + std::to_string(private_ext_id)).c_str(), 0) == REARC_OK);
        after([] { return loaded[tab]; }, [] { later(1, report_stage); });
      });
    });
  });
}

// The private window, as the shell reports it: a window of its own, focused.
static void private_stage() {
  assert(ReArcProfileCreateOffTheRecord(profile, [](void*, ReArcStatus s, uint64_t id, bool otr) {
    assert(s == REARC_OK && otr);
    otr_profile = id;
    assert(ReArcTabCreate(otr_profile, 2, (base + "/pwt1/private").c_str(), &private_tab) == REARC_OK);
    assert(ReArcViewAttach(private_tab, 1, 400, 300, 1, &private_lease) == REARC_OK);
    [window.contentView addSubview:(__bridge NSView*)private_lease.native_view];
    assert(ReArcViewSetVisible(private_tab, private_lease.attachment_id, true) == REARC_OK);
    assert(ReArcTabCreate(otr_profile, 2, (base + "/pwt1/home?second").c_str(), &other_private_tab) == REARC_OK);
    // The keyboard is in the private window: the browser window's space is not focused.
    set_window(tab, kNormalWindow, true, false);
    set_window(private_tab, kPrivateWindow, true, true);
    set_window(other_private_tab, kPrivateWindow, false, true);
    after([] { return loaded[private_tab] && loaded[other_private_tab]; }, [] { later(0.5, events_stage); });
  }, nullptr) == REARC_OK);
}

// The normal tab's list gives the watchers' IDs.
static void ids_stage(int tries = 0) {
  query_actions(tab, profile, [tries](std::vector<Action> list) {
    for (const auto& a : list) {
      if (a.name == "ReArc PW-T1 watcher, allowed in Incognito") allowed_id = a.id;
      if (a.name == "ReArc PW-T1 watcher, not allowed in Incognito") blind_id = a.id;
    }
    if ((allowed_id.empty() || blind_id.empty()) && tries < 100) { later(0.2, [tries] { ids_stage(tries + 1); }); return; }
    print("normal tab", list);
    assert(!allowed_id.empty() && !blind_id.empty());
    set_developer_mode([] { set_incognito(allowed_id, true, [] { private_stage(); }); });
  });
}

static void event(void*, const ReArcTabEvent* e) {
  assert(!e->is_crashed);
  if (e->kind == 2) closed_reason[e->tab_id] = e->closed_reason;
  static std::map<uint64_t, bool> committed;
  if (e->kind == 3 && e->is_main_frame && !e->is_same_document) committed[e->tab_id] = true;
  if (e->kind == 1 && (e->changes & 4) && !e->is_loading && committed[e->tab_id]) loaded[e->tab_id] = true;
}

static void ready(void*, uint64_t p) {
  profile = p;
  assert(ReArcEngineABIMinorVersion() >= 36 && ReArcEngineHasFeature("extension_actions") &&
         ReArcEngineHasFeature("extension_windows") && ReArcEngineHasFeature("profile_off_the_record"));
  // The current-window checks need engine tab/110 (bridge 0.91.0). An engine without it gives an
  // allowed extension the browser window's tab from a focused private window.
  if (!ReArcEngineHasFeature("extension_current_window_incognito"))
    puts("VIS this engine has no extension_current_window_incognito (tab/110): the current-window checks cannot pass on it");
  assert(ReArcEngineHasFeature("extension_current_window_incognito"));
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
  assert(ReArcTabCreate(profile, 1, (base + "/pwt1/home").c_str(), &tab) == REARC_OK);
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  set_window(tab, kNormalWindow, true, true);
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
