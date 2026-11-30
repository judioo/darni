// What a page can tell of the boosts applied to it (tab/111, feature
// "boost_styles_unmarked", bridge 0.92.0; security FP-01), at the engine
// boundary.
//
// Before tab/111 every tab with a script plan had the plan's boost IDs in
// data-rearc-abi-plan on <html>, and a boost's CSS was a
// <style id="rearc-boost-<id>" data-rearc-abi data-rearc-order>: a page could
// tell the browser by them, read the IDs, and switch a boost off by writing
// the attribute itself.
//
// One tab in a window nobody sees, on the fixture's /fp01 page. The plan is
// what the shell sends: two boosts with CSS (A and B, the same rule, so the
// later one wins), one with CSS for a sub-path only (C), one with a script
// (J, which posts what it sees when it runs), and the Automatic Peek entry (a
// script, no CSS); link Peek is on. Everything is read in the page's own
// world: look() of the fixture page (run_c_abi.py, BOOST_MARKERS_PAGE)
// searches every element, the document's HTML, the window's property names
// and the record of a MutationObserver that runs from the page's first script.
//
// The steps, each followed by the same search:
//   install, then load: both boosts apply, in order, by the time the page's
//     own DOMContentLoaded listener runs, and before the boost's script;
//   history.pushState into the sub-path and out of it: C comes and goes;
//   the page removes a boost's element: the next refresh puts it back;
//   a refresh and a same-document navigation that change nothing write
//     nothing the observer sees;
//   the plan's order is swapped: the same two elements, swapped;
//   one boost leaves: its element only; a boost's CSS changes: in place;
//   a reload: applied again in the new document;
//   a page out of scope has none; a boost turned off there is not applied
//     after Back (and Back is a new document: no back-forward cache);
//   an empty plan removes all, and a pageshow the page fires itself brings
//     none back;
//   the page forges the old markers (the plan attribute saying "no boost",
//     two <style> elements with the old names): no boost changes and the
//     forgeries are left alone.
//
// REARC_BOOST_MARKERS_REPORT=1 asserts nothing and prints what it finds: run
// on an engine without tab/111 it lists the markers.
//
// Nothing appears on screen and no input is sent: the window is ordered in
// off every screen, transparent and deaf to the mouse, and the process is a
// UI element (no Dock tile, no menu bar, never activated).
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

#define ID_A "0a000000-0000-4000-8000-00000000000a"
#define ID_B "0b000000-0000-4000-8000-00000000000b"
#define ID_C "0c000000-0000-4000-8000-00000000000c"
#define ID_J "0d000000-0000-4000-8000-00000000000d"
// The shell's Automatic Peek entry (AutomaticPeekScript.swift).
#define ID_P "71c705ec-6cf3-4fc6-88d0-33725d144b96"
#define CSS_A "#p{color:rgb(1, 2, 3)}"
#define CSS_B "#p{color:rgb(4, 5, 6)}"
#define CSS_C "#d{background-color:rgb(7, 8, 9)}"
#define CSS_A2 "#p{color:rgb(10, 11, 12)}"
#define RGB_A "rgb(1, 2, 3)"
#define RGB_B "rgb(4, 5, 6)"
#define RGB_C "rgb(7, 8, 9)"
#define RGB_A2 "rgb(10, 11, 12)"
#define RGB_NONE "rgb(0, 0, 0)"

typedef void (^Done)(void);
typedef void (^Act)(Done done);
typedef void (^Check)(NSDictionary* seen);
typedef void (^Reply)(id value);
struct Step {
  const char* name;
  Act act;          // what the host does; it calls `done` when that is under way
  NSString* until;  // the page's own condition for "it has happened"
  bool message;     // the script boost must have posted since the step began
  bool forged;      // the page wrote the old markers itself: no general search
  Check check;
};

static NSString* const kIDs =
    @"['" ID_A "','" ID_B "','" ID_C "','" ID_J "','" ID_P "']";
