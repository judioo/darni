#import <AppKit/AppKit.h>
#include "rearc_engine_abi.h"
#include <assert.h>
#include <stdio.h>
static bool stopped;
static void done(void*,ReArcStatus s,bool c){assert(s==0&&!c);stopped=true;puts("BRANDING runtime PASS");}
static void ready(void*,uint64_t p){assert(p&&ReArcEngineHasFeature("rearc_safe_storage_branding"));assert([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.rearc.browser"]);
 // A second before the shutdown: a shutdown at ready could stop the network service while it was
 // still writing its net log's first line, which the runner's strict audit then can't read
 // (2026-12-01 04:23, "<unparsable net log>"). The audit stays fail-closed; the host waits.
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)NSEC_PER_SEC),dispatch_get_main_queue(),^{assert(ReArcEngineShutdown(true,done,nullptr)==0);});}
int main(int argc,const char** argv){@autoreleasepool{
 // Off screen (agent integration chip, 2026-12-01): no Dock tile, no menu bar, never the active app,
 // so the kind runs with nobody at the screen.
 {ProcessSerialNumber process={0,kCurrentProcess};TransformProcessType(&process,kProcessTransformToUIElementApplication);}
ReArcCallbacks c{ready,nullptr,nullptr,nullptr};assert(ReArcEngineConfigure(1,&c,nullptr)==0);int r=ReArcEngineRun(argc,argv);assert(r==0&&stopped);return r;}}
