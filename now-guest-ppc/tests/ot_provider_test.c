/* Exercise the real owner state machine with an OT dispatch table that
   records every operation. A host cc has no Carbon runtime. */
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#define NOW_OT_CARBON_H
typedef bool Boolean;
typedef long OSStatus, OTResult;
typedef unsigned long OTEventCode;
typedef void *EndpointRef, *OTConfigurationRef, *OTNotifyUPP, TEndpointInfo;
#define kOTInvalidConfigurationPtr ((void *)-1)
#define kOTInvalidEndpointRef NULL
#define kTCPName "tcp"
enum { noErr=0, kOTOutStateErr=-1, memFullErr=-2, kOTProviderWillClose=1,
       kOTProviderIsClosed, kOTProviderIsDisconnected, kOTPortDisabled,
       kOTPortOffline };
static int opens, closes, removals, failure, traced;
static void *token, *gNowOTContext;
static void *OTCreateConfiguration(const char *name) { return (void *)name; }
static void *open_ep(void *cfg, int flags, void *info, long *err, void *ctx)
{
    (void)flags; (void)info; (void)ctx;
    *err = failure;
    if (failure) return NULL;
    ++opens;
    return cfg;
}
static long install(void *ref, void *callback, void *ctx)
{
    assert(ref && callback);
    token = ctx;
    return failure;
}
static void remove_cb(void *ref) { assert(ref); ++removals; }
static long close_ep(void *ref) { assert(ref); ++closes; return failure; }
static long other(void *ref) { assert(ref); return 0; }
static struct {
    void *(*openEndpoint)(void *, int, void *, long *, void *);
    long (*installNotifier)(void *, void *, void *);
    void (*removeNotifier)(void *);
    long (*closeProvider)(void *), (*unbind)(void *), (*sndOrderlyDisconnect)(void *);
} gNowOT = {open_ep, install, remove_cb, close_ep, other, other};
#include "ot_provider.c"
void ot_trace_event(OTTraceOwner o, unsigned long code, long result)
{ (void)o; (void)code; (void)result; ++traced; }
void ot_trace_open(OTTraceOwner o, long err, int valid)
{ (void)o; assert(valid == !err); }
void ot_trace_close(OTTraceOwner o, long unbind, long err)
{ (void)o; (void)unbind; assert(err == failure); }
int main(void)
{
    int i;
    void *previous = NULL, *ep;
    long err;
    failure = -12;
    assert(!now_provider_open(kTraceWire,NULL,&err) && err == -12);
    failure = 0;
    for (i=0; i<100; ++i) {
        ep = now_provider_open(kTraceWire,NULL,&err);
        assert(ep && !err && !now_provider_listen(kTraceWire,ep));
        assert(!now_provider_event(kTraceWire,previous,kOTProviderIsClosed,0));
        assert(!now_provider_lost(kTraceWire));
        assert(!now_provider_event(kTraceWire,token,kOTProviderIsClosed,-9));
        assert(now_provider_lost(kTraceWire) && !now_provider_lost(kTraceUDP));
        previous = token;
        assert(!now_provider_close(kTraceWire,&ep,false) && !ep);
        assert(!now_provider_close(kTraceWire,&ep,false));
    }
    assert(opens == 100 && closes == 100 && !removals && traced == 100);
    ep = now_provider_open(kTraceWorker,NULL,&err);
    assert(!now_provider_listen(kTraceWorker,ep));
    failure = -9;
    assert(now_provider_close(kTraceWorker,&ep,true) == -9 && !ep && removals == 1);
    failure = 0;
    assert(!now_provider_open(kTraceWorker,NULL,&err) && err == kOTOutStateErr);
    return 0;
}
