// ReArcTabDiscardAskingPage (ABI 1.84, tab/125): a discard that asks a page
// with a handler for leaving it, for the automatic tab unload (keep the back
// and forward history). Security PRE-tab-discard-asking-page.md, conditions 1
// to 3. Off screen: a borderless window at -20000, a click handed to the
// page's view (no system event), no activation.
//
// A  pagehide handler only: discarded at once (ReArcTabDiscard still refuses);
//    entries, the current index, the typed value come back; Back works.
// B  beforeunload, no user activation: a show during the ask gives
//    INVALID_STATE and no discard; asked again hidden, discarded (OK).
// C  beforeunload with user activation that sets returnValue: CANCELLED
//    twice, no dialog request reaches the host, the page stays loaded and
//    answers scripts, and the engine does not ask it again (3 s).
// D  a close during the ask: INVALID_STATE, posted before tab.closed; the
//    close asks the page again (TAB_CLOSE): its "Leave site?" request does
//    reach the host (the control of C's count), the host answers leave, and
//    the tab closes.
// E  engine shutdown during an ask: INVALID_STATE before shutdown completes.
// The beacon counts (pagehide, unload, beforeunload) after each discard, and
// after D's close (the control: the close path runs pagehide), answer the
// record's open question: does the in-place discard run those handlers?
// Every completion runs exactly once, never inside the call (checked 11 s
// after the last ask, past the engine's 10 s deadline).
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <string>
#include <vector>

typedef void (^Then)(void);
typedef void (^JSON)(std::string json);

static uint64_t profile_id, tab, probe;
static NSWindow* window;
static ReArcAttachment lease{}, probe_lease{};
static std::string base_url;
static bool stopped, committed, can_go_back;
static Then load_waiter;
static uint64_t load_waiter_tab;
static int dialog_requests, sequence, closed_at;
static bool close_dialog_expected;
static NSDate* last_ask;
static bool shutdown_ask_answered;

struct Ask {
  const char* name;
  int calls = 0;
  bool inside = false;
  ReArcStatus status = REARC_OK;
  int at = 0;
  void (^then)(ReArcStatus);
};
static std::vector<Ask*> asks;

static void finish();

static void asked(void* context, ReArcStatus status) {
  Ask* ask = static_cast<Ask*>(context);
  assert(!ask->inside && "completion ran inside ReArcTabDiscardAskingPage");
  ++ask->calls;
  assert(ask->calls == 1 && "completion ran twice");
  ask->status = status;
  ask->at = ++sequence;
  printf("DISCARD_ASK %s status=%d seq=%d\n", ask->name, status, ask->at);
  if (ask->then) ask->then(status);
}

// Starts an ask; `expected` is the return of the call. On OK, `then` gets the
// completion's status.
static Ask* ask(uint64_t id, const char* name, ReArcStatus expected, void (^then)(ReArcStatus)) {
  Ask* a = new Ask{name};
  a->then = then;
  a->inside = true;
  const ReArcStatus status = ReArcTabDiscardAskingPage(id, asked, a);
  a->inside = false;
  printf("DISCARD_ASK %s returned %d\n", name, status);
  assert(status == expected);
  if (status == REARC_OK) {
    asks.push_back(a);
    last_ask = [NSDate date];
  } else {
    assert(a->calls == 0);
  }
  return a;
}

static void after(double seconds, Then then) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), then);
}

static void evaluated(void* context, const ReArcScriptResult* result) {
  JSON then = (__bridge_transfer JSON)context;
  if (result->status != REARC_OK) {
    bool probe_discarded = false, requested = false, frozen = false;
    ReArcTabGetDiscardState(probe, &probe_discarded);
    ReArcTabGetFreezeState(probe, &requested, &frozen);
    printf("EVAL failed status=%d error=%s (probe discarded=%d freeze requested=%d frozen=%d)\n", result->status,
           result->error_json ? result->error_json : "", probe_discarded, requested, frozen);
  }
  assert(result->status == REARC_OK);
  then(result->json ? result->json : "null");
}

static void eval(uint64_t id, const char* source, JSON then) {
  assert(ReArcTabEvaluateScript2(id, source, 1, nullptr, 10000, evaluated,
                                 (__bridge_retained void*)[then copy]) == REARC_OK);
}

static void navigate(uint64_t id, const std::string& path, Then then) {
  committed = false;
  load_waiter_tab = id;
  load_waiter = [then copy];
  assert(ReArcTabNavigate(id, (base_url + path).c_str(), 0) == REARC_OK);
}

