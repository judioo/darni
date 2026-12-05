#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
static bool stopped;
static uint64_t tab;
static void done(void*,ReArcStatus s,bool c){assert(s==0&&!c);stopped=true;puts("BRANDING runtime PASS");}
// One loopback page before the shutdown: it brings the network service up, so the net log is
// written whole and the runner's strict audit can read it. With no request at all the network
// service wrote nothing (a 0-byte net log, 2026-12-01 05:16), which the audit rightly refuses.
static void event(void*,const ReArcTabEvent* e){
 if(e->tab_id==tab&&e->kind==3&&e->is_main_frame&&!e->is_same_document){
  printf("BRANDING loopback page committed: %s\n",e->url);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)NSEC_PER_SEC/2),dispatch_get_main_queue(),^{assert(ReArcEngineShutdown(true,done,nullptr)==0);});
 }
}
static void ready(void*,uint64_t p){
 assert(p&&ReArcEngineHasFeature("rearc_safe_storage_branding"));
 // The harness runs a QA copy of the engine (shell/scripts/engine_probe.py, security 12-05): never
 // Darni's own identifier, always the copy's. The out dir's com.rearc.browser is check_mac_branding.py's.
 const char* expected=getenv("REARC_TEST_BUNDLE_ID");
 assert(expected&&!strncmp(expected,"com.rearc.qa.",13));
 assert([NSBundle.mainBundle.bundleIdentifier isEqualToString:@(expected)]);
 const std::string url="http://127.0.0.1:"+std::string(getenv("REARC_TEST_PORT"))+"/test";
 assert(ReArcTabCreate(p,1,url.c_str(),&tab)==0);
}
int main(int argc,const char** argv){@autoreleasepool{
 // Off screen (agent integration chip, 2026-12-01): no Dock tile, no menu bar, never the active app,
 // so the kind runs with nobody at the screen.
 {ProcessSerialNumber process={0,kCurrentProcess};TransformProcessType(&process,kProcessTransformToUIElementApplication);}
 ReArcCallbacks c{ready,event,nullptr,nullptr};assert(ReArcEngineConfigure(1,&c,nullptr)==0);
 // A release engine drops --host-resolver-rules without this (ABI 1.56): the page is loopback anyway.
 assert(ReArcEngineAllowTestSwitches()==REARC_OK);
 int r=ReArcEngineRun(argc,argv);assert(r==0&&stopped);return r;}}
