#ifndef NOW_OT_PROVIDER_H
#define NOW_OT_PROVIDER_H
#include "ot_carbon.h"
#include "ot_trace.h"

/* Only the owning service chooses when to retry. Each open has a unique
   opaque notifier cookie. Retired callbacks cannot address a new socket. */
EndpointRef now_provider_open(OTTraceOwner owner, TEndpointInfo *info, OSStatus *err);
OSStatus now_provider_listen(OTTraceOwner owner, OTNotifyUPP callback);
OSStatus now_provider_close(OTTraceOwner owner, EndpointRef *slot, Boolean orderly);
Boolean now_provider_lost(OTTraceOwner owner);
Boolean now_provider_event(OTTraceOwner owner, void *context,
                           OTEventCode event, OTResult result);
#endif