// The next finished load of `id` (a reload after a discard, Back).
static void wait_loaded(uint64_t id, Then then) {
  committed = false;
  load_waiter_tab = id;
  load_waiter = [then copy];
}

// One count of a /dka/count answer ({"beforeunload":n,"pagehide":n,"unload":n}).
static int beacon_count(const std::string& json, const char* event) {
  const std::string key = std::string("\"") + event + "\":";
  const size_t at = json.find(key);
  assert(at != std::string::npos);
  return atoi(json.c_str() + at + key.size());
}
static std::string beacons_before;

static void beacons(const char* tag, JSON then) {
  const std::string source = std::string("fetch('/dka/count?tag=") + tag + "').then(r=>r.json())";
  eval(probe, source.c_str(), then);
}

static void set_visible(uint64_t id, bool visible) {
  const ReArcAttachment& l = id == tab ? lease : probe_lease;
  assert(ReArcViewSetVisible(id, l.attachment_id, visible) == REARC_OK);
}

static bool discarded(uint64_t id) {
  bool state = false;
  assert(ReArcTabGetDiscardState(id, &state) == REARC_OK);
  return state;
}

static void tab_event(void*, const ReArcTabEvent* e) {
  if (e->kind == 2) {
    if (e->tab_id == tab) {
      closed_at = ++sequence;
      printf("TAB closed tab seq=%d\n", closed_at);
    }
    return;
  }
  if (e->tab_id == tab && (e->changes & 64)) can_go_back = e->can_go_back;
  if (e->tab_id != load_waiter_tab || !load_waiter) return;
  if (e->kind == 3 && e->url && std::string(e->url).starts_with("http")) committed = true;
  if (e->kind != 1 || !(e->changes & 4) || e->is_loading || !committed) return;
  Then then = load_waiter;
  load_waiter = nil;
  then();
}

static void dialog(void*, const ReArcJavaScriptDialogEvent* e) {
  printf("DIALOG tab=%llu phase=%u kind=%u request=%llu expected=%d\n", e->tab_id, e->phase,
         e->kind, e->request_id, close_dialog_expected);
  if (e->phase) return;  // the engine withdrew a request
  ++dialog_requests;
  // Condition 1: no request reaches the dialog manager on the ask's path.
  assert(close_dialog_expected && "a dialog request reached the host during a discard ask");
  assert(e->tab_id == tab && e->kind == 3);
  close_dialog_expected = false;
  assert(ReArcJavaScriptDialogRespond(e->request_id, true, nullptr) == REARC_OK);  // Leave
}

static void click_snapshot(void*, ReArcStatus status, uint64_t, uint64_t, uint8_t* png, size_t) {
  assert(status == REARC_OK);
  ReArcBufferFree(png);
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
}

// E: an ask pending when the engine shuts down.
static void phase_e() {
  eval(probe, "window.onbeforeunload=()=>{};1", ^(std::string) {
    set_visible(probe, false);
    ask(probe, "E-shutdown", REARC_OK, ^(ReArcStatus s) {
      assert(s == REARC_INVALID_STATE);
      shutdown_ask_answered = true;
    });
    ReArcViewRelease(lease.native_view);
    ReArcViewRelease(probe_lease.native_view);
    assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool cancelled) {
      assert(s == REARC_OK && !cancelled);
      assert(shutdown_ask_answered && "the ask was not answered before shutdown completed");
      for (Ask* a : asks) assert(a->calls == 1);
      stopped = true;
      puts("DISCARD_ASKING E: an ask pending at engine shutdown ends INVALID_STATE first PASS");
    }, nullptr) == REARC_OK);
  });
}

static void finish() {
  // Past the engine's 10 s deadline since the last ask: no completion came twice.
  const double waited = -last_ask.timeIntervalSinceNow;
  after(waited < 11 ? 11 - waited : 0, ^{
    for (Ask* a : asks) {
      printf("DISCARD_ASK %s calls=%d status=%d\n", a->name, a->calls, a->status);
      assert(a->calls == 1);
    }
    puts("DISCARD_ASKING every completion exactly once, posted, after the 10 s deadline PASS");
    phase_e();
  });
}

