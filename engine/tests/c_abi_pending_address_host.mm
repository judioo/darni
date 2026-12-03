// pending_address (security, 2026-12-03): the address the engine tells the host for a tab
// while a load has started and has not committed.
//
// The iOS app showed, and saved, the address of a load a page had started before the other
// site answered, so a page could put another site's name over its own content. The rule is
// Chrome's pending-entry rule: a load the page starts (a link, a script, a form, a redirect)
// keeps the committed address until it commits; a load the person starts (a typed address) may
// show its target at once.
//
// The host's address for a tab comes from tab events only (kind 0 created, 1 updated with the
// URL bit, 3 committed; ChromiumEngine.handle). This host opens page A of the first site
// (127.0.0.1) in a tab nobody sees, lets the page (or itself) start a load of the other site
// (localhost) that answers after four seconds, and writes down every event until that load
// commits (run_c_abi.py, PENDING_ADDRESS_PAGE).
//
// Loads the page starts, each in its own tab. No event before the commit may name the other
// site, except the "failed" event of an aborted load, which carries that load's own address and
// which the host never shows:
//   script    location.href
//   link      a click on a link
//   form      a form sent to the other site
//   redirect  a link to the page's own site, which redirects to the other one
//   push      location.href, then history.pushState while the load is pending: a same-document
//             commit, after which the bridge sends the tab's address again
//   twice     location.href twice: the first load is aborted while the second is pending, and
//             the bridge sends the tab's address again
//
// Loads the host starts (ReArcTabNavigate). To Chromium both transitions are loads of the
// browser's own, whose pending entry is its visible URL at once. These cases fail nothing: they
// print what the engine sends, which is what the shell's own rule for them rests on.
//   typed       transition 0 (an address the person typed) while page A keeps calling
//               history.pushState: each is a new entry, and Chromium then drops the pending
//               entry, so the address sent is page A's
//   pagelink    transition 1 (a page's link the shell loads) while page A keeps calling
//               history.replaceState: Chromium keeps the pending entry, so the address sent
//               names the link before it commits. The shell must keep the committed address
//               itself for a link in a tab that shows a page (ChromiumEngine.loadPageLink,
//               PendingLoadTracker.keepsShownAddress)
//   typedasked, linkasked
//               the page does nothing and the host asks for the tab's state while the load is
//               pending (ReArcTabRefreshState): Chromium's visible URL then
//
// A new tab the page opens (window.open on a click). Chrome shows a pending load the page
// started only in a new tab with no committed page, and takes it back when the opener touches
// the new tab's document, since the opener's content then shows under it. The bridge could not
// pass that on (its NavigationStateChanged is silent), so the engine must never name the other
// site for such a tab in the first place:
//   popup      window.open of the other site, then document.write into the new tab (which
//              aborts the load)
//   popup2     window.open, a second location change (the first load is aborted, so the bridge
//              sends the new tab's address), then document.write
//   popup3     window.open of an address of the other site that answers 204: the load ends
//              with no page while nobody has touched the tab; then document.write
// After the write the host asks for the new tab's state (ReArcTabRefreshState) to read
// Chromium's visible URL then. REARC_PENDING_ADDRESS_REPORT=1 prints what these cases find and
// fails nothing.
//
// Nothing appears on screen and no input is sent to the system: the tabs of the first cases
// are never attached to a view; the popup cases use a window ordered in off every screen,
// transparent and deaf to the mouse, and the click is an NSEvent handed to the page's view
// inside this process.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

struct How {
  const char* name;
  bool page_started;  // false: the host starts the load
  uint32_t transition;
  bool popup = false;  // the page opens a new tab on a click
};
static const How kHows[] = {
    {"script", true, 0},   {"link", true, 0},  {"form", true, 0},  {"redirect", true, 0},
    {"push", true, 0},     {"twice", true, 0}, {"typed", false, 0}, {"pagelink", false, 1},
    {"typedasked", false, 0}, {"linkasked", false, 1},
    {"popup", true, 0, true}, {"popup2", true, 0, true}, {"popup3", true, 0, true},
};
static const size_t kHowCount = sizeof(kHows) / sizeof(kHows[0]);

static uint64_t profile, tab;
static size_t how_index;
static uint64_t generation;  // one per tab, so a watchdog of an earlier tab does nothing
static bool stopped;
static std::string port;
static NSDate* started;

// What the events of the current tab showed between page A's commit and the other site's.
static bool a_committed, b_committed, host_load_started;
static int addresses_sent;        // created/updated/discard events that carried the tab's address
static int named_other_site;      // of those, how many named the other site
static int same_document_commits;
static int aborted_loads;
static std::string last_address;
// The host asked for the tab's state while its own load was pending (typedasked, linkasked).
static bool asked_state;
static std::string address_when_asked;

