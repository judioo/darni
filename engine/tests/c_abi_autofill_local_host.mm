// Autofill from what is on the Mac, with nothing asked of Google's Autofill
// server (security EG-02, 2026-12-13), at the engine boundary and off screen.
//
// The runner saved an address and a card in the profile before this host
// started (chrome://settings' own autofillPrivate, see run_c_abi.py
// seed_autofill_profile), and starts the engine with the feature lists a
// shipped Darni passes. The page is loopback HTTPS (cards need a secure
// context). Its two forms carry NO autocomplete attributes: the field types
// come from Chromium's own local rules reading the labels and names, the part
// a server prediction would otherwise add to. The steps:
//   1. the name field takes focus and an Arrow Down: the bridge tells the host
//      the address suggestions (product 1), the saved address among them with
//      a "Manage..." row; the host accepts it and the five fields are filled;
//   2. the card number field the same way: a card row (product 2) with its
//      network icon; accepting fills name, number and expiry;
//   3. the address form is submitted, which is when Chromium would upload its
//      findings to the server.
// The runner reads the net log: with Darni's off list there is no request to
// the Autofill server at all; in its control phase (the same run with
// AutofillServerCommunication left on) the queries are there, each failed at
// the name lookup. The host does the same in both phases.
//
// Nothing appears on screen and no input is sent to the system: the window is
// ordered in off every screen, transparent and deaf to the mouse, the process
// is a UI element, and the key press is handed to the tab's view directly.
// No DevTools: a release engine drops the debugging port.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <initializer_list>
#include <string>
#include <vector>

typedef void (^Reply)(NSDictionary* value);

struct Row {
  std::string value, label, icon;
  uint32_t kind;
  bool acceptable;
};
struct Shown {
  uint64_t id;
  uint32_t product;
  std::vector<Row> rows;
};

static NSWindow* window;
static uint64_t profile_id, tab;
static ReArcAttachment lease{};
static std::string secure;
static std::vector<Shown> shown;
static std::vector<uint64_t> hidden;
static bool started, submitted, stopped;

