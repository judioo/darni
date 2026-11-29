// Initial preferences are never read (security IP-01; engine patch tab/078 at Chromium 159).
//
// Chromium seeds a new profile from an "initial preferences" file on a first run: a per-user
// file in its default user data folder, else a system-wide one,
// /Library/Application Support/Chromium/Chromium Initial Preferences (chrome/browser/mac/
// initial_prefs.mm). The file is copied in as the profile's first Preferences, so it can set
// any preference (Safe Browsing's among them) and name extensions. Both files are found by one
// function and read behind one gate: first_run::IsChromeFirstRun(). ReArcEngineRun always
// passes --no-first-run, so the gate is never open, and a release engine drops
// --force-first-run, the one switch that would open it.
//
// Nothing is written under /Library and nothing in the real home. The runner starts this host
// with CFFIXED_USER_HOME pointing at a scratch home, where it has planted the per-user file
// (the lookup's first place; the system file is its second, behind the same gate) with a home
// page marker and Safe Browsing turned off, and, on a release engine, passes --force-first-run.
// After the run it reads the new profile's Preferences: nothing of the planted file is there.
//
// No window, no tab, no page: nothing appears on screen and the front app does not change.
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <limits.h>
#include <stdlib.h>

static bool stopped;

static void shutdown_done(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  stopped = true;
  puts("INITIAL_PREFERENCES run complete; the runner reads the profile");
}

static void ready(void*, uint64_t profile) {
  assert(profile);
  // The scratch home is in effect: the planted file is where this process would look.
  const char* planted = getenv("REARC_IP_PLANTED_FILE");
  assert(planted);
  // Real paths on both sides: NSHomeDirectory() gives /var/folders/... for a home the runner
  // names as /private/var/folders/....
  char home[PATH_MAX], file[PATH_MAX];
  assert(realpath(NSHomeDirectory().fileSystemRepresentation, home) && realpath(planted, file));
  assert([@(file) hasPrefix:[@(home) stringByAppendingString:@"/Library/Application Support/"]]);
  assert([NSFileManager.defaultManager fileExistsAtPath:@(planted)]);
  assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == REARC_OK);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    ReArcCallbacks callbacks{ready, nullptr, nullptr, nullptr};
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    int result = ReArcEngineRun(argc, argv);
    assert(result == 0 && stopped);
    return result;
  }
}
