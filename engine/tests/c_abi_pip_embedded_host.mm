#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <functional>
#include <string>
// Wave 32 (pip_embedded, ABI 1.43): with a video overlay callback, PiP renders
// into an engine NSView the host parents. Steps: 1 recorded WebM plays and the
// media actions offer PiP; host enter -> created (+1 view) and shown; bounds,
// natural size, pixels read back advancing while the tab's view is hidden; 2 pause and
// 3 play through the overlay; 4 back to tab -> hidden + PiP phase 2; 5 enter
// again on the same overlay; 7 and 8, the page itself (security's condition on
// tab/048 at Chromium 160, REVIEW-BUMP-160-tab-048-components-helpers.md): a
// script calls window.focus() and then document.exitPictureInPicture(), and,
// after the host has entered again, the two in the other order. The picture
// leaves each time (hidden, PiP phase 1) and the host is NOT told to show the
// tab (no phase 2): only the picture's own "back to tab" asks for that. 9 enter
// a last time; 6 tab close -> hidden then closed. No input.
// tab/118 (pip_embedded_in_view): the pixels read back are the compositor's
// copy, which showed the video while the view was black on screen in every
// host (the view was flipped, so the picture was drawn below it). So step 1
// also reads the view's own layers: the layer that shows the GPU process's
// tree must start at the view's top-left corner, with nothing hidden above it.
static uint64_t tab, profile, overlay;
static NSWindow* window;
static NSWindow* pip_window;
static NSView* video;
static ReArcAttachment lease{};
static std::string base;
static int step, shown, hidden, focused, entered;
static bool stopped, requested, natural, closed_seen, tab_closed, available;
static uint32_t pixels[4];
static int pixel_reads;
static void after(double s, std::function<void()> f) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ f(); }); }
// The layer the picture comes through: the CALayerHost for the GPU process's
// tree, else (software compositing) the IOSurface layer, the one sublayer of
// DisplayCALayerTree's flipped layer.
static CALayer* remote_layer(CALayer* layer) {
  if ([layer isKindOfClass:NSClassFromString(@"CALayerHost")]) return layer;
  for (CALayer* sublayer in layer.sublayers) {
    if (CALayer* found = remote_layer(sublayer)) return found;
  }
  return nil;
}
// What the view presents, from its layers. The GPU process's tree is drawn to
// the right and down the screen from the remote layer's origin, whatever is
// flipped above it, so the picture is in the view only when that origin is the
// view's top-left corner. Before tab/118 it was the bottom-left one.
static void check_presented_in_view() {
  assert(ReArcEngineHasFeature("pip_embedded_in_view"));
  CALayer* root = video.layer;
  assert(root && !video.isFlipped);
  CALayer* picture = remote_layer(root) ?: root.sublayers.firstObject.sublayers.firstObject;
  assert(picture);
  for (CALayer* layer = picture; layer; layer = layer.superlayer) assert(!layer.hidden && layer.opacity > 0);
  const CGPoint origin = [picture convertPoint:CGPointZero toLayer:root];
  // The root's coordinates run down the screen when the flips on it and above it leave one.
  const CGFloat top = [root contentsAreFlipped] ? CGRectGetMinY(root.bounds) : CGRectGetMaxY(root.bounds);
  printf("PIP EMBEDDED %s origin (%.1f, %.1f) in a %.0f x %.0f view whose top-left is (%.1f, %.1f)\n",
         NSStringFromClass([picture class]).UTF8String, origin.x, origin.y, root.bounds.size.width, root.bounds.size.height,
         CGRectGetMinX(root.bounds), top);
  assert(fabs(origin.x - CGRectGetMinX(root.bounds)) <= 0.5 && fabs(origin.y - top) <= 0.5);
  assert([picture contentsAreFlipped]);
  // The frame the picture takes (the view's size, down the screen from that origin) lies within the
  // view: nothing of a page's video is drawn outside the view the host was handed (security
  // PRE-video-leave-modes-tab-118.md §3, §6).
  const CGSize size = root.bounds.size;
  const CGRect frame = [root contentsAreFlipped] ? CGRectMake(origin.x, origin.y, size.width, size.height)
                                                 : CGRectMake(origin.x, origin.y - size.height, size.width, size.height);
  printf("PIP EMBEDDED picture frame (%.1f, %.1f, %.1f, %.1f) in view bounds (%.1f, %.1f, %.1f, %.1f)\n", frame.origin.x, frame.origin.y,
         frame.size.width, frame.size.height, root.bounds.origin.x, root.bounds.origin.y, size.width, size.height);
  assert(CGRectContainsRect(CGRectInset(root.bounds, -0.5, -0.5), frame));
  puts("PIP EMBEDDED the picture's layer starts at the view's top-left corner and its frame lies within the view PASS");
}
// Four reads of the view's composited centre pixel, 0.5 s apart: the video
// (not black) and changing (the fixture's colour changes every 50 ms).
static void read_pixel() {
  assert(ReArcVideoOverlayReadPixel(overlay, [](void*, ReArcStatus s, uint32_t rgba) {
    printf("PIP EMBEDDED pixel %d status=%d rgba=%08X\n", pixel_reads, s, rgba);
    assert(s == REARC_OK);
    pixels[pixel_reads++] = rgba;
    if (pixel_reads < 4) { after(0.5, read_pixel); return; }
    bool changed = false, video = false;
    for (int i = 0; i < 4; ++i) {
      changed |= pixels[i] != pixels[0];
      video |= ((pixels[i] >> 8) & 0xFFFFFF) > 0x101010;
    }
    assert(changed && video);
    puts("PIP EMBEDDED frames advance in the view while the tab is hidden PASS");
    check_presented_in_view();
    step = 2;
    assert(ReArcVideoOverlayAction(overlay, 11) == REARC_OK);  // pause
  }, nullptr) == REARC_OK);
}
// Steps 7 and 8: what the page does itself. `order` 1: focus, then exit; 2: exit, then focus.
// Evaluations carry no user activation (ReArcTabEvaluateScript2), so Blink may refuse the
// focus() before it reaches the browser; the runner counts the activations the bridge saw in
// these steps (ReArcTabDelegate::ActivateContents, --vmodule=tab_delegate=1) and prints the
// number. On the 160.0.8195.20 release engine it is 0 (2026-12-13): Blink refuses both.
static void enter();
static void page_leaves(int order) {
  const int hidden_before = hidden;
  const char* script = order == 1
      ? "(() => { window.focus(); return document.exitPictureInPicture().then(() => 'out'); })()"
      : "(() => { const left = document.exitPictureInPicture(); window.focus(); return left.then(() => 'out'); })()";
  static int running;
  static int before;
  running = order;
  before = hidden_before;
  assert(ReArcTabEvaluateScript2(tab, script, 1, nullptr, 20000, [](void*, const ReArcScriptResult* r) {
    printf("PIP EMBEDDED page order %d: status=%d %s\n", running, r->status, r->json ? r->json : (r->error_json ? r->error_json : ""));
    assert(r->status == 0);
    // Long after the task of the exit, and of any posted clear: phase 2 would have come by now.
    after(2.0, [] {
      assert(hidden == before + 1);
      if (focused != 1) {
        printf("PIP EMBEDDED FAIL: the page's own %s made the bridge ask the host to show the tab (phase 2)\n",
               running == 1 ? "focus() then exitPictureInPicture()" : "exitPictureInPicture() then focus()");
      }
      assert(focused == 1);
      printf("PIP EMBEDDED the page's own %s leaves the picture and asks the host for nothing (phases 0 and 1, no 2) PASS\n",
             running == 1 ? "focus() then exitPictureInPicture()" : "exitPictureInPicture() then focus()");
      step = running == 1 ? 8 : 9;
      enter();
    });
  }, nullptr) == 0);
}
static void finish() {
  assert(closed_seen && tab_closed && shown == 4 && hidden == 4 && focused == 1 && entered == 4 && natural);
  assert(ReArcVideoOverlayAction(overlay, 0) == REARC_NOT_FOUND);
  ReArcViewRelease(lease.native_view);
  assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) { assert(s == 0 && !c); stopped = true;
    puts("PIP EMBEDDED media actions + created/shown + bounds + frames while hidden + picture in the view + pause/play + back to tab + reuse + "
         "the page's own focus and exit in both orders + close PASS"); }, nullptr) == 0);
}
static void enter() {
  assert(ReArcTabSetPictureInPicture(tab, true) == REARC_OK);
}
// The recorded file plays (step 1) and PiP is available, in either order.
static void enter_when_ready() {
  if (step != 1 || !available || requested) return;
  requested = true;
  enter();
}
static void overlay_event(void*, const ReArcVideoOverlayEvent* e) {
  if (e->kind != 6) printf("OVERLAY step=%d kind=%u id=%llu playback=%u buttons=0x%x\n", step, e->kind, e->overlay_id, e->playback, e->buttons);
  assert(e->tab_id == tab && e->profile_id == profile && e->content_generation == 1);
  switch (e->kind) {
    case 0:
      assert(step == 1 && !overlay && e->view);
      overlay = e->overlay_id;
      video = (__bridge_transfer NSView*)e->view;
      pip_window = [[NSWindow alloc] initWithContentRect:NSMakeRect(520, 0, 320, 180) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
      video.frame = pip_window.contentView.bounds;
      [pip_window.contentView addSubview:video];
      [pip_window orderFront:nil];
      return;
    case 1:
      assert(e->overlay_id == overlay);
      ++shown;
      if (shown == 1) {
        assert(step == 1);
        assert(ReArcVideoOverlaySetBounds(overlay, 0, 0, 0, 180) == REARC_INVALID_ARGUMENT);
        assert(ReArcVideoOverlaySetBounds(overlay + 1000, 520, 0, 320, 180) == REARC_NOT_FOUND);
        assert(ReArcVideoOverlaySetBounds(overlay, 520, 0, 320, 180) == REARC_OK);
        assert(ReArcVideoOverlayAction(overlay, 99) == REARC_INVALID_ARGUMENT);
        // The tab's own view is hidden: the video still renders, into this view.
        assert(ReArcViewSetVisible(tab, lease.attachment_id, false) == 0);
        assert(ReArcVideoOverlayReadPixel(overlay, nullptr, nullptr) == REARC_INVALID_ARGUMENT);
        assert(ReArcVideoOverlayReadPixel(overlay + 1000, [](void*, ReArcStatus, uint32_t) { assert(false); }, nullptr) == REARC_NOT_FOUND);
        after(1.0, read_pixel);
      } else if (shown == 2) {
        assert(step == 5);
        step = 7;
        after(1.0, [] { page_leaves(1); });
      } else if (shown == 3) {
        assert(step == 8);
        after(1.0, [] { page_leaves(2); });
      } else {
        assert(shown == 4 && step == 9);
        step = 6;
        after(1.0, [] { assert(ReArcTabClose(tab, true, [](void*, ReArcStatus s, bool c) {
          assert(s == 0 && !c); tab_closed = true; after(1.0, finish); }, nullptr) == 0); });
      }
      return;
    case 2:
      assert(e->overlay_id == overlay);
      ++hidden;
      if (hidden == 1) {
        assert(step == 4 && ReArcVideoOverlayAction(overlay, 0) == REARC_INVALID_STATE);
      } else if (hidden == 2 || hidden == 3) {
        // The page left by itself (steps 7 and 8).
        assert(step == (hidden == 2 ? 7 : 8));
      } else {
        // Tab close: the overlay may already be gone with its controller.
        assert(step == 6);
        ReArcStatus late = ReArcVideoOverlayAction(overlay, 0);
        assert(late == REARC_INVALID_STATE || late == REARC_NOT_FOUND);
      }
      return;
    case 3:
      assert(e->overlay_id == overlay && step == 6 && hidden == 4);
      closed_seen = true;
      [video removeFromSuperview];
      video = nil;
      return;
    case 4:
      assert(e->width > 0 && e->height > 0);
      natural = true;
      return;
    case 5:
      assert(e->buttons & REARC_VIDEO_OVERLAY_BUTTON_PLAY_PAUSE);
      if (step == 2 && e->playback == 1) { step = 3; assert(ReArcVideoOverlayAction(overlay, 10) == REARC_OK); }
      else if (step == 3 && e->playback == 0) { step = 4; assert(ReArcVideoOverlayAction(overlay, 7) == REARC_OK); }
      return;
    default:
      return;
  }
}
static void pip(void*, const ReArcPictureInPictureEvent* e) {
  printf("PIP step=%d phase=%u\n", step, e->phase);
  assert(e->tab_id == tab);
  if (e->phase == 0) ++entered;
  if (e->phase == 2) {
    ++focused;
    if (step != 4) return;  // steps 7 and 8 report it and fail
    assert(hidden == 1);
    step = 5;
    after(0.5, enter);
  }
}
static void service(void*, const ReArcServiceEvent* e) {
  if (e->tab_id != tab || e->kind != 1) return;
  uint32_t actions = 0;
  assert(ReArcTabGetMediaActions(tab, &actions) == REARC_OK);
  printf("PIP media step=%d available=%d active=%d playback=%u actions=0x%x\n", step, e->pip_available, e->pip_active, e->playback, actions);
  if (e->pip_available && !available) {
    assert(actions & REARC_MEDIA_ACTION_PICTURE_IN_PICTURE);
    assert(actions & REARC_MEDIA_ACTION_PAUSE);
    assert(!(actions & REARC_MEDIA_ACTION_NEXT_TRACK) && !(actions & REARC_MEDIA_ACTION_PREVIOUS_TRACK));
  }
  available = e->pip_available;
  enter_when_ready();
}
static void event(void*, const ReArcTabEvent* e) {
  if (e->tab_id != tab || e->kind != 1 || !(e->changes & 2)) return;
  std::string t = e->title;
  printf("TITLE step=%d %s\n", step, t.c_str());
  if (t == "pip:ready" && step == 0) {
    assert(ReArcTabEvaluateScript2(tab, "toFile()", 1, nullptr, 20000, [](void*, const ReArcScriptResult* r) {
      assert(r->status == 0); step = 1; enter_when_ready();
    }, nullptr) == 0);
  }
}
static void ready(void*, uint64_t p) {
  profile = p;
  assert(ReArcEngineABIMinorVersion() >= 43 && ReArcEngineHasFeature("pip_embedded"));
  uint32_t actions = 7;
  assert(ReArcTabGetMediaActions(424242, &actions) == REARC_TAB_NOT_FOUND);
  assert(ReArcTabGetMediaActions(424242, nullptr) == REARC_INVALID_ARGUMENT);
  ReArcEngineSetServiceCallback(service, nullptr);
  ReArcEngineSetPictureInPictureCallback(pip, nullptr);
  ReArcEngineSetVideoOverlayCallback(overlay_event, nullptr);
  assert(ReArcTabCreate(p, 1, (base + "/pip").c_str(), &tab) == 0);
  window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  assert(ReArcWindowRegister(1, (__bridge void*)window) == 0);
  assert(ReArcViewAttach(tab, 1, 400, 300, 1, &lease) == 0);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  [window makeKeyAndOrderFront:nil];
  assert(ReArcViewSetVisible(tab, lease.attachment_id, true) == 0);
}
int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
  base = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
  ReArcCallbacks c{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &c, nullptr) == 0);
  // A release engine drops --host-resolver-rules without this (ABI 1.56), and the runner refuses
  // a release-engine host that does not call it.
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int r = ReArcEngineRun(argc, argv); assert(r == 0 && stopped); return r;
}}
