#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <ctype.h>
#include <stdio.h>
#include <unistd.h>
#include <algorithm>
#include <functional>
#include <map>
#include <string>
#include <vector>

// Extension tab groups told to the host (extension_tab_groups_host, ABI 1.81,
// tab/116; security PRE-extension-tab-groups.md). run_c_abi.py loads two local
// unpacked fixtures, "grp one" and "grp two", with --load-extension. The host
// drives them from its page with chrome.runtime.sendMessage (their
// externally_connectable), so nothing is clicked.
//
// Tabs: a, b, c in logical window 1 (a on screen, as the shell's selected
// tab), d in window 2 (another space).
// 1. one groups a and b: created, then a and b joined, with one's ID.
// 2. one renames and recolours it: updated, title and colour index (orange 8).
// 3. Creator-only: two cannot update, move, group into, ungroup from or
//    regroup out of one's group ("No group with id: N.") and the host hears
//    nothing; two may still read it (get, query).
// 4. No echo: the person's edits (ReArcTabGroupSetProperties, ReArcTabSetGroup
//    in and out) reach one as tabGroups.onUpdated and tabs.onUpdated(groupId),
//    and the host hears nothing. A group stays in its window; bad values are
//    refused.
// 5. A late host: ReArcTabGroupsGet lists the group and its tabs.
// 6. one ungroups c: tab left. The person hands the group over
//    (ReArcTabGroupRemove): one sees its tabs leave and onRemoved, the host
//    hears nothing, and one can no longer address the group.
// 7. one ungroups the last tab of a new group: tab left, then removed.
// 8. The host closes the last tab of a group in window 2: tab left, removed.
//
// Then, on an engine with extension_tab_group_ask (ABI 1.82, tab/122; security
// PRE-tab-122-extension-tab-group-ask.md), the ask. Everything above has run
// with no ask callback set, so it is also the check that an engine with the
// feature and no callback behaves as 1.81 did.
//  9. A join refused (a pane of a split view, pinned, an answer that is no
//     defined value): the exact text with the id the extension passed, the
//     whole call fails, no group, no tab moved, no event to the host or to
//     the extension.
// 10. A join allowed; a tab already in the target group is not asked; another
//     extension's group and an unknown tab are refused as before, not asked.
// 11. From inside an answer the host's group and window calls answer busy and
//     the setter is ignored. The host's own ReArcTabSetGroup is never asked.
// 12. A leave refused for a pane (the exact text, the whole call fails, no
//     event); a leave allowed for a tab the host calls pinned; a host answer
//     that is no defined value for a leave fails closed.
// 13. Every refusal carries only the id and the fixed words; every action
//     asked was 0 or 1 (an unknown action cannot be made by an extension's
//     call; the engine refuses one without asking). With the callback
//     cleared nothing is asked.
//
// Nothing is shown: a borderless window far off every screen, transparent,
// ordered behind, in a process with no Dock tile or menu bar. A release engine
// with --load-extension ends ReArcEngineShutdown in Chromium's teardown
// watchdog: REARC_GRP_SKIP_SHUTDOWN=1 leaves with _exit(0) after the checks.

static uint64_t profile, a, b, c, d;
static NSWindow* window;
static ReArcAttachment lease{};
static std::string base, one_id, two_id;
static bool stopped;
static std::map<uint64_t, bool> loaded;
static std::map<std::string, int> ext_tab;  // "a".."d" -> the extensions' tab ID