static const ReArcScriptScope kPage[] = {{"127.0.0.1", "/fp01", false, 1}};
static const ReArcScriptScope kSub[] = {{"127.0.0.1", "/fp01/sub", false, 1}};
static const ReArcScriptScope kHost[] = {{"127.0.0.1", "/", false, 1}};
static const ReArcScript kA = {ID_A, kPage, 1, 1, "", CSS_A};
static const ReArcScript kA2 = {ID_A, kPage, 1, 1, "", CSS_A2};
static const ReArcScript kB = {ID_B, kPage, 1, 1, "", CSS_B};
static const ReArcScript kC = {ID_C, kSub, 1, 1, "", CSS_C};
// At document end, as the shell sends a boost's script: what the page looks
// like when it runs, and that the page's own names are not in its world.
static const ReArcScript kJ = {
    ID_J, kPage, 1, 1,
    "globalThis.rearcSecret='isolated';"
    "rearcPostMessage(JSON.stringify({p:getComputedStyle(document."
    "getElementById('p')).color,styles:document.querySelectorAll('style')."
    "length,page:typeof look}));",
    ""};
static const ReArcScript kP = {
    ID_P, kHost, 1, 0,
    "(function(){if(window.rearcAutoPeekClick)document.removeEventListener("
    "'click',window.rearcAutoPeekClick,true);var domain='example.org';"
    "window.rearcAutoPeekClick=function(e){if(!e.isTrusted)return;"
    "var link=e.composedPath().find(function(n){return n.tagName==='A';});"
    "if(!link)return;var url;try{url=new URL(link.href);}catch(_){return;}"
    "var host=url.hostname.toLowerCase();"
    "if(host===domain||host.endsWith('.'+domain))return;"
    "e.preventDefault();e.stopImmediatePropagation();"
    "rearcPostMessage(JSON.stringify({href:url.href}));};"
    "document.addEventListener('click',window.rearcAutoPeekClick,true);})();",
    ""};

static NSWindow* window;
static uint64_t tab;
static ReArcAttachment lease{};
static std::string port;
static std::vector<Step> steps;
static size_t current;
static bool report, stopped;
static int failures, step_failures, messages, messages_before;
static long seen_before;
static NSDictionary* last_message;

static void after(int ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC),
                 dispatch_get_main_queue(), block);
}

static void expect(bool ok, NSString* what) {
  if (ok) {
    return;
  }
  ++failures;
  ++step_failures;
  printf("%s %s: %s\n", report ? "OBSERVED" : "FAILED", steps[current].name,
         what.UTF8String);
}