// D: a close during the ask.
static void phase_d() {
 beacons("c", ^(std::string before) {
  beacons_before = before;
  close_dialog_expected = true;
  Ask* d = ask(tab, "D-close", REARC_OK, ^(ReArcStatus s) { assert(s == REARC_INVALID_STATE); });
  assert(ReArcTabClose(tab, false, [](void* context, ReArcStatus s, bool cancelled) {
    Ask* d = static_cast<Ask*>(context);
    printf("CLOSE done status=%d cancelled=%d ask_seq=%d closed_seq=%d\n", s, cancelled, d->at, closed_at);
    assert(s == REARC_OK && !cancelled);
    assert(d->calls == 1 && d->status == REARC_INVALID_STATE);
    assert(closed_at && d->at < closed_at && "the ask's completion came after tab.closed");
    assert(dialog_requests == 1 && !close_dialog_expected);
    puts("DISCARD_ASKING D: a close during the ask ends it INVALID_STATE before tab.closed; "
         "the close asks the page itself and closes PASS");
    after(1.5, ^{
      beacons("c", ^(std::string json) {
        const int pagehide = beacon_count(json, "pagehide") - beacon_count(beacons_before, "pagehide");
        printf("BEACONS close tag=c before=%s after=%s: the close ran pagehide %d, unload %d\n", beacons_before.c_str(),
               json.c_str(), pagehide, beacon_count(json, "unload") - beacon_count(beacons_before, "unload"));
        // The control: the close path runs pagehide.
        assert(pagehide == 1);
        finish();
      });
    });
  }, d) == REARC_OK);
 });
}

// C: a page with user activation that asks to stay.
static void phase_c() {
  navigate(tab, "/dka/page?tag=c&bu=1", ^{
    assert(ReArcTabCaptureSnapshot(tab, 0, click_snapshot, nullptr) == REARC_OK);
    after(0.5, ^{
      eval(tab, "window.stay=true;navigator.userActivation.hasBeenActive", ^(std::string active) {
        assert(active == "true");
        set_visible(tab, false);
        assert(ReArcTabDiscard(tab) == REARC_INVALID_STATE);
        ask(tab, "C1", REARC_OK, ^(ReArcStatus s) {
          assert(s == REARC_CANCELLED && !discarded(tab) && dialog_requests == 0);
          eval(tab, "window.asked", ^(std::string n1) {
            assert(n1 == "1");
            ask(tab, "C2", REARC_OK, ^(ReArcStatus s2) {
              assert(s2 == REARC_CANCELLED && !discarded(tab));
              eval(tab, "window.asked", ^(std::string n2) {
                assert(n2 == "2");
                after(3, ^{
                  eval(tab, "[window.asked,document.title,document.visibilityState]", ^(std::string later) {
                    printf("PAGE C after 3 s %s\n", later.c_str());
                    assert(later == "[2,\"dka c\",\"hidden\"]");
                    assert(dialog_requests == 0);
                    puts("DISCARD_ASKING C: a page that asks to stay gets CANCELLED twice, no dialog request, "
                         "stays loaded and scriptable, and is not asked again PASS");
                    phase_d();
                  });
                });
              });
            });
          });
        });
        // One ask at a time.
        ask(tab, "C-busy", REARC_BUSY, nil);
      });
    });
  });
}

// B: beforeunload, no user activation.
static void phase_b() {
  navigate(tab, "/dka/page?tag=b&bu=1&n=1", ^{
    navigate(tab, "/dka/page?tag=b&bu=1&n=2", ^{
      eval(tab, "window.stay=true;navigator.userActivation.hasBeenActive", ^(std::string active) {
       assert(active == "false");
       beacons("b", ^(std::string before) {
        beacons_before = before;
        set_visible(tab, false);
        assert(ReArcTabDiscard(tab) == REARC_INVALID_STATE);
        ask(tab, "B1-shown", REARC_OK, ^(ReArcStatus s) {
          assert(s == REARC_INVALID_STATE && !discarded(tab));
          set_visible(tab, false);
          after(0.5, ^{
            ask(tab, "B2", REARC_OK, ^(ReArcStatus s2) {
              assert(s2 == REARC_OK && discarded(tab) && dialog_requests == 0);
              assert(ReArcTabDiscard(tab) == REARC_INVALID_STATE);
              after(1.5, ^{
                beacons("b", ^(std::string json) {
                  const int asked_count = beacon_count(json, "beforeunload") - beacon_count(beacons_before, "beforeunload");
                  printf("BEACONS discard tag=b before=%s after=%s: beforeunload %d (B1, B2), then the discard ran pagehide %d, unload %d\n",
                         beacons_before.c_str(), json.c_str(), asked_count,
                         beacon_count(json, "pagehide") - beacon_count(beacons_before, "pagehide"),
                         beacon_count(json, "unload") - beacon_count(beacons_before, "unload"));
                  assert(asked_count == 2);
                  puts("DISCARD_ASKING B: beforeunload without activation: a show during the ask gives "
                       "INVALID_STATE, then discarded (OK) PASS");
                  set_visible(tab, true);
                  wait_loaded(tab, ^{ phase_c(); });
                });
              });
            });
          });
        });
        // Shown in the same task: the answer finds the tab on screen.
        set_visible(tab, true);
       });
      });
    });
  });
}