struct Seen {
  ReArcTabGroupEvent event;
  std::string title, extension_id;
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

static void group_event(void*, const ReArcTabGroupEvent* e) {
  Seen s{*e, e->title ? e->title : "", e->extension_id ? e->extension_id : ""};
  printf("GRP event #%zu kind=%u group=%d window=%d tab=%llu profile=%llu color=%u collapsed=%d title=\"%s\" extension=%s\n",
         seen.size() + 1, e->kind, e->group_id, e->window_id, e->tab_id, e->profile_id, e->color, e->collapsed,
         s.title.c_str(), s.extension_id.c_str());
  seen.push_back(s);
}

// One message to a fixture, answered {ok, value} or {ok:false, error}.
static std::function<void(NSDictionary*)> call_done;
static void call(const std::string& id, NSString* message, std::function<void(NSDictionary*)> done) {
  call_done = std::move(done);
  NSString* source = [NSString stringWithFormat:@"chrome.runtime.sendMessage('%s', %@)", id.c_str(), message];
  assert(ReArcTabEvaluateScript(a, source.UTF8String, 1, nullptr, 20000,
      [](void*, ReArcStatus s, uint64_t, uint64_t, const char* json, const char* error) {
        if (s) printf("GRP call status=%d %s\n", s, error ? error : "");
        assert(s == REARC_OK && json);
        NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
        assert([r isKindOfClass:NSDictionary.class]);
        auto done = std::move(call_done);
        done(r);
      }, nullptr) == REARC_OK);
}
static void expect_refused(const std::string& id, NSString* message, int group, std::function<void()> then) {
  call(id, message, [message, group, then](NSDictionary* r) {
    printf("GRP two %s -> %s\n", message.UTF8String, [[r description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    assert(![r[@"ok"] boolValue]);
    NSString* want = [NSString stringWithFormat:@"No group with id: %d.", group];
    assert([r[@"error"] isEqualToString:want]);
    then();
  });
}
static NSArray* log_of(NSDictionary* r) { assert([r[@"ok"] boolValue]); return r[@"value"]; }
static NSString* tabs_json(std::initializer_list<const char*> names) {
  NSMutableArray* ids = [NSMutableArray array];
  for (auto n : names) [ids addObject:@(ext_tab.at(n))];
  return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:ids options:0 error:nil] encoding:NSUTF8StringEncoding];
}
static const Seen& at(size_t i) { assert(i < seen.size()); return seen[i]; }

static void ask_stage();

static void finish() {
  ReArcEngineSetTabGroupCallback(nullptr, nullptr);
  if (getenv("REARC_GRP_SKIP_SHUTDOWN")) {
    puts("GRP shutdown not run (REARC_GRP_SKIP_SHUTDOWN: a release engine with --load-extension ends in Chromium's teardown watchdog)");
    puts("EXTENSION TAB GROUPS PASS");
    fflush(stdout);
    _exit(0);
  }
  assert(ReArcEngineShutdown(true, [](void*, ReArcStatus s, bool closing) {
    assert(s == REARC_OK && !closing);
    ReArcViewRelease(lease.native_view);
    stopped = true;
    puts("EXTENSION TAB GROUPS PASS");
  }, nullptr) == REARC_OK);
}

static int G, G2, G3;

// MARK: The ask (tab/122, ABI 1.82)

struct Asked { uint64_t tab; uint32_t action; };
static std::vector<Asked> asked;
// The host's answers, by tab and action; a tab not named is allowed.
static std::map<std::pair<uint64_t, uint32_t>, uint32_t> answers;
// Run once from inside the next answer.
static std::function<void()> inside_ask;
static std::vector<std::string> refusals;
static int GA;

static uint32_t ask(void*, uint64_t tab, uint32_t action) {
  asked.push_back({tab, action});
  printf("GRP ask #%zu tab=%llu action=%u\n", asked.size(), tab, action);
  if (inside_ask) {
    auto f = std::move(inside_ask);
    inside_ask = nullptr;
    f();
  }
  auto it = answers.find({tab, action});
  return it == answers.end() ? (uint32_t)REARC_TAB_GROUP_ALLOW : it->second;
}

// A call that must fail with exactly `want`.
static void expect_error(const std::string& id, NSString* message, NSString* want, std::function<void()> then) {
  call(id, message, [message, want, then](NSDictionary* r) {
    printf("GRP ask %s -> %s\n", message.UTF8String, [[r description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    assert(![r[@"ok"] boolValue]);
    assert([r[@"error"] isEqualToString:want]);
    if ([want hasPrefix:@"Tab "]) refusals.push_back(want.UTF8String);
    then();
  });
}
static void expect_ok(const std::string& id, NSString* message, std::function<void(NSDictionary*)> then) {
  call(id, message, [message, then](NSDictionary* r) {
    if (![r[@"ok"] boolValue]) printf("GRP ask %s -> %s\n", message.UTF8String, [[r description] UTF8String]);
    assert([r[@"ok"] boolValue]);
    then(r);
  });
}
// Each tab's groupId as the extension sees it, by name.
static void group_ids(std::function<void(std::map<std::string, int>)> then) {
  call(one_id, @"{op:'tabs'}", [then](NSDictionary* r) {
    assert([r[@"ok"] boolValue]);
    std::map<std::string, int> ids;
    for (NSDictionary* t in r[@"value"]) {
      for (const auto& [name, id] : ext_tab) if ([t[@"id"] intValue] == id) ids[name] = [t[@"groupId"] intValue];
    }
    then(ids);
  });
}
// The extension's log since it was last read holds no group event.
static void expect_quiet_log(std::function<void()> then) {
  call(one_id, @"{op:'log'}", [then](NSDictionary* l) {
    NSArray* log = log_of(l);
    if (log.count) printf("GRP ask: one's log: %s\n", [[log description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    assert(log.count == 0);
    then();
  });
}
static NSString* tab_text(const char* name, const char* words) {
  return [NSString stringWithFormat:@"Tab %d %s", ext_tab.at(name), words];
}
static const char* const kSplitJoin = "is in a split view and can't be grouped on its own.";
static const char* const kPinnedJoin = "is pinned and can't be grouped.";
static const char* const kSplitLeave = "is in a split view and can't be ungrouped.";
static const char* const kNoReason = "can't be grouped.";

static std::vector<std::function<void(std::function<void()>)>> ask_steps;
static void run_ask(size_t i) {
  if (i == ask_steps.size()) {
    puts("GRP ask: every step PASS");
    finish();
    return;
  }
  ask_steps[i]([i] { run_ask(i + 1); });
}

static void ask_stage() {
  if (!ReArcEngineHasFeature("extension_tab_group_ask")) {
    puts("GRP ask: extension_tab_group_ask not advertised: not run");
    finish();
    return;
  }
  assert(ReArcEngineABIMinorVersion() >= 82);
  // Tabs a, b and c are left, in window 1, in no group (steps 6 to 8 ended every group).
  ask_steps = {
    [](auto next) {
      group_ids([next](auto ids) {
        assert(ids.size() == 3 && ids.at("a") == -1 && ids.at("b") == -1 && ids.at("c") == -1);
        call(one_id, @"{op:'log'}", [next](NSDictionary*) {
          ReArcEngineSetTabGroupAskCallback(ask, nullptr);
          next();
        });
      });
    },
    // 9. A join refused for the second tab named: the whole call fails.
    [](auto next) {
      const size_t quiet = seen.size();
      answers = {{{b, REARC_TAB_GROUP_ACTION_JOIN}, REARC_TAB_GROUP_REFUSE_SPLIT}};
      expect_error(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a", "b"})], tab_text("b", kSplitJoin), [next, quiet] {
        assert(asked.size() == 2 && asked[0].tab == a && asked[0].action == REARC_TAB_GROUP_ACTION_JOIN && asked[1].tab == b &&
               asked[1].action == REARC_TAB_GROUP_ACTION_JOIN);
        later(0.5, [next, quiet] {
          assert(seen.size() == quiet);
          call(one_id, @"{op:'query'}", [next](NSDictionary* q) {
            assert([q[@"ok"] boolValue] && [q[@"value"] count] == 0);
            group_ids([next](auto ids) {
              assert(ids.at("a") == -1 && ids.at("b") == -1);
              expect_quiet_log([next] {
                puts("GRP 9: a join refused for a pane: the exact text with the id the extension passed; no group, the other tab "
                     "not moved, no event to the host or to the extension PASS");
                next();
              });
            });
          });
        });
      });
    },
    [](auto next) {
      const size_t quiet = seen.size();
      answers = {{{a, REARC_TAB_GROUP_ACTION_JOIN}, REARC_TAB_GROUP_REFUSE_PINNED}};
      expect_error(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a"})], tab_text("a", kPinnedJoin), [next, quiet] {
        // An answer that is no defined value: a host fault fails closed, with no reason.
        answers = {{{a, REARC_TAB_GROUP_ACTION_JOIN}, 7}};
        expect_error(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a"})], tab_text("a", kNoReason), [next, quiet] {
          later(0.5, [next, quiet] {
            assert(seen.size() == quiet);
            expect_quiet_log([next] {
              puts("GRP 9: a join refused for a pinned tab, and for an answer that is no defined value (no reason given) PASS");
              next();
            });
          });
        });
      });
    },
    // 10. Allowed; a tab already in the target group is not asked.
    [](auto next) {
      const size_t start = seen.size(), before = asked.size();
      answers.clear();
      expect_ok(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a", "b"})], [next, start, before](NSDictionary* r) {
        GA = [r[@"value"] intValue];
        assert(asked.size() == before + 2);
        after([start] { return seen.size() >= start + 3; }, [next, start] {
          assert(at(start).event.kind == 0 && at(start).event.group_id == GA && at(start + 1).event.kind == 3 && at(start + 2).event.kind == 3);
          const size_t n = asked.size();
          expect_ok(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"a"}), GA], [next, n](NSDictionary*) {
            assert(asked.size() == n);
            // One more tab into the group: only that tab is asked.
            expect_ok(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"a", "c"}), GA], [next, n](NSDictionary*) {
              assert(asked.size() == n + 1 && asked.back().tab == c && asked.back().action == REARC_TAB_GROUP_ACTION_JOIN);
              puts("GRP 10: an allowed join makes the group as before; a tab already in the target group is not asked PASS");
              next();
            });
          });
        });
      });
    },
    // Refused as before, and before the host is asked.
    [](auto next) {
      const size_t n = asked.size();
      expect_error(two_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"c"}), GA],
                   [NSString stringWithFormat:@"No group with id: %d.", GA], [next, n] {
        expect_error(two_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"a"})],
                     [NSString stringWithFormat:@"No group with id: %d.", GA], [next, n] {
          expect_error(one_id, @"{op:'group',tabIds:[999999]}", @"No tab with id: 999999.", [next, n] {
            expect_error(one_id, @"{op:'ungroup',tabIds:[999999]}", @"No tab with id: 999999.", [next, n] {
              assert(asked.size() == n);
              puts("GRP 10: another extension's group and an id that names no tab answer as before, and the host is not asked PASS");
              next();
            });
          });
        });
      });
    },
    // 11. From inside an answer.
    [](auto next) {
      static ReArcStatus set_group, set_properties, remove, set_window;
      static bool ran;
      ran = false;
      inside_ask = [] {
        set_group = ReArcTabSetGroup(c, -1);
        set_properties = ReArcTabGroupSetProperties(GA, "inside", -1, -1);
        remove = ReArcTabGroupRemove(GA);
        set_window = ReArcTabSetExtensionWindow(c, 1, false, true);
        ReArcEngineSetTabGroupAskCallback(nullptr, nullptr);  // ignored
        ran = true;
      };
      const size_t start = seen.size(), n = asked.size();
      answers.clear();
      expect_ok(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"c"})], [next, start, n](NSDictionary*) {
        assert(ran && set_group == REARC_BUSY && set_properties == REARC_BUSY && remove == REARC_BUSY && set_window == REARC_BUSY);
        assert(asked.size() == n + 1 && asked.back().tab == c && asked.back().action == REARC_TAB_GROUP_ACTION_LEAVE);
        after([start] { return seen.size() >= start + 1; }, [next, start] {
          assert(at(start).event.kind == 4 && at(start).event.tab_id == c && at(start).event.group_id == GA);
          const size_t m = asked.size();
          // The setter was ignored: the next call is still asked.
          expect_ok(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"c"}), GA], [next, m](NSDictionary*) {
            assert(asked.size() == m + 1);
            puts("GRP 11: from inside an answer ReArcTabSetGroup, ReArcTabGroupSetProperties, ReArcTabGroupRemove and "
                 "ReArcTabSetExtensionWindow answer busy and change nothing, and the setter is ignored PASS");
            next();
          });
        });
      });
    },
    // The host's own call (the person's act) is never asked, and posts no host event.
    [](auto next) {
      after([] { return true; }, [next] {
        later(0.5, [next] {
          const size_t n = asked.size(), quiet = seen.size();
          assert(ReArcTabSetGroup(c, -1) == REARC_OK);
          assert(ReArcTabSetGroup(c, GA) == REARC_OK);
          assert(ReArcTabGroupSetProperties(GA, "Person", -1, -1) == REARC_OK);
          later(0.5, [next, n, quiet] {
            assert(asked.size() == n && seen.size() == quiet);
            call(one_id, @"{op:'log'}", [next](NSDictionary*) {
              puts("GRP 11: the host's own ReArcTabSetGroup and ReArcTabGroupSetProperties are never asked PASS");
              next();
            });
          });
        });
      });
    },
    // 12. A leave refused for a pane: the whole call fails.
    [](auto next) {
      const size_t quiet = seen.size(), n = asked.size();
      answers = {{{c, REARC_TAB_GROUP_ACTION_LEAVE}, REARC_TAB_GROUP_REFUSE_SPLIT}};
      expect_error(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"a", "c"})], tab_text("c", kSplitLeave), [next, quiet, n] {
        assert(asked.size() == n + 2 && asked[n].tab == a && asked[n].action == REARC_TAB_GROUP_ACTION_LEAVE && asked[n + 1].tab == c &&
               asked[n + 1].action == REARC_TAB_GROUP_ACTION_LEAVE);
        later(0.5, [next, quiet] {
          assert(seen.size() == quiet);
          group_ids([next](auto ids) {
            assert(ids.at("a") == GA && ids.at("c") == GA);
            expect_quiet_log([next] {
              puts("GRP 12: a leave refused for a pane: the exact text; the other tab named stays in the group; no tabs.onUpdated, "
                   "no event to the host PASS");
              next();
            });
          });
        });
      });
    },
    [](auto next) {
      // On a leave the host answers split only: pinned there is no defined value, and fails closed.
      answers = {{{c, REARC_TAB_GROUP_ACTION_LEAVE}, REARC_TAB_GROUP_REFUSE_PINNED}};
      expect_error(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"c"})], tab_text("c", kNoReason), [next] {
        // A tab the host calls pinned: refused for a join, allowed for a leave.
        answers = {{{a, REARC_TAB_GROUP_ACTION_JOIN}, REARC_TAB_GROUP_REFUSE_PINNED}};
        const size_t start = seen.size();
        expect_ok(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"a"})], [next, start](NSDictionary*) {
          after([start] { return seen.size() >= start + 1; }, [next, start] {
            assert(at(start).event.kind == 4 && at(start).event.tab_id == a && at(start).event.group_id == GA);
            expect_error(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"a"}), GA], tab_text("a", kPinnedJoin), [next] {
              // A tab in no group is not asked on a leave: nothing would change.
              const size_t n = asked.size();
              expect_ok(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"a"})], [next, n](NSDictionary*) {
                assert(asked.size() == n);
                puts("GRP 12: a leave is allowed for a tab the host calls pinned and refused for its join; an answer that is no "
                     "defined value for a leave fails closed; a tab in no group is not asked PASS");
                next();
              });
            });
          });
        });
      });
    },
    // 13. The messages and the actions; then no callback.
    [](auto next) {
      assert(refusals.size() >= 6);
      for (const auto& text : refusals) {
        // "Tab <digits> <one of the four fixed endings>" and nothing else.
        assert(text.rfind("Tab ", 0) == 0);
        size_t i = 4;
        while (i < text.size() && isdigit((unsigned char)text[i])) ++i;
        assert(i > 4 && i < text.size() && text[i] == ' ');
        const std::string rest = text.substr(i + 1);
        assert(rest == kSplitJoin || rest == kPinnedJoin || rest == kSplitLeave || rest == kNoReason);
      }
      for (const auto& one : asked) assert(one.action == REARC_TAB_GROUP_ACTION_JOIN || one.action == REARC_TAB_GROUP_ACTION_LEAVE);
      puts("GRP 13: every refusal carries only the id and the fixed words; every action asked was join or leave (an extension's "
           "call cannot make another: the engine refuses an unknown action without asking, which no host can drive) PASS");
      ReArcEngineSetTabGroupAskCallback(nullptr, nullptr);
      answers = {{{a, REARC_TAB_GROUP_ACTION_JOIN}, REARC_TAB_GROUP_REFUSE_SPLIT}};
      const size_t n = asked.size();
      expect_ok(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"a"}), GA], [next, n](NSDictionary*) {
        assert(asked.size() == n);
        puts("GRP 13: with the callback cleared nothing is asked and the call is allowed, as in ABI 1.81 PASS");
        assert(ReArcTabGroupRemove(GA) == REARC_OK);
        next();
      });
    },
  };
  run_ask(0);
}

