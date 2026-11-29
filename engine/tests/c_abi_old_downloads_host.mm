// Old downloads stay in the history (engine patch tab/067 at Chromium 159).
//
// Chromium 159 has a feature, RemoveOldDownloadsFromHistory, that deletes from the History DB
// every finished download that started more than 90 days ago, at the first download history load
// of a session. It is off by default in Chromium and ON in Chromium's testing configuration,
// which the engine runs. Darni keeps the whole download history: with a live limit the older rows
// are its archived rows. The engine's sliced history load does not act on the feature.
//
// Two runs on one profile (run_c_abi.py old_downloads):
//   1. A first run makes the profile and its History DB, loads the (empty) download history.
//      The runner then writes five finished downloads into the database: three that started 100,
//      150 and 200 days ago and two from yesterday and the day before.
//   2. The second run is started with --enable-features=RemoveOldDownloadsFromHistory, sets a
//      live limit of two and loads the history: five rows read, two items, three archived rows.
//      The runner then reads the database: all five rows are still there.
// With upstream's own load the second run would schedule the three old rows for removal.
//
// No window, no tab, no page: nothing appears on screen and the front app does not change.
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static uint64_t profile;
static bool second, loaded, stopped;

static void shutdown_done(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  stopped = true;
  puts(second ? "OLD_DOWNLOADS five rows read, two items, three archived, none removed PASS"
              : "OLD_DOWNLOADS first run: empty history loaded PASS");
}

static void history(void*, const ReArcDownloadHistoryInfo* info) {
  assert(info && info->profile_id == profile && !loaded);
  loaded = true;
  fprintf(stderr, "OLD_DOWNLOADS rows %u live %u archived %u\n", info->rows, info->live_rows, info->archived_rows);
  ReArcDownloadHistoryInfo now{};
  assert(ReArcDownloadGetHistoryInfo(profile, &now) == REARC_OK);
  assert(now.rows == info->rows && now.live_rows == info->live_rows && now.archived_rows == info->archived_rows);
  if (second) {
    // Every row was read, the two newest became items and the three old ones are archived rows:
    // none was dropped for its age.
    assert(info->rows == 5 && info->live_rows == 2 && info->archived_rows == 3);
  } else {
    assert(info->rows == 0 && info->live_rows == 0 && info->archived_rows == 0);
  }
  assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == REARC_OK);
}

static void ready(void*, uint64_t id) {
  profile = id;
  assert(ReArcEngineABIMinorVersion() >= 48 && ReArcEngineHasFeature("download_history"));
  if (second) {
    assert(ReArcDownloadSetHistoryPolicy(id, 2) == REARC_OK);
  }
  assert(ReArcDownloadLoadHistory(id) == REARC_OK);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    second = getenv("REARC_OLD_DOWNLOADS_SECOND") != nullptr;
    ReArcCallbacks callbacks{ready, nullptr, nullptr, nullptr};
    ReArcEngineSetDownloadHistoryCallback(history, nullptr);
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    int result = ReArcEngineRun(argc, argv);
    assert(result == 0 && stopped && loaded);
    return result;
  }
}