// The popup cases.
static NSWindow* window;
static ReArcAttachment lease{};
static uint64_t popup;
static bool clicked, written, asked_after_write, popup_committed;
static bool report_only;
static std::vector<std::string> before_write, after_write, when_asked;

static void next();

static bool Contains(const char* text, const char* part) { return text && strstr(text, part); }
static bool NamesOtherSite(const char* url) { return Contains(url, "://localhost:"); }

static const char* KindName(uint32_t kind) {
  static const char* names[] = {"created", "updated", "closed", "committed", "failed", "discarded", "discard-cleared"};
  return kind < 7 ? names[kind] : "?";
}

static void shutdown_done(void*, ReArcStatus s, bool c) {
  assert(s == 0 && !c);
  stopped = true;
  printf("PENDING_ADDRESS %zu loads checked, engine shut down PASS\n", kHowCount);
}

static void closed(void*, ReArcStatus s, bool c) {
  assert(s == 0 && !c);
  ++how_index;
  next();
}

static std::string Joined(const std::vector<std::string>& urls) {
  std::string all;
  for (const auto& url : urls) all += (all.empty() ? "'" : ", '") + url + "'";
  return all.empty() ? "none" : all;
}

static int NamingOtherSite(const std::vector<std::string>& urls) {
  int count = 0;
  for (const auto& url : urls) count += url.find("://localhost:") != std::string::npos;
  return count;
}

// The popup case is over: what the host was told of the new tab's address, in order.
static void finish_popup() {
  const How& how = kHows[how_index];
  printf("PENDING_ADDRESS %s: addresses sent for the new tab before the opener wrote into it: %s\n", how.name, Joined(before_write).c_str());
  printf("PENDING_ADDRESS %s: addresses sent after the write, unasked: %s\n", how.name, Joined(after_write).c_str());
  printf("PENDING_ADDRESS %s: Chromium's visible URL when asked after the write: %s; the other site's page committed: %d\n", how.name,
         Joined(when_asked).c_str(), popup_committed);
  assert(written && !when_asked.empty());
  // The engine sends a tab's address when one of its loads ends, and in these cases it has
  // never named the other site for a tab that committed nothing. If it starts to (Chromium
  // may show a pending load in a new tab nobody has touched), the bridge has no way to take
  // the address back when the opener then writes into the tab: its NavigationStateChanged is
  // silent. The shell takes no address from such a tab (PendingLoadTracker.takesEngineAddress),
  // and this case must be looked at again.
  const int named = NamingOtherSite(before_write) + NamingOtherSite(after_write);
  if (named && !popup_committed) {
    printf("PENDING_ADDRESS %s: the engine named the other site %d time(s) for a new tab that committed nothing %s\n", how.name, named,
           report_only ? "REPORTED" : "FAIL");
    assert(report_only);
  } else {
    printf("PENDING_ADDRESS %s: the engine never named the other site for the new tab, before or after its opener wrote into it PASS\n", how.name);
  }
  assert(NamingOtherSite(when_asked) == 0);
  ReArcViewRelease(lease.native_view);
  lease = {};
  const uint64_t gone = popup;
  popup = 0;
  assert(ReArcTabClose(gone, true, [](void*, ReArcStatus s, bool c) {
    assert(s == 0 && !c);
    assert(ReArcTabClose(tab, true, closed, nullptr) == 0);
  }, nullptr) == 0);
}

static void click_snapshot(void*, ReArcStatus status, uint64_t, uint64_t, uint8_t* png, size_t) {
  assert(status == REARC_OK);
  ReArcBufferFree(png);
  // The page has drawn: a click in the middle of its button, handed to its view here (no
  // system event is posted).
  NSView* view = (__bridge NSView*)lease.native_view;
  const NSPoint point = [view convertPoint:NSMakePoint(200, 150) toView:nil];
  NSView* hit = [window.contentView hitTest:point];
  assert(hit);
  for (int up = 0; up < 2; ++up) {
    NSEvent* click = [NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
                                        location:point
                                   modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:window.windowNumber
                                         context:nil
                                     eventNumber:up
                                      clickCount:1
                                        pressure:up ? 0 : 1];
    if (up) [hit mouseUp:click]; else [hit mouseDown:click];
  }
  fprintf(stderr, "PENDING_ADDRESS %s t=%4.0fms host: clicked the page's button\n", kHows[how_index].name, -started.timeIntervalSinceNow * 1000);
}

