#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <string>

// The wire check of security's Mac findings MS-01, MS-02 and MS-06 (2026-12-05): typing in the
// command bar makes the ENGINE ask no search engine for suggestions. The shell asks for them
// itself, through a session with no cookies (shell/Sources/ReArc/CommandBar/CommandBarServices.swift).
//
// This host stands where the shell stands. For each keystroke of "weather today" it makes exactly
// the engine calls the shell's command bar makes (ChromiumCommandBarServices.query): the history
// query and the URL-vs-search decision. It never calls ReArcAutocompleteStart while it types.
//   1. "default": with the profile's own default search, as a new profile has it (Google);
//   2. "loopback": with a default search whose suggest address is the runner's loopback server,
//      so a request would arrive there and be seen, cookies and all;
//   3. "control": then, once, the call the shell no longer makes, ReArcAutocompleteStart. It
//      shows that the runner would have seen a request (the server gets one), and what the
//      engine's own suggest carries.
// The runner (run_c_abi.py, kind no_suggest) reads the times printed here against its server's
// record and the net log. A release engine keeps the resolver rules only after
// ReArcEngineAllowTestSwitches, so this kind runs on the engine that ships.

static uint64_t profile, tab, control_query;
static bool committed, loaded, stopped;
static int pending;
static size_t typed_length;
static std::string base, phase;
static const char* const kWords = "weather today";
static void (*after_typing)();