static NSString* json(id value) {
  NSData* data = [NSJSONSerialization
      dataWithJSONObject:value
                 options:NSJSONWritingSortedKeys | NSJSONWritingFragmentsAllowed
                   error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// `key` of what the page said is `wanted` (a string, a number or an array).
static void is(NSDictionary* seen, NSString* key, id wanted) {
  expect([seen[key] isEqual:wanted],
         [NSString stringWithFormat:@"%@ is %@, not %@", key, json(seen[key]),
                                    json(wanted)]);
}

// Evaluates in the page's own world. nil: no value (a navigation was under
// way, or the page said null).
static void eval(NSString* source, Reply reply) {
  void* context = (__bridge_retained void*)[reply copy];
  ReArcStatus status = ReArcTabEvaluateScript2(
      tab, source.UTF8String, 1 /* the page's own world */, nullptr, 10000,
      [](void* context, const ReArcScriptResult* result) {
        Reply reply = (__bridge_transfer Reply)context;
        id value = nil;
        if (result->status == REARC_OK && result->json) {
          value = [NSJSONSerialization
              JSONObjectWithData:[NSData dataWithBytes:result->json
                                                length:strlen(result->json)]
                         options:NSJSONReadingFragmentsAllowed
                           error:nil];
        }
        reply([value isKindOfClass:[NSNull class]] ? nil : value);
      },
      context);
  if (status != REARC_OK) {
    Reply refused = (__bridge_transfer Reply)context;
    after(0, ^{
      refused(nil);
    });
  }
}

static void set_plan(std::vector<ReArcScript> plan, Done done) {
  ReArcStatus status = ReArcTabSetScripts(
      tab, plan.empty() ? nullptr : plan.data(), plan.size(),
      [](void* context, ReArcStatus status, bool cancelled) {
        Done done = (__bridge_transfer Done)context;
        assert(status == REARC_OK && !cancelled);
        done();
      },
      (__bridge_retained void*)[done copy]);
  assert(status == REARC_OK);
}

static void navigate(const char* path) {
  const std::string url = "http://127.0.0.1:" + port + path;
  assert(ReArcTabNavigate(tab, url.c_str(), 0) == REARC_OK);
}

static void finish() {
  printf("BOOST MARKERS %d %s\n", failures,
         report ? "observation(s)" : "failure(s)");
  assert(report || !failures);
  // The tab first, as the shell closes it: its page services go with it.
  assert(ReArcTabClose(tab, true, [](void*, ReArcStatus status, bool cancelled) {
    assert(status == REARC_OK && !cancelled);
    ReArcViewRelease(lease.native_view);
    assert(ReArcEngineShutdown(
               true,
               [](void*, ReArcStatus status, bool cancelled) {
                 assert(status == REARC_OK && !cancelled);
                 stopped = true;
                 puts(report ? "BOOST MARKERS report done"
                             : "BOOST MARKERS a page finds no name of the engine "
                               "and no boost ID; boosts apply, keep their order "
                               "and are cleaned up; a page's forged markers "
                               "change nothing PASS");
               },
               nullptr) == REARC_OK);
  }, nullptr) == REARC_OK);
}

static void run();

// What every step but the forged one must find: no name of the engine and no
// boost ID anywhere the page can look, and bare <style> elements in <head>.
static void clean(NSDictionary* seen) {
  is(seen, @"found", @[]);
  is(seen, @"globals", @[]);
  is(seen, @"seenBad", @[]);
  is(seen, @"adopted", @0);
  const NSUInteger count = [seen[@"styles"] count];
  NSMutableArray* bare = [NSMutableArray array];
  NSMutableArray* head = [NSMutableArray array];
  for (NSUInteger i = 0; i < count; ++i) {
    [bare addObject:@"0"];
    [head addObject:@"HEAD"];
  }
  is(seen, @"attributes", [bare componentsJoinedByString:@","]);
  is(seen, @"parents", [head componentsJoinedByString:@","]);
}

static void poll(int tries) {
  const Step& step = steps[current];
  NSString* source = [NSString
      stringWithFormat:@"(typeof look==='function'&&(%@))?look(%@):null",
                       step.until, kIDs];
  eval(source, ^(id value) {
    const Step& step = steps[current];
    const bool there = [value isKindOfClass:[NSDictionary class]] &&
                       (!step.message || messages > messages_before);
    if (!there && tries > 0) {
      after(150, ^{
        poll(tries - 1);
      });
      return;
    }
    step_failures = 0;
    if (!there) {
      expect(false, [NSString stringWithFormat:@"never came: %@%s", step.until,
                                               step.message ? ", or no message from the script boost" : ""]);
    } else {
      NSDictionary* seen = value;
      printf("LOOK %-46s styles=%s p=%s d=%s seen=%ld found=%lu\n", step.name,
             json(seen[@"styles"]).UTF8String, [seen[@"p"] UTF8String],
             [seen[@"d"] UTF8String], [seen[@"seen"] longValue],
             (unsigned long)[seen[@"found"] count]);
      if (!step.forged) {
        clean(seen);
      }
      step.check(seen);
      if (step_failures) {
        printf("PAGE %s\n", json(seen).UTF8String);
      }
    }
    assert(report || !step_failures);
    if (!step_failures) {
      printf("STEP %s PASS\n", step.name);
    }
    ++current;
    run();
  });
}

static void run() {
  if (current == steps.size()) {
    finish();
    return;
  }
  messages_before = messages;
  steps[current].act(^{
    poll(100);
  });
}

// Marks the document, so that a step can wait for the next one.
static void leave(Done then) {
  eval(@"window.old=1", ^(id) {
    then();
  });
}

static void posted(NSString* colour, NSNumber* styles) {
  expect(last_message && [last_message[@"p"] isEqual:colour] &&
             [last_message[@"styles"] isEqual:styles] &&
             [last_message[@"page"] isEqual:@"undefined"],
         [NSString stringWithFormat:@"the script boost ran with %@, not colour %@ and %@ style element(s) in a world of its own",
                                    last_message ? json(last_message) : @"nothing", colour, styles]);
}

static void build_steps() {
  NSString* loaded = @"typeof old==='undefined'&&document.readyState==='complete'&&shows.length===1";
  NSString* count = @"document.querySelectorAll('style').length===%d";
  NSString* colour = @"getComputedStyle(document.getElementById('p')).color==='%s'";

  steps.push_back({"install, then load", ^(Done done) {
    set_plan({kA, kB, kC, kJ, kP}, ^{
      assert(ReArcTabSetLinkPeek(tab, true, [](void* context, ReArcStatus status, bool cancelled) {
        Done done = (__bridge_transfer Done)context;
        assert(status == REARC_OK && !cancelled);
        navigate("/fp01");
        done();
      }, (__bridge_retained void*)[done copy]) == REARC_OK);
    });
  }, [NSString stringWithFormat:@"%@&&%@", loaded, [NSString stringWithFormat:count, 2]], true, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
    is(seen, @"p", @RGB_B);
    expect(![seen[@"d"] isEqual:@RGB_C], @"the sub-path boost applies outside its path");
    // The page's own listener, added by its first script, already finds them.
    is(seen, @"atDCL", @RGB_B "|2");
    is(seen, @"nav", @"navigate");
    is(seen, @"shows", @"false");
    posted(@RGB_B, @2);
  }});

  steps.push_back({"pushState into the sub-path", ^(Done done) {
    eval(@"history.pushState({},'','/fp01/sub'),1", ^(id) { done(); });
  }, [NSString stringWithFormat:count, 3], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B, @CSS_C]);
    is(seen, @"d", @RGB_C);
    is(seen, @"path", @"/fp01/sub");
    is(seen, @"shows", @"false");  // the same document
  }});

  steps.push_back({"pushState out of the sub-path", ^(Done done) {
    eval(@"history.pushState({},'','/fp01'),1", ^(id) { done(); });
  }, [NSString stringWithFormat:count, 2], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
    expect(![seen[@"d"] isEqual:@RGB_C], @"the sub-path boost stayed");
    is(seen, @"p", @RGB_B);
  }});

  steps.push_back({"the page removes an element, a refresh restores it", ^(Done done) {
    eval(@"window.keep=Array.from(document.querySelectorAll('style')),keep[1].remove(),document.querySelectorAll('style').length", ^(id left) {
      assert([left isEqual:@1]);
      assert(ReArcTabRefreshStyles(tab) == REARC_OK);
      done();
    });
  }, [NSString stringWithFormat:count, 2], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
    is(seen, @"same", @"0,1");  // the elements it had made, not new ones
    is(seen, @"p", @RGB_B);
    seen_before = [seen[@"seen"] longValue];
  }});

  steps.push_back({"a refresh and a navigation that change nothing", ^(Done done) {
    assert(ReArcTabRefreshStyles(tab) == REARC_OK);
    eval(@"history.replaceState({},'','/fp01?same'),1", ^(id) {
      after(1200, ^{
        assert(ReArcTabRefreshStyles(tab) == REARC_OK);
        after(800, done);
      });
    });
  }, @"location.search==='?same'", false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
    is(seen, @"same", @"0,1");
    expect([seen[@"seen"] longValue] == seen_before,
           [NSString stringWithFormat:@"the page's observer recorded %ld change(s) during refreshes that changed nothing",
                                      [seen[@"seen"] longValue] - seen_before]);
  }});

  steps.push_back({"the plan's order swapped", ^(Done done) {
    set_plan({kB, kA, kC, kJ, kP}, done);
  }, [NSString stringWithFormat:colour, RGB_A], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_B, @CSS_A]);
    is(seen, @"same", @"1,0");  // the same two elements, moved
    is(seen, @"shows", @"false");
  }});

  steps.push_back({"one boost leaves the plan", ^(Done done) {
    set_plan({kA, kC, kJ, kP}, done);
  }, [NSString stringWithFormat:count, 1], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A]);
    is(seen, @"kept", @"true,false");
    is(seen, @"same", @"0,-1");
    is(seen, @"p", @RGB_A);
  }});

  steps.push_back({"a boost's CSS changes", ^(Done done) {
    set_plan({kA2, kC, kJ, kP}, done);
  }, [NSString stringWithFormat:colour, RGB_A2], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A2]);
    is(seen, @"same", @"0,-1");  // rewritten in place
    is(seen, @"shows", @"false");
  }});

  steps.push_back({"a reload", ^(Done done) {
    leave(^{
      assert(ReArcTabReload(tab, false) == REARC_OK);
      done();
    });
  }, [NSString stringWithFormat:@"%@&&%@", loaded, [NSString stringWithFormat:count, 1]], true, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A2]);
    is(seen, @"atDCL", @RGB_A2 "|1");
    is(seen, @"nav", @"reload");
    posted(@RGB_A2, @1);
  }});

  steps.push_back({"a page out of scope", ^(Done done) {
    leave(^{
      navigate("/fp01-other");
      done();
    });
  }, [NSString stringWithFormat:@"%@&&location.pathname==='/fp01-other'", loaded], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[]);
    is(seen, @"p", @RGB_NONE);
    is(seen, @"atDCL", @RGB_NONE "|0");
    expect(messages == messages_before, @"the script boost ran out of its scope");
  }});

  steps.push_back({"Back after the boost was turned off", ^(Done done) {
    leave(^{
      set_plan({kC, kJ, kP}, ^{
        assert(ReArcTabGoBack(tab) == REARC_OK);
        done();
      });
    });
  }, [NSString stringWithFormat:@"%@&&location.pathname==='/fp01'", loaded], true, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[]);
    is(seen, @"p", @RGB_NONE);
    is(seen, @"atDCL", @RGB_NONE "|0");
    is(seen, @"nav", @"back_forward");
    // A new document. If this is ever "true", the page came out of the
    // back-forward cache with the plan it left with: the engine must then
    // refresh the styles on the restore (Page.frameNavigated says so).
    is(seen, @"shows", @"false");
    posted(@RGB_NONE, @0);
  }});

  steps.push_back({"the boosts turned on again", ^(Done done) {
    set_plan({kA, kB, kC, kJ, kP}, done);
  }, [NSString stringWithFormat:count, 2], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
    is(seen, @"p", @RGB_B);
  }});

  steps.push_back({"an empty plan", ^(Done done) {
    eval(@"window.keep=Array.from(document.querySelectorAll('style')),1", ^(id) {
      set_plan({}, done);
    });
  }, [NSString stringWithFormat:count, 0], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[]);
    is(seen, @"kept", @"false,false");
    is(seen, @"p", @RGB_NONE);
  }});

  steps.push_back({"a pageshow the page fires itself", ^(Done done) {
    eval(@"dispatchEvent(new PageTransitionEvent('pageshow')),1", ^(id) {
      after(800, done);
    });
  }, @"shows.length===2", false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[]);
    is(seen, @"p", @RGB_NONE);
  }});

  steps.push_back({"the boosts once more", ^(Done done) {
    set_plan({kA, kB, kC, kJ, kP}, done);
  }, [NSString stringWithFormat:count, 2], false, false, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@CSS_A, @CSS_B]);
  }});

  // The lever a page had before tab/111: the plan attribute saying "no boost
  // is current" took every boost off at the next refresh, and a <style> with
  // the old names was taken for a boost's (rewritten, moved or removed).
  steps.push_back({"the page forges the old markers", ^(Done done) {
    eval(@"(()=>{document.documentElement.setAttribute('data-rearc-abi-plan','[]');"
          "for(const [id,order] of [['rearc-boost-" ID_A "','9'],['rearc-boost-forged','-1']]){"
          "const s=document.createElement('style');s.id=id;s.setAttribute('data-rearc-abi','');"
          "s.setAttribute('data-rearc-order',order);document.head.prepend(s);}return 1;})()", ^(id) {
      assert(ReArcTabRefreshStyles(tab) == REARC_OK);
      eval(@"history.replaceState({},'','/fp01?forged'),dispatchEvent(new PageTransitionEvent('pageshow')),1", ^(id) {
        after(1200, done);
      });
    });
  }, @"location.search==='?forged'", false, true, ^(NSDictionary* seen) {
    is(seen, @"styles", @[@"", @"", @CSS_A, @CSS_B]);
    is(seen, @"p", @RGB_B);
    is(seen, @"attributes", @"4,4,0,0");
    is(seen, @"named", @[@"id=rearc-boost-forged,data-rearc-abi=,data-rearc-order=-1|",
                         @"id=rearc-boost-" ID_A ",data-rearc-abi=,data-rearc-order=9|"]);
    expect([seen[@"found"] containsObject:@"HTML data-rearc-abi-plan=[]"],
           @"the attribute the page wrote was changed");
    is(seen, @"globals", @[]);
    is(seen, @"adopted", @0);
  }});
}