// An event of the popup cases: the opener's (`tab`) or the new tab's.
static void popup_event(const ReArcTabEvent* e) {
  const How& how = kHows[how_index];
  const bool mine = e->tab_id == tab;
  if (!mine && e->kind == 0 && !popup && e->opener_tab_id == tab) popup = e->tab_id;
  if (!mine && e->tab_id != popup) return;
  if (e->kind == 2) return;
  const bool has_url = e->kind != 1 || (e->changes & 1);
  fprintf(stderr, "PENDING_ADDRESS %s t=%4.0fms %s %-15s%s%s url=%s%s%s\n", how.name, -started.timeIntervalSinceNow * 1000,
          mine ? "opener " : "new tab", KindName(e->kind), e->kind == 3 && e->is_same_document ? " same-document" : "",
          e->kind == 4 ? (" error=" + std::to_string(e->error_code)).c_str() : "", has_url && e->url ? e->url : "-",
          e->kind == 1 && (e->changes & 4) ? (e->is_loading ? " loading" : " loaded") : "",
          e->kind == 1 && (e->changes & 2) ? (std::string(" title='") + (e->title ? e->title : "") + "'").c_str() : "");
  if (mine) {
    if (e->kind == 1 && (e->changes & 4) && !e->is_loading && !clicked && Contains(last_address.c_str(), "/pending-a")) {
      clicked = true;
      assert(ReArcTabSetExtensionWindow(tab, 1, true, true) == REARC_OK);
      assert(ReArcTabCaptureSnapshot(tab, 0, click_snapshot, nullptr) == REARC_OK);
    }
    if (e->kind == 3 && e->url) last_address = e->url;
    if (e->kind == 1 && (e->changes & 2) && Contains(e->title, "pending A wrote") && !written) {
      written = true;
      const uint64_t mine_generation = generation;
      // Chromium has had time to tell the host of the write by itself; then it is asked.
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (mine_generation != generation) return;
        assert(popup);
        asked_after_write = true;
        assert(ReArcTabRefreshState(popup) == REARC_OK);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          if (mine_generation == generation) finish_popup();
        });
      });
    }
    assert(!(e->kind == 1 && (e->changes & 2) && Contains(e->title, "could not write")));
    return;
  }
  if (e->kind == 3 && !e->is_same_document && Contains(e->url, "/pending-slow")) popup_committed = true;
  // The addresses the host would show for the new tab: created, updated with the URL bit, committed.
  if ((e->kind == 0 || e->kind == 3 || (e->kind == 1 && (e->changes & 1))) && e->url) {
    (asked_after_write ? when_asked : written ? after_write : before_write).push_back(e->url);
  }
}

static void finish() {
  const How& how = kHows[how_index];
  printf("PENDING_ADDRESS %s: before the other site committed, the engine sent the tab's address %d time(s), "
         "%d naming the other site; same-document commits %d, aborted loads %d\n",
         how.name, addresses_sent, named_other_site, same_document_commits, aborted_loads);
  if (how.page_started) {
    // The rule: a load the page starts never shows before it commits.
    assert(named_other_site == 0);
    // The cases made to have the bridge send the address while the load was pending did so.
    if (!strcmp(how.name, "push")) assert(same_document_commits >= 1 && addresses_sent >= 1);
    if (!strcmp(how.name, "twice")) assert(aborted_loads >= 1 && addresses_sent >= 1);
    printf("PENDING_ADDRESS %s: a load the page started never named the other site before it committed PASS\n", how.name);
  } else {
    printf("PENDING_ADDRESS %s: a load the host started (transition %u): unasked, the engine named the other site %d time(s) "
           "before it committed; asked while it was pending (ReArcTabRefreshState), it sent '%s'\n",
           how.name, how.transition, named_other_site, asked_state ? address_when_asked.c_str() : "(not asked)");
    // The case did what it was made for: the address was sent while the load was pending.
    if (asked_state) assert(!address_when_asked.empty());
    else assert(same_document_commits >= 1 && addresses_sent >= 1);
    printf("PENDING_ADDRESS %s REPORTED\n", how.name);
  }
  assert(ReArcTabClose(tab, true, closed, nullptr) == 0);
}