static void after(int ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

static void fail(const char* what) {
  printf("AUTOFILL_LOCAL FAILED: %s\n", what);
  assert(false);
}

// Tries `condition` every 100 ms; `what` names the wait when it never holds.
static void wait_for(const char* what, bool (^condition)(void),
                     dispatch_block_t then, int tries = 100) {
  if (condition()) {
    return then();
  }
  if (tries <= 0) {
    fail(what);
  }
  after(100, ^{
    wait_for(what, condition, then, tries - 1);
  });
}

static void eval(const char* source, Reply reply) {
  ReArcStatus status = ReArcTabEvaluateScript2(
      tab, source, 1 /* the page's own world */, nullptr, 10000,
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

static void autofill(void*, const ReArcAutofillEvent* e) {
  printf("AUTOFILL_LOCAL event phase=%u id=%llu product=%u selected=%d rows=%zu\n",
         e->phase, e->request_id, e->product, e->selected,
         e->suggestion_count);
  assert(e->tab_id == tab && e->profile_id == profile_id);
  if (e->phase == 0) {
    Shown s{e->request_id, e->product, {}};
    for (size_t i = 0; i < e->suggestion_count; ++i) {
      const ReArcAutofillSuggestion& r = e->suggestions[i];
      // The card's row carries its last four digits only (the ABI's rule).
      printf("AUTOFILL_LOCAL   row %zu kind=%u acceptable=%d icon=%s value=%s "
             "label=%s\n", i, r.kind, r.acceptable, r.icon, r.value, r.label);
      s.rows.push_back({r.value, r.label, r.icon, r.kind, r.acceptable});
    }
    shown.push_back(s);
  } else if (e->phase == 1) {
    hidden.push_back(e->request_id);
  }
}

static NSView* find_rwhv(NSView* view) {
  if ([NSStringFromClass([view class])
          isEqualToString:@"RenderWidgetHostViewCocoa"]) {
    return view;
  }
  for (NSView* sub in view.subviews) {
    if (NSView* found = find_rwhv(sub)) {
      return found;
    }
  }
  return nil;
}

// An Arrow Down handed to the tab's view itself (no system event is posted,
// so it can reach no other app). In a focused text field it opens Chromium's
// suggestions, as it does for a person.
static void arrow_down() {
  NSView* rwhv = find_rwhv((__bridge NSView*)lease.native_view);
  assert(rwhv);
  unichar down = NSDownArrowFunctionKey;
  NSString* characters = [NSString stringWithCharacters:&down length:1];
  for (NSEventType type : {NSEventTypeKeyDown, NSEventTypeKeyUp}) {
    NSEvent* event =
        [NSEvent keyEventWithType:type
                         location:NSZeroPoint
                    modifierFlags:NSEventModifierFlagFunction |
                                  NSEventModifierFlagNumericPad
                        timestamp:NSProcessInfo.processInfo.systemUptime
                     windowNumber:window.windowNumber
                          context:nil
                       characters:characters
      charactersIgnoringModifiers:characters
                        isARepeat:NO
                          keyCode:125];
    if (type == NSEventTypeKeyDown) {
      [rwhv keyDown:event];
    } else {
      [rwhv keyUp:event];
    }
  }
}

// Focuses the field and asks for its suggestions; `then` gets what the bridge
// showed. Chromium shows suggestions only while the tab's view has the focus.
static void suggestions_for(const char* field, uint32_t product,
                            void (^then)(Shown)) {
  NSView* rwhv = find_rwhv((__bridge NSView*)lease.native_view);
  assert(rwhv && [window makeFirstResponder:rwhv]);
  assert(!window.keyWindow && !NSApp.active);
  const size_t before = shown.size();
  const std::string script = std::string("focusField('") + field + "')";
  eval(script.c_str(), ^(NSDictionary* focused) {
    if (![focused[@"focused"] boolValue]) {
      fail("the field did not take the focus");
    }
    after(300, ^{
      arrow_down();
      wait_for("suggestions from the bridge", ^bool {
        return shown.size() > before && shown.back().product == product &&
               !shown.back().rows.empty();
      }, ^{
        then(shown.back());
      });
    });
  });
}

static int find_row(const Shown& s, uint32_t kind, const std::string& needle) {
  for (size_t i = 0; i < s.rows.size(); ++i) {
    const Row& row = s.rows[i];
    if (row.kind == kind && row.acceptable &&
        (row.value + "\n" + row.label + "\n" + row.icon).find(needle) !=
            std::string::npos) {
      return (int)i;
    }
  }
  return -1;
}

// Asks the page for its fields until it says `filled` (a key of values()).
static void filled_values(const char* filled, void (^then)(NSDictionary*),
                          int tries = 0) {
  eval("values()", ^(NSDictionary* values) {
    if ([values[@(filled)] boolValue]) {
      return then(values);
    }
    if (tries >= 50) {
      printf("AUTOFILL_LOCAL values %s\n", [[values description] UTF8String]);
      fail("the accepted row filled nothing");
    }
    after(100, ^{
      filled_values(filled, then, tries + 1);
    });
  });
}

// Accepts a row once Chromium's early-accept guard (500 ms) has passed, waits
// for the suggestions to go, then for the page to say `filled`.
static void accept(uint64_t id, int row, const char* filled,
                   void (^then)(NSDictionary*)) {
  after(700, ^{
    ReArcStatus status = ReArcAutofillAccept(id, row);
    if (status == REARC_BUSY) {
      return accept(id, row, filled, then);
    }
    assert(status == REARC_OK);
    wait_for("the suggestions hidden after the accept", ^bool {
      return !hidden.empty() && hidden.back() == id;
    }, ^{
      filled_values(filled, then);
    });
  });
}

static void finish() {
  if (getenv("REARC_AUTOFILL_LOCAL_SKIP_SHUTDOWN")) {
    // Seen 2026-12-13 on the 160 release engine: ReArcEngineShutdown after this
    // host's steps ends in Chromium's teardown watchdog (exit code 2), as it
    // does after c_abi_no_suggest_host.mm's. The shutdown is not this host's
    // subject; the runner gives the net log time to be finished.
    puts("AUTOFILL_LOCAL shutdown not run (REARC_AUTOFILL_LOCAL_SKIP_SHUTDOWN: "
         "a release engine ends in Chromium's teardown watchdog)");
    puts("AUTOFILL_LOCAL PASS");
    fflush(stdout);
    _exit(0);
  }
  assert(ReArcEngineShutdown(
             true,
             [](void*, ReArcStatus status, bool cancelled) {
               assert(status == REARC_OK && !cancelled);
               ReArcViewRelease(lease.native_view);
               stopped = true;
               puts("AUTOFILL_LOCAL PASS");
             },
             nullptr) == REARC_OK);
}

static void submit_stage() {
  // 3. The submit is when Chromium would upload to the server. The page
  // leaves for /welcome; the runner reads the net log afterwards.
  submitted = true;
  eval("submitAddress()", ^(NSDictionary*) {});
}

static void card_stage() {
  // 2. The saved card, in a form with no autocomplete attributes.
  suggestions_for("ccnum", 2, ^(Shown s) {
    int card = -1;
    for (size_t i = 0; i < s.rows.size(); ++i) {
      if (s.rows[i].kind == 0 && s.rows[i].acceptable &&
          s.rows[i].icon == "card_visa") {
        card = (int)i;
      }
    }
    assert(card >= 0 && find_row(s, 1, "") >= 0);
    puts("AUTOFILL_LOCAL card suggestions from the saved card, typed by local "
         "rules: visa row, manage footer PASS");
    accept(s.id, card, "cardFilled", ^(NSDictionary* values) {
      NSString* card_values = values[@"card"];
      printf("AUTOFILL_LOCAL card fill %s\n", card_values.UTF8String);
      assert([card_values hasPrefix:@"Rearc Tester|4111111111111111|"] &&
             [card_values containsString:@"12"] &&
             [card_values containsString:@"31"]);
      puts("AUTOFILL_LOCAL the accepted card filled name, number and expiry "
           "PASS");
      submit_stage();
    });
  });
}

static void address_stage() {
  // 1. The saved address, in a form with no autocomplete attributes.
  eval("values()", ^(NSDictionary* empty) {
    assert([empty[@"address"] isEqual:@"||||"] &&
           [empty[@"card"] isEqual:@"||"]);
    suggestions_for("fullname", 1, ^(Shown s) {
      const int row = find_row(s, 0, "Rearc Tester");
      assert(row >= 0 && find_row(s, 1, "") >= 0);
      assert(s.rows[row].label.find("1 Test Way") != std::string::npos ||
             s.rows[row].label.find("Testville") != std::string::npos);
      puts("AUTOFILL_LOCAL address suggestions from the saved address, typed "
           "by local rules: value and label rows, manage footer PASS");
      accept(s.id, row, "addressFilled", ^(NSDictionary* values) {
        NSString* address = values[@"address"];
        printf("AUTOFILL_LOCAL address fill %s (autofilled fields: %s)\n",
               address.UTF8String,
               [[values[@"autofilled"] description] UTF8String]);
        assert([address isEqual:@"Rearc Tester|1 Test Way|Testville|94043|"
                                @"tester@example.com"]);
        assert([values[@"autofilled"] intValue] == 5);
        puts("AUTOFILL_LOCAL the accepted address filled all five fields "
             "PASS");
        card_stage();
      });
    });
  });
}

static void tab_event(void*, const ReArcTabEvent* event) {
  if (event->tab_id != tab) {
    return;
  }
  assert(!event->is_crashed);
  if (event->kind == 4 && event->is_main_frame) {
    printf("AUTOFILL_LOCAL navigation failed error=%d %s\n", event->error_code,
           event->url ? event->url : "-");
    fail("a page did not load");
  }
  if (event->kind == 3 && event->is_main_frame && !event->is_same_document &&
      event->url) {
    printf("AUTOFILL_LOCAL committed %s\n", event->url);
    if (submitted && strstr(event->url, "/welcome")) {
      puts("AUTOFILL_LOCAL the address form was submitted PASS");
      // Chromium works out and sends an upload after the submit: give it time
      // to show in the control's net log.
      after(4000, ^{
        finish();
      });
    }
  }
  if (event->kind == 1 && (event->changes & 2) && event->title &&
      !strcmp(event->title, "autofill-local") && !started) {
    started = true;
    // The forms are read and typed after the load; a second is plenty.
    after(1500, ^{
      address_stage();
    });
  }
}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s abi 1.%u autofill_suggestions=%d\n",
         ReArcEngineBridgeVersion(), ReArcEngineABIMinorVersion(),
         ReArcEngineHasFeature("autofill_suggestions"));
  assert(ReArcEngineABIMinorVersion() >= 34 &&
         ReArcEngineHasFeature("autofill_suggestions"));
  profile_id = profile;
  ReArcEngineSetAutofillCallback(autofill, nullptr);
  // Borderless: AppKit keeps a titled window on a screen.
  window = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 600, 500)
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
  const std::string url = secure + "/autofill-local";
  assert(ReArcTabCreate(profile, 1, url.c_str(), &tab) == REARC_OK);
  assert(ReArcViewAttach(tab, 1, 600, 500, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    setbuf(stdout, nullptr);
    // No Dock tile and no menu bar, before Chromium makes the application.
    ProcessSerialNumber process = {0, kCurrentProcess};
    TransformProcessType(&process, kProcessTransformToUIElementApplication);
    secure = "https://127.0.0.1:" + std::string(getenv("REARC_TEST_HTTPS_PORT"));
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
