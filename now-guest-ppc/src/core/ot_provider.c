#include "ot_provider.h"

typedef struct {
    EndpointRef ref;
    void *volatile token;
    volatile Boolean lost;
    Boolean installed;
    Boolean quarantined;
} Provider;

static Provider owners[kTraceOwners];
static unsigned long serial;

EndpointRef now_provider_open(OTTraceOwner owner, TEndpointInfo *info, OSStatus *err)
{
    Provider *p = &owners[owner];
    OTConfigurationRef cfg;
    EndpointRef ep;
    if (p->token || p->quarantined) {
        *err = kOTOutStateErr;
        return kOTInvalidEndpointRef;
    }
    cfg = OTCreateConfiguration(owner == kTraceUDP ? "udp" : kTCPName);
    if (!cfg || cfg == (OTConfigurationRef)kOTInvalidConfigurationPtr) {
        *err = memFullErr;
        ot_trace_open(owner, *err, 0);
        return kOTInvalidEndpointRef;
    }
    ep = gNowOT.openEndpoint(cfg, 0, info, err, gNowOTContext);
    if (ep == kOTInvalidEndpointRef && !*err) *err = kOTOutStateErr;
    ot_trace_open(owner, *err, ep != kOTInvalidEndpointRef);
    if (*err) return kOTInvalidEndpointRef;
    p->ref = ep;
    p->lost = false;
    if (!++serial) ++serial;
    p->token = (void *)serial;
    return ep;
}

OSStatus now_provider_listen(OTTraceOwner owner, OTNotifyUPP callback)
{
    Provider *p = &owners[owner];
    OSStatus err;
    if (!p->token || p->installed) return kOTOutStateErr;
    err = gNowOT.installNotifier(p->ref, callback, p->token);
    p->installed = err == noErr;
    return err;
}

Boolean now_provider_lost(OTTraceOwner owner)
{
    return owners[owner].lost;
}

Boolean now_provider_event(OTTraceOwner owner, void *context,
                           OTEventCode event, OTResult result)
{
    Provider *p = &owners[owner];
    if (!context || p->token != context) return false;
    ot_trace_event(owner, event, result);
    switch (event) {
    case kOTProviderWillClose:
    case kOTProviderIsClosed:
    case kOTProviderIsDisconnected:
    case kOTPortDisabled:
    case kOTPortOffline:
        /* A fresh handshake is safer than replaying an uncertain write.
           The notifier never closes, allocates, or schedules a retry. */
        p->lost = true;
        break;
    }
    return !p->lost;
}

OSStatus now_provider_close(OTTraceOwner owner, EndpointRef *slot, Boolean orderly)
{
    Provider *p = &owners[owner];
    EndpointRef ep = *slot;
    OSStatus unbind = noErr, closed;
    if (ep == kOTInvalidEndpointRef) return noErr;
    if (!p->token || p->ref != ep) return kOTOutStateErr;
    p->token = NULL;
    *slot = kOTInvalidEndpointRef;
    if (!p->lost) {
        if (p->installed) gNowOT.removeNotifier(ep);
        if (orderly) (void)gNowOT.sndOrderlyDisconnect(ep);
        unbind = gNowOT.unbind(ep);
    }
    p->installed = false;
    closed = gNowOT.closeProvider(ep);
    ot_trace_close(owner, unbind, closed);
    /* A failed release is ambiguous. Keep the reference out of circulation
       and bound the damage to one owner until context teardown. */
    p->quarantined = closed != noErr;
    if (!closed) p->ref = kOTInvalidEndpointRef;
    p->lost = false;
    return closed;
}