// 8: the host closes the last tab of a group in window 2.
static void step8() {
  // Counted before the call: the engine posts the group's events before the extension's answer.
  const size_t start = seen.size();
  call(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"d"})], [start](NSDictionary* r) {
    assert([r[@"ok"] boolValue]);
    G3 = [r[@"value"] intValue];
    after([start] { return seen.size() >= start + 2; }, [start] {
      assert(at(start).event.kind == 0 && at(start).event.group_id == G3 && at(start).event.window_id == 2);
      assert(ReArcTabClose(d, true, [](void*, ReArcStatus s, bool) { assert(s == REARC_OK); }, nullptr) == REARC_OK);
      after([start] { return seen.size() >= start + 4; }, [start] {
        assert(at(start + 2).event.kind == 4 && at(start + 2).event.tab_id == d && at(start + 2).event.group_id == G3);
        assert(at(start + 3).event.kind == 2 && at(start + 3).event.group_id == G3);
        puts("GRP 8: the last tab of a group closes: tab left, then removed PASS");
        ask_stage();
      });
    });
  });
}

// 7: one ungroups the last tab of a new group.
static void step7() {
  const size_t start = seen.size();
  call(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"b"})], [start](NSDictionary* r) {
    assert([r[@"ok"] boolValue]);
    G2 = [r[@"value"] intValue];
    assert(G2 != G);
    after([start] { return seen.size() >= start + 2; }, [start] {
      call(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"b"})], [start](NSDictionary* u) {
        assert([u[@"ok"] boolValue]);
        after([start] { return seen.size() >= start + 4; }, [start] {
          assert(at(start).event.kind == 0 && at(start + 1).event.kind == 3 && at(start + 1).event.tab_id == b);
          assert(at(start + 2).event.kind == 4 && at(start + 2).event.tab_id == b && at(start + 2).event.group_id == G2);
          assert(at(start + 3).event.kind == 2 && at(start + 3).event.group_id == G2);
          puts("GRP 7: the extension ungroups a group's last tab: tab left, then removed PASS");
          step8();
        });
      });
    });
  });
}