static long long now_ms() { return (long long)([[NSDate date] timeIntervalSince1970] * 1000); }
static void later(double seconds, void (*work)()) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ work(); });
}
static void type_next();
static void keystroke_answered() {
  if (--pending == 0) later(0.06, type_next);
}
// One keystroke as the command bar sends it to the engine, then the next.
static void type_next() {
  if (typed_length == strlen(kWords)) {
    // Longer than Chromium's own pause before a suggest request: one would have left by now.
    later(3, [] {
      printf("NOSUGGEST %s typing-end %lld\n", phase.c_str(), now_ms());
      after_typing();
    });
    return;
  }
  std::string text(kWords, ++typed_length);
  pending = 2;
  assert(ReArcHistoryQuery(profile, text.c_str(), 50, [](void*, ReArcStatus s, uint64_t, const ReArcHistoryEntry*, size_t) {
    assert(s == REARC_OK);
    keystroke_answered();
  }, nullptr) == REARC_OK);
  assert(ReArcSearchClassifyInput(profile, text.c_str(), [](void*, ReArcStatus s, uint64_t, const ReArcInputClassification* c) {
    assert(s == REARC_OK);
    if (typed_length == strlen(kWords))
      printf("NOSUGGEST %s classified kind=%u url=%s\n", phase.c_str(), c ? c->kind : 0, c ? c->destination_url : "");
    keystroke_answered();
  }, nullptr) == REARC_OK);
}
static void type_words(const char* name, void (*then)()) {
  phase = name;
  typed_length = 0;
  after_typing = then;
  printf("NOSUGGEST %s typing-start %lld\n", name, now_ms());
  type_next();
}
static void finish() {
  assert(ReArcAutocompleteStop(profile) == REARC_OK);  // Idle: no callback.
  assert(ReArcTabClose(tab, true, [](void*, ReArcStatus s, bool) {
    assert(s == REARC_OK);
    if (getenv("REARC_NO_SUGGEST_SKIP_SHUTDOWN")) {
      // Seen 2026-12-05 on the release engine: ReArcEngineShutdown after this host's calls ends in
      // Chromium's teardown watchdog (exit code 2), as a release engine with --load-extension does
      // (c_abi_otr_actions_host.mm). The shutdown is not this host's subject.
      puts("NOSUGGEST shutdown not run (REARC_NO_SUGGEST_SKIP_SHUTDOWN: a release engine ends in Chromium's teardown watchdog)");
      puts("NOSUGGEST typed with the default search and with a loopback one, then the control PASS");
      fflush(stdout);
      _exit(0);
    }
    assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool c) {
      assert(s == REARC_OK && !c);
      stopped = true;
      puts("NOSUGGEST typed with the default search and with a loopback one, then the control PASS");
    }, nullptr) == REARC_OK);
  }, nullptr) == REARC_OK);
}
static void control_phase() {
  printf("NOSUGGEST control-start %lld\n", now_ms());
  assert(ReArcAutocompleteStart(profile, kWords, 1, [](void*, const ReArcAutocompleteResult* r) {
    if (!r->done) return;
    assert(r->query_id == control_query);
    bool remote = false;
    for (size_t i = 0; i < r->count; ++i)
      if (r->matches[i].kind == 2 && std::string(r->matches[i].contents).find("suggestion one") != std::string::npos) remote = true;
    printf("NOSUGGEST control-end %lld status=%d matches=%zu remote=%d\n", now_ms(), r->status, r->count, remote);
    // Not from inside the query's own callback: the tab goes first, then the engine.
    later(2, finish);
  }, nullptr, &control_query) == REARC_OK && control_query);
}
static void loopback_phase() {
  static std::string search, suggest;
  search = base + "/search?q=%s";
  suggest = base + "/suggest?q=%s";
  ReArcSearchProvider local{"ReArc Test", "rearctest", search.c_str(), suggest.c_str(), false, false};
  assert(ReArcSearchSetDefaultProvider(profile, &local, [](void*, ReArcStatus s, bool c) {
    assert(s == REARC_OK && !c);
    assert(ReArcSearchGetDefaultProvider(profile, [](void*, ReArcStatus s, uint64_t, const ReArcSearchProvider* p) {
      assert(s == REARC_OK && p && std::string(p->suggest_url) == base + "/suggest?q=%s");
      printf("NOSUGGEST loopback provider search=%s suggest=%s\n", p->search_url, p->suggest_url);
      // A pause before the control, so the runner can tell the control's request from the typing
      // by its time alone (the net log's clock and this one are a millisecond or two apart).
      type_words("loopback", [] { later(1, control_phase); });
    }, nullptr) == REARC_OK);
  }, nullptr) == REARC_OK);
}
static void default_phase() {
  assert(ReArcSearchGetDefaultProvider(profile, [](void*, ReArcStatus s, uint64_t, const ReArcSearchProvider* p) {
    assert(s == REARC_OK && p);
    // The engine's own suggest address for the profile's default search: what its SearchProvider would ask.
    printf("NOSUGGEST default provider name=%s keyword=%s search=%s suggest=%s\n", p->name, p->keyword, p->search_url, p->suggest_url);
    type_words("default", loopback_phase);
  }, nullptr) == REARC_OK);
}
static void event(void*, const ReArcTabEvent* e) {
  if (e->tab_id != tab) return;
  if (e->kind == 3 && std::string(e->url).starts_with("http")) committed = true;
  if (e->kind != 1 || !(e->changes & 4) || e->is_loading || !committed || loaded) return;
  loaded = true;
  // The page has set the profile's cookie for the loopback site. What a start asks on its own
  // is over before the typing begins.
  later(3, default_phase);
}
static void ready(void*, uint64_t id) {
  profile = id;
  assert(ReArcEngineABIMinorVersion() >= 26 && ReArcEngineHasFeature("search_autocomplete") && ReArcEngineHasFeature("history_query"));
  assert(ReArcTabCreate(profile, 1, (base + "/visit-a").c_str(), &tab) == REARC_OK);
}
int main(int argc, const char** argv) { @autoreleasepool {
  // Off screen: no Dock tile, no menu bar, never the active app.
  {ProcessSerialNumber process={0,kCurrentProcess};TransformProcessType(&process,kProcessTransformToUIElementApplication);}
  setbuf(stdout, nullptr);
  base = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
  ReArcCallbacks c{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &c, nullptr) == REARC_OK);
  // A release engine drops the resolver rules without this, and would then reach the network.
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int result = ReArcEngineRun(argc, argv);
  assert(!result && stopped);
  return result;
}}
