// External extensions are not read from Google Chrome's system folder
// (external_extensions_own_directory, ABI 1.77, engine patch tab/109, security EX-01).
//
// For every profile Chromium reads <extension id>.json files and external_extensions.json from a
// system-wide folder, which on the Mac is the literal
// /Library/Application Support/Google/Chrome/External Extensions, and installs what they name.
// The engine points that provider at <user data>/NoSystemExternalExtensions, which nothing creates.
//
// Nothing is written under /Library. The runner passes
// --rearc-test-system-external-extensions-dir=<scratch folder>, which stands for the system folder
// before the engine replaces it, and puts both kinds of file there (REARC_EX_FAKE_SYSTEM_DIR).
// Without the engine's fix the reply would name that folder and list the two files.
// The runner then reads the profile: it holds nothing of the planted extension.
//
// No window, no tab, no page: nothing appears on screen and the front app does not change.
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool stopped;

static NSString* Real(NSString* path) {
  char real[PATH_MAX];
  return realpath(path.fileSystemRepresentation, real) ? @(real) : path;
}

static void shutdown_done(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  stopped = true;
  puts("EXTERNAL_EXTENSIONS own folder: the system folder is inside the user data folder and absent, the files in the stand-in system folder are not taken, the user folder is unchanged PASS");
}

static void ready(void*, uint64_t profile) {
  assert(profile);
  assert(ReArcEngineABIMinorVersion() >= 77 && ReArcEngineHasFeature("external_extensions_own_directory"));
  const char* fake_system = getenv("REARC_EX_FAKE_SYSTEM_DIR");
  const char* user_data = getenv("REARC_EX_USER_DATA_DIR");
  assert(fake_system && user_data);

  char* json = nullptr;
  assert(ReArcEngineCopyExternalExtensionsState(&json) == REARC_OK && json);
  fprintf(stderr, "EXTERNAL_EXTENSIONS %s\n", json);
  NSData* data = [NSData dataWithBytes:json length:strlen(json)];
  ReArcBufferFree(json);
  NSDictionary* state = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  assert([state isKindOfClass:NSDictionary.class]);
  NSString* root = state[@"user_data_directory"];
  NSString* user = state[@"user_directory"];
  NSString* system = state[@"system_directory"];
  NSArray* files = state[@"system_files"];
  assert([root isKindOfClass:NSString.class] && [user isKindOfClass:NSString.class] &&
         [system isKindOfClass:NSString.class] && [files isKindOfClass:NSArray.class]);

  // The stand-in system folder holds what an installer would put there.
  NSString* fake = Real(@(fake_system));
  NSArray* planted = [NSFileManager.defaultManager contentsOfDirectoryAtPath:fake error:nil];
  assert(planted.count == 2 && [planted containsObject:@"external_extensions.json"]);

  // The engine runs on the data folder the runner named, and the system provider's folder is
  // inside it: not the stand-in, not the literal.
  assert([Real(root) isEqualToString:Real(@(user_data))]);
  assert([state[@"own"] isEqual:@YES]);
  assert([system isEqualToString:[root stringByAppendingPathComponent:@"NoSystemExternalExtensions"]]);
  assert(![Real(system) isEqualToString:fake] && ![Real(system) hasPrefix:fake]);
  assert(![system hasPrefix:@"/Library/"]);
  // Nothing made it, and the provider would take no file.
  assert(![NSFileManager.defaultManager fileExistsAtPath:system]);
  assert(files.count == 0);
  // The user folder is Chromium's, unchanged, and another folder.
  assert([user isEqualToString:[root stringByAppendingPathComponent:@"External Extensions"]]);

  // A missing reply pointer is refused.
  assert(ReArcEngineCopyExternalExtensionsState(nullptr) == REARC_INVALID_ARGUMENT);

  assert(ReArcEngineShutdown(true, shutdown_done, nullptr) == REARC_OK);
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    ReArcCallbacks callbacks{ready, nullptr, nullptr, nullptr};
    assert(ReArcEngineConfigure(1, &callbacks, nullptr) == REARC_OK);
    // A release engine keeps --host-resolver-rules only for a host that asks (launch_switch_filter).
    assert(ReArcEngineAllowTestSwitches() == REARC_OK);
    int result = ReArcEngineRun(argc, argv);
    assert(result == 0 && stopped);
    return result;
  }
}