static void page_message(void*, const ReArcPageMessage* message) {
  printf("MESSAGE boost=%s %s\n", message->boost_id, message->json);
  if (strcmp(message->boost_id, ID_J)) {
    return;
  }
  ++messages;
  last_message = [NSJSONSerialization
      JSONObjectWithData:[NSData dataWithBytes:message->json
                                        length:strlen(message->json)]
                 options:0
                   error:nil];
}

static void tab_event(void*, const ReArcTabEvent*) {}

static void ready(void*, uint64_t profile) {
  printf("ENGINE bridge %s abi 1.%u boost_styles_unmarked=%d\n",
         ReArcEngineBridgeVersion(), ReArcEngineABIMinorVersion(),
         ReArcEngineHasFeature("boost_styles_unmarked"));
  assert(report || ReArcEngineHasFeature("boost_styles_unmarked"));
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
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == REARC_OK);
  build_steps();
  run();
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    setbuf(stdout, nullptr);
    // No Dock tile and no menu bar, before Chromium makes the application.
    ProcessSerialNumber process = {0, kCurrentProcess};
    TransformProcessType(&process, kProcessTransformToUIElementApplication);
    report = getenv("REARC_BOOST_MARKERS_REPORT") != nullptr;
    port = getenv("REARC_TEST_PORT");
    ReArcCallbacks callbacks{ready, tab_event, nullptr, nullptr};
    ReArcEngineSetPageMessageCallback(page_message, nullptr);
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    // A release engine drops --host-resolver-rules without this (ABI 1.56),
    // and then does its first-run network work; the runner's audit refuses it.
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    const int code = ReArcEngineRun(argc, argv);
    assert(code == 0 && stopped);
    return code;
  }
}