// 6: one ungroups c, then the person hands the group over.
static void step6() {
  const size_t start = seen.size();
  call(one_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"c"})], [start](NSDictionary* r) {
    assert([r[@"ok"] boolValue]);
    after([start] { return seen.size() >= start + 1; }, [start] {
      assert(at(start).event.kind == 4 && at(start).event.tab_id == c && at(start).event.group_id == G);
      assert(at(start).extension_id == one_id);
      puts("GRP 6: the extension ungroups a tab: tab left, with its ID PASS");
      call(one_id, @"{op:'log'}", [start](NSDictionary*) {
        assert(ReArcTabGroupRemove(G) == REARC_OK);
        const size_t quiet = seen.size();
        later(1.0, [quiet] {
          assert(seen.size() == quiet);
          call(one_id, @"{op:'log'}", [](NSDictionary* l) {
            NSArray* log = log_of(l);
            printf("GRP one's log after the handover: %s\n", [[log description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
            bool left = false, removed = false;
            for (NSDictionary* e in log) {
              if ([e[@"e"] isEqualToString:@"tabGroup"] && [e[@"tab"] intValue] == ext_tab.at("a") && [e[@"groupId"] intValue] == -1) left = true;
              if ([e[@"e"] isEqualToString:@"removed"] && [e[@"id"] intValue] == G) removed = true;
            }
            assert(left && removed);
            call(one_id, [NSString stringWithFormat:@"{op:'get',groupId:%d}", G], [](NSDictionary* g) {
              assert(![g[@"ok"] boolValue]);
              puts("GRP 6: the handover ends the group: its tabs leave, onRemoved, no host event, and its creator can no longer address it PASS");
              step7();
            });
          });
        });
      });
    });
  });
}

// 5: a late host.
static void step5() {
  struct Listed { std::vector<ReArcTabGroupEvent> events; std::vector<std::string> titles, creators; } listed;
  assert(ReArcTabGroupsGet([](void* context, const ReArcTabGroupEvent* e) {
    auto* l = static_cast<Listed*>(context);
    l->events.push_back(*e);
    l->titles.push_back(e->title ? e->title : "");
    l->creators.push_back(e->extension_id ? e->extension_id : "");
  }, &listed) == REARC_OK);
  assert(ReArcTabGroupsGet(nullptr, nullptr) == REARC_INVALID_ARGUMENT);
  int groups = 0;
  std::vector<uint64_t> tabs;
  for (size_t i = 0; i < listed.events.size(); ++i) {
    const auto& e = listed.events[i];
    if (e.kind == 0) {
      ++groups;
      assert(e.group_id == G && listed.titles[i] == "Person" && e.color == 2 && e.collapsed && listed.creators[i] == one_id &&
             e.window_id == 1 && e.profile_id == profile);
      assert(tabs.empty());  // groups first
    } else {
      assert(e.kind == 3 && e.group_id == G);
      tabs.push_back(e.tab_id);
    }
  }
  std::sort(tabs.begin(), tabs.end());
  std::vector<uint64_t> want{a, c};
  std::sort(want.begin(), want.end());
  assert(groups == 1 && tabs == want);
  puts("GRP 5: ReArcTabGroupsGet lists the group, then its tabs, for a host that starts late PASS");
  step6();
}

// 4: the person's edits reach the extension; the host hears nothing back.
static void step4() {
  call(one_id, @"{op:'log'}", [](NSDictionary*) {
    const size_t quiet = seen.size();
    assert(ReArcTabGroupSetProperties(G, "Person", 2, 1) == REARC_OK);
    assert(ReArcTabSetGroup(c, G) == REARC_OK);
    assert(ReArcTabSetGroup(b, -1) == REARC_OK);
    // Refused: another window's tab, a colour out of range, an unknown group.
    assert(ReArcTabSetGroup(d, G) == REARC_INVALID_ARGUMENT);
    assert(ReArcTabGroupSetProperties(G, nullptr, 9, -1) == REARC_INVALID_ARGUMENT);
    assert(ReArcTabGroupSetProperties(G, nullptr, -1, 2) == REARC_INVALID_ARGUMENT);
    assert(ReArcTabGroupSetProperties(987654, "x", -1, -1) == REARC_NOT_FOUND);
    assert(ReArcTabSetGroup(c, 987654) == REARC_NOT_FOUND);
    // Nothing changed: OK and no extension event.
    assert(ReArcTabGroupSetProperties(G, "Person", -1, -1) == REARC_OK);
    puts("GRP 4: a group stays in its window; bad values and unknown groups are refused PASS");
    later(1.0, [quiet] {
      assert(seen.size() == quiet);
      call(one_id, @"{op:'log'}", [](NSDictionary* l) {
        NSArray* log = log_of(l);
        printf("GRP one's log after the person's edits: %s\n", [[log description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
        int updated = 0;
        bool c_in = false, b_out = false;
        for (NSDictionary* e in log) {
          if ([e[@"e"] isEqualToString:@"updated"]) {
            ++updated;
            assert([e[@"id"] intValue] == G && [e[@"title"] isEqualToString:@"Person"] && [e[@"color"] isEqualToString:@"red"] &&
                   [e[@"collapsed"] boolValue]);
          }
          if ([e[@"e"] isEqualToString:@"tabGroup"] && [e[@"tab"] intValue] == ext_tab.at("c") && [e[@"groupId"] intValue] == G) c_in = true;
          if ([e[@"e"] isEqualToString:@"tabGroup"] && [e[@"tab"] intValue] == ext_tab.at("b") && [e[@"groupId"] intValue] == -1) b_out = true;
        }
        assert(updated == 1 && c_in && b_out);
        puts("GRP 4: the person's rename, recolour and close, and a tab moved in and out, reach the extension; the host hears nothing back PASS");
        step5();
      });
    });
  });
}

// 3: creator-only.
static void step3() {
  const size_t quiet = seen.size();
  expect_refused(two_id, [NSString stringWithFormat:@"{op:'update',groupId:%d,props:{title:'Two'}}", G], G, [quiet] {
  expect_refused(two_id, [NSString stringWithFormat:@"{op:'move',groupId:%d}", G], G, [quiet] {
  expect_refused(two_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@,groupId:%d}", tabs_json({"c"}), G], G, [quiet] {
  expect_refused(two_id, [NSString stringWithFormat:@"{op:'ungroup',tabIds:%@}", tabs_json({"a"})], G, [quiet] {
  expect_refused(two_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a"})], G, [quiet] {
    call(two_id, [NSString stringWithFormat:@"{op:'get',groupId:%d}", G], [quiet](NSDictionary* r) {
      assert([r[@"ok"] boolValue] && [r[@"value"] isEqualToString:@"Agent"]);
      call(two_id, @"{op:'query'}", [quiet](NSDictionary* q) {
        assert([q[@"ok"] boolValue] && [q[@"value"] containsObject:@(G)]);
        later(0.5, [quiet] {
          assert(seen.size() == quiet);
          puts("GRP 3: another extension cannot update, move, group into, ungroup from or regroup out of the group; it may read it; the host hears nothing PASS");
          step4();
        });
      });
    });
  });});});});});
}

// 1 and 2.
static void step1() {
  call(one_id, [NSString stringWithFormat:@"{op:'group',tabIds:%@}", tabs_json({"a", "b"})], [](NSDictionary* r) {
    assert([r[@"ok"] boolValue]);
    G = [r[@"value"] intValue];
    after([] { return seen.size() >= 3; }, [] {
      assert(at(0).event.kind == 0 && at(0).event.group_id == G && at(0).extension_id == one_id && at(0).event.window_id == 1 &&
             at(0).event.profile_id == profile && at(0).event.tab_id == 0);
      std::vector<uint64_t> joined{at(1).event.tab_id, at(2).event.tab_id};
      std::sort(joined.begin(), joined.end());
      std::vector<uint64_t> want{a, b};
      std::sort(want.begin(), want.end());
      assert(at(1).event.kind == 3 && at(2).event.kind == 3 && joined == want);
      puts("GRP 1: tabs.group: created, then each tab joined, with the creator's ID, window and profile PASS");
      call(one_id, [NSString stringWithFormat:@"{op:'update',groupId:%d,props:{title:'Agent',color:'orange'}}", G], [](NSDictionary* u) {
        assert([u[@"ok"] boolValue]);
        after([] { return seen.size() >= 4; }, [] {
          assert(at(3).event.kind == 1 && at(3).title == "Agent" && at(3).event.color == 8 && !at(3).event.collapsed &&
                 at(3).extension_id == one_id);
          puts("GRP 2: tabGroups.update: updated, with the title and Chromium's colour index (orange 8) PASS");
          // A title far over the host's bound (3000 two-byte characters, 6000 bytes): the event
          // carries at most 1024 bytes, cut on a character boundary (security MERGE-tab-116-engine.md).
          call(one_id, [NSString stringWithFormat:@"{op:'update',groupId:%d,props:{title:'\u00e9'.repeat(3000)}}", G], [](NSDictionary* l) {
            assert([l[@"ok"] boolValue]);
            after([] { return seen.size() >= 5; }, [] {
              const std::string& title = at(4).title;
              assert(at(4).event.kind == 1 && title.size() == 1024 && title.size() % 2 == 0);
              assert([[NSString alloc] initWithBytes:title.data() length:title.size() encoding:NSUTF8StringEncoding] != nil);
              puts("GRP 2: a long title reaches the host cut to 1024 bytes on a character boundary PASS");
              call(one_id, [NSString stringWithFormat:@"{op:'update',groupId:%d,props:{title:'Agent'}}", G], [](NSDictionary* back) {
                assert([back[@"ok"] boolValue]);
                after([] { return seen.size() >= 6; }, [] { step3(); });
              });
            });
          });
        });
      });
    });
  });
}

// The extensions' own tab IDs, by URL. A worker may still be starting: ask again.
static void read_tabs(int attempt = 0) {
  call(one_id, @"{op:'tabs'}", [attempt](NSDictionary* r) {
    if (![r[@"ok"] boolValue] || [r[@"value"] count] < 4) {
      assert(attempt < 50);
      later(0.2, [attempt] { read_tabs(attempt + 1); });
      return;
    }
    assert([r[@"value"] count] == 4);
    for (NSDictionary* t in r[@"value"]) {
      NSString* url = t[@"url"];
      for (const char* n : {"a", "b", "c", "d"}) {
        if ([url hasSuffix:[NSString stringWithFormat:@"/grp/%s", n]]) ext_tab[n] = [t[@"id"] intValue];
      }
      assert([t[@"groupId"] intValue] == -1);
    }
    assert(ext_tab.size() == 4);
    step1();
  });
}

static void ids_stage(int tries = 0) {
  assert(ReArcTabGetExtensionActions(a, 1, [](void* context, ReArcStatus s, const ReArcExtensionActionList* list) {
    assert(s == REARC_OK);
    for (size_t i = 0; i < list->count; ++i) {
      if (std::string(list->actions[i].name) == "ReArc grp one") one_id = list->actions[i].extension_id;
      if (std::string(list->actions[i].name) == "ReArc grp two") two_id = list->actions[i].extension_id;
    }
    const int tries = (int)(intptr_t)context;
    if (one_id.empty() || two_id.empty()) {
      assert(tries < 100);
      later(0.2, [tries] { ids_stage(tries + 1); });
      return;
    }
    printf("GRP fixtures one=%s two=%s\n", one_id.c_str(), two_id.c_str());
    ReArcEngineSetTabGroupCallback(group_event, nullptr);
    read_tabs();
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
  assert(ReArcEngineHasFeature("extension_tab_groups_host") && ReArcEngineABIMinorVersion() >= 81);
  printf("GRP engine ABI 1.%u bridge %s\n", ReArcEngineABIMinorVersion(), ReArcEngineBridgeVersion());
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
  assert(ReArcTabCreate(profile, 1, (base + "/grp/a").c_str(), &a) == REARC_OK);
  assert(ReArcViewAttach(a, 1, 400, 300, 1, &lease) == REARC_OK);
  [window.contentView addSubview:(__bridge NSView*)lease.native_view];
  assert(ReArcViewSetVisible(a, lease.attachment_id, true) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(a, 1, true, true) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, (base + "/grp/b").c_str(), &b) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(b, 1, false, true) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, (base + "/grp/c").c_str(), &c) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(c, 1, false, true) == REARC_OK);
  assert(ReArcTabCreate(profile, 1, (base + "/grp/d").c_str(), &d) == REARC_OK);
  assert(ReArcTabSetExtensionWindow(d, 2, true, false) == REARC_OK);
  after([] { return loaded[a] && loaded[b] && loaded[c] && loaded[d]; }, [] { ids_stage(); });
}

int main(int argc, const char** argv) { @autoreleasepool {
  setbuf(stdout, nullptr);
  ProcessSerialNumber process = {0, kCurrentProcess};
  TransformProcessType(&process, kProcessTransformToUIElementApplication);
  base = "http://127.0.0.1:" + std::string(getenv("REARC_TEST_PORT"));
  ReArcCallbacks callbacks{ready, event, nullptr, nullptr};
  assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
  // A release engine drops --load-extension and --host-resolver-rules without this (ABI 1.56).
  assert(ReArcEngineAllowTestSwitches() == REARC_OK);
  int r = ReArcEngineRun(argc, argv);
  assert(r == 0 && stopped);
  return r;
}}