// A: a pagehide handler only.
static void phase_a() {
  navigate(tab, "/dka/page?tag=a&n=1", ^{
    navigate(tab, "/dka/page?tag=a&n=2", ^{
      eval(tab, "document.getElementById('f').value='typed-a';history.length", ^(std::string length) {
        // The "shown" page of the refusals, then a&n=1 and a&n=2.
        assert(length == "3");
        // Page state reaches the browser on a timer (about a second).
        after(2, ^{
         beacons("a", ^(std::string before) {
          beacons_before = before;
          set_visible(tab, false);
          assert(ReArcTabDiscard(tab) == REARC_INVALID_STATE);  // unchanged
          ask(tab, "A", REARC_OK, ^(ReArcStatus s) {
            assert(s == REARC_OK && discarded(tab) && dialog_requests == 0);
            after(1.5, ^{
              beacons("a", ^(std::string json) {
                printf("BEACONS discard tag=a before=%s after=%s: the discard ran pagehide %d, unload %d\n",
                       beacons_before.c_str(), json.c_str(),
                       beacon_count(json, "pagehide") - beacon_count(beacons_before, "pagehide"),
                       beacon_count(json, "unload") - beacon_count(beacons_before, "unload"));
                set_visible(tab, true);
                wait_loaded(tab, ^{
                  eval(tab, "[document.wasDiscarded,history.length,location.search,document.getElementById('f').value]",
                       ^(std::string page) {
                    printf("PAGE A after reload %s can_go_back=%d\n", page.c_str(), can_go_back);
                    assert(page == "[true,3,\"?tag=a&n=2\",\"typed-a\"]");
                    assert(can_go_back);
                    wait_loaded(tab, ^{
                      eval(tab, "location.search", ^(std::string back) {
                        assert(back == "\"?tag=a&n=1\"");
                        puts("DISCARD_ASKING A: pagehide only: discarded at once, three entries, index, typed "
                             "value kept, Back works PASS");
                        phase_b();
                      });
                    });
                    assert(ReArcTabGoBack(tab) == REARC_OK);
                  });
                });
              });
            });
          });
         });
        });
      });
    });
  });
}

static void attach(uint64_t id, ReArcAttachment* l) {
  assert(ReArcViewAttach(id, 1, 400, 300, 1, l) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)l->native_view];
}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s abi 1.%u tab_discard_asking=%d\n", ReArcEngineBridgeVersion(),
         ReArcEngineABIMinorVersion(), ReArcEngineHasFeature("tab_discard_asking"));
  assert(ReArcEngineABIMinorVersion() >= 84 && ReArcEngineHasFeature("tab_discard_asking"));
  profile_id = profile;
  ReArcEngineSetJavaScriptDialogCallback(dialog, nullptr);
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
  assert(ReArcTabCreate(profile, 1, nullptr, &tab) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, nullptr, &probe) == REARC_OK);
  // The probe first: the tab's view is the front one, which the click's hit test finds.
  attach(probe, &probe_lease);
  attach(tab, &lease);
  set_visible(tab, true);
  // The probe reads the beacon counts. It stays visible (the window is off screen): a hidden
  // tab may be frozen or discarded by Chromium's own policies on a loaded Mac.
  set_visible(probe, true);
  // Refusals call nothing.
  ask(999999, "not-found", REARC_TAB_NOT_FOUND, nil);
  Ask* null_completion = new Ask{"null"};
  assert(ReArcTabDiscardAskingPage(tab, nullptr, null_completion) == REARC_INVALID_ARGUMENT);
  ask(tab, "no-entry-shown", REARC_INVALID_STATE, nil);
  navigate(probe, "/dka/probe", ^{
    navigate(tab, "/dka/page?tag=shown&bu=1", ^{
      ask(tab, "shown", REARC_INVALID_STATE, nil);  // on screen
      phase_a();
    });
  });
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    setbuf(stdout, nullptr);
    ProcessSerialNumber process = {0, kCurrentProcess};
    TransformProcessType(&process, kProcessTransformToUIElementApplication);
    base_url = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
    ReArcCallbacks callbacks{ready, tab_event, nullptr, nullptr};
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    // A release engine drops --host-resolver-rules without this (ABI 1.56).
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    const int code = ReArcEngineRun(argc, argv);
    assert(code == 0 && stopped);
    return code;
  }
}