static void event(void*, const ReArcTabEvent* e) {
  if (how_index < kHowCount && kHows[how_index].popup) return popup_event(e);
  if (e->tab_id != tab || e->kind == 2) return;
  const How& how = kHows[how_index];
  const bool has_url = e->kind != 1 || (e->changes & 1);
  fprintf(stderr, "PENDING_ADDRESS %s t=%4.0fms %-15s%s%s url=%s%s\n", how.name, -started.timeIntervalSinceNow * 1000,
          KindName(e->kind), e->kind == 3 && e->is_same_document ? " same-document" : "",
          e->kind == 4 ? (" error=" + std::to_string(e->error_code)).c_str() : "", has_url && e->url ? e->url : "-",
          e->kind == 1 && (e->changes & 4) ? (e->is_loading ? " loading" : " loaded") : "");
  if (b_committed) return;
  if (!a_committed) {
    if (e->kind == 3 && !e->is_same_document && Contains(e->url, "/pending-a")) {
      a_committed = true;
      if (!how.page_started) {
        // Once the page has committed a same-document navigation or two, the load.
        const uint64_t mine = generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          if (mine != generation) return;
          const std::string other = "http://localhost:" + port + "/pending-slow?how=" + kHows[how_index].name;
          host_load_started = true;
          fprintf(stderr, "PENDING_ADDRESS %s t=%4.0fms host: ReArcTabNavigate(%s, transition %u)\n", kHows[how_index].name,
                  -started.timeIntervalSinceNow * 1000, other.c_str(), kHows[how_index].transition);
          assert(ReArcTabNavigate(tab, other.c_str(), kHows[how_index].transition) == 0);
          if (!strstr(kHows[how_index].name, "asked")) return;
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (mine != generation || b_committed) return;
            asked_state = true;
            assert(ReArcTabRefreshState(tab) == REARC_OK);
          });
        });
      }
    }
    return;
  }
  switch (e->kind) {
    case 3:
      if (!e->is_same_document && Contains(e->url, "/pending-slow")) {
        b_committed = true;
        finish();
        return;
      }
      if (e->is_same_document && (how.page_started || host_load_started)) ++same_document_commits;
      // A commit of page A's own names its own site.
      assert(!NamesOtherSite(e->url));
      break;
    case 4:
      // An aborted load's own address: the host shows nothing of it.
      if (e->error_code == -3) ++aborted_loads;
      break;
    default:
      if (has_url && asked_state && address_when_asked.empty()) {
        address_when_asked = e->url ? e->url : "";
      } else if (has_url && (how.page_started || host_load_started)) {
        ++addresses_sent;
        last_address = e->url ? e->url : "";
        if (NamesOtherSite(e->url)) ++named_other_site;
      }
  }
}

static void next() {
  if (how_index == kHowCount) {
    assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == 0);
    return;
  }
  a_committed = b_committed = host_load_started = asked_state = false;
  address_when_asked.clear();
  addresses_sent = named_other_site = same_document_commits = aborted_loads = 0;
  last_address.clear();
  started = [NSDate date];
  const uint64_t mine = ++generation;
  const std::string a = "http://127.0.0.1:" + port + "/pending-a?how=" + kHows[how_index].name;
  assert(ReArcTabCreate(profile, 1, a.c_str(), &tab) == 0);
  if (kHows[how_index].popup) {
    popup = 0;
    clicked = written = asked_after_write = popup_committed = false;
    before_write.clear();
    after_write.clear();
    when_asked.clear();
    // The opener is on a window (off every screen), so its page draws and takes the click.
    assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
    [window.contentView addSubview:(__bridge NSView*)lease.native_view];
    assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (mine != generation || b_committed) return;
    fprintf(stderr, "PENDING_ADDRESS %s: not finished in 25 s FAIL\n", kHows[how_index].name);
    exit(1);
  });
}

static void ready(void*, uint64_t p) {
  profile = p;
  port = getenv("REARC_TEST_PORT");
  report_only = getenv("REARC_PENDING_ADDRESS_REPORT") != nullptr;
  // Borderless (AppKit keeps a titled window on a screen), off every screen, transparent, deaf
  // to the mouse, never key: the bridge counts a tab on it as shown (c_abi_display_capture_host.mm).
  window = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 400, 300)
                                       styleMask:NSWindowStyleMaskBorderless
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
  window.alphaValue = 0;
  window.ignoresMouseEvents = YES;
  window.hasShadow = NO;
  window.excludedFromWindowsMenu = YES;
  window.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle |
                              NSWindowCollectionBehaviorTransient;
  assert(ReArcWindowRegister(1, (__bridge void*)window) == REARC_OK);
  [window orderBack:nil];
  assert(window.visible && !window.keyWindow && !NSApp.active);
  next();
}

int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
  // No Dock tile and no menu bar, before Chromium makes the application.
  ProcessSerialNumber process = {0, kCurrentProcess};
  TransformProcessType(&process, kProcessTransformToUIElementApplication);
  ReArcCallbacks c{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &c, nullptr) == 0);
  // A release engine drops the resolver rules without this, and would then reach the network.
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int r = ReArcEngineRun(argc, argv);
  assert(r == 0 && stopped);
  return r;
}}
