// Native messaging hosts are found in one folder only (native_messaging_own_directory, ABI 1.75,
// engine patch tab/107, security NM-01): <user data>/NativeMessagingHosts, which the host
// application fills. Chromium's system-wide folder is a literal path,
// /Library/Application Support/Chromium/NativeMessagingHosts (real Chromium's), which the engine
// must not read.
//
// Nothing is written under /Library. The runner passes
// --rearc-test-system-native-messaging-dir=<scratch folder>, which stands for the system folder
// before the engine replaces it, and puts one manifest only there (REARC_NM_SYSTEM_HOST) and one
// only in the user folder (REARC_NM_USER_HOST). Without the engine's fix the first would be found.
// No host is launched: only the lookup chrome.runtime.connectNative makes is asked for.
//
// No window, no tab, no page: nothing appears on screen and the front app does not change.
#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>

static bool stopped;

static NSDictionary* State(const char* name) {
  char* json = nullptr;
  assert(ReArcEngineCopyNativeMessagingState(name, &json) == REARC_OK && json);
  fprintf(stderr, "NATIVE_MESSAGING %s: %s\n", name ? name : "(no name)", json);
  NSData* data = [NSData dataWithBytes:json length:strlen(json)];
  ReArcBufferFree(json);
  NSDictionary* state = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  assert([state isKindOfClass:NSDictionary.class]);
  return state;
}

static void shutdown_done(void*, ReArcStatus status, bool cancelled) {
  assert(status == REARC_OK && !cancelled);
  stopped = true;
  puts("NATIVE_MESSAGING own folder: system folder is the user folder, a manifest only in the stand-in system folder is not found, one in the user folder is PASS");
}

static void ready(void*, uint64_t profile) {
  assert(profile);
  assert(ReArcEngineABIMinorVersion() >= 75 && ReArcEngineHasFeature("native_messaging_own_directory"));
  const char* user_host = getenv("REARC_NM_USER_HOST");
  const char* system_host = getenv("REARC_NM_SYSTEM_HOST");
  const char* fake_system = getenv("REARC_NM_FAKE_SYSTEM_DIR");
  assert(user_host && system_host && fake_system);

  // The two folders are one, under the user data folder, and not the stand-in or the literal.
  NSDictionary* state = State(nullptr);
  NSString* user = state[@"user_directory"];
  NSString* system = state[@"system_directory"];
  assert([user isKindOfClass:NSString.class] && [system isKindOfClass:NSString.class]);
  assert([state[@"own"] isEqual:@YES] && [system isEqualToString:user]);
  assert([user.lastPathComponent isEqualToString:@"NativeMessagingHosts"]);
  NSString* fake = [@(fake_system) stringByResolvingSymlinksInPath];
  assert(![[system stringByResolvingSymlinksInPath] isEqualToString:fake]);
  assert(![system hasPrefix:@"/Library/"]);
  assert(state[@"manifest"] == nil);  // No name was asked.
  assert([NSFileManager.defaultManager fileExistsAtPath:[fake stringByAppendingPathComponent:[@(system_host) stringByAppendingString:@".json"]]]);

  // The manifest that exists only in the stand-in system folder is not found.
  state = State(system_host);
  assert([state[@"manifest"] isEqual:NSNull.null]);
  assert([state[@"own"] isEqual:@YES]);

  // The one in the user folder is: the lookup itself works.
  state = State(user_host);
  NSString* manifest = state[@"manifest"];
  assert([manifest isKindOfClass:NSString.class]);
  assert([manifest isEqualToString:[user stringByAppendingPathComponent:[@(user_host) stringByAppendingString:@".json"]]]);

  // A name that is no native host name is refused, and so is a missing reply pointer.
  char* json = (char*)"untouched";
  for (const char* bad : {"../Default/Preferences", "Com.Example.Host", "com.example..host", ".com.example", "com/example", "a b"}) {
    json = (char*)"untouched";
    assert(ReArcEngineCopyNativeMessagingState(bad, &json) == REARC_INVALID_ARGUMENT && json == nullptr);
  }
  assert(ReArcEngineCopyNativeMessagingState(user_host, nullptr) == REARC_INVALID_ARGUMENT);
  // A host nobody installed.
  assert([State("com.darni.test.nobody")[@"manifest"] isEqual:NSNull.null]);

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
