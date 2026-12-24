#ifndef NOW_OT_TRACE_H
#define NOW_OT_TRACE_H

typedef enum {
    kTraceWire, kTraceUDP, kTraceListener, kTraceWorker, kTraceOwners
} OTTraceOwner;

void ot_trace_open(OTTraceOwner owner, long error, int valid);
void ot_trace_close(OTTraceOwner owner, long unbind, long error);
void ot_trace_error(OTTraceOwner owner, const char *operation, long result);
/* Only this entry point is safe inside a provider notifier. */
void ot_trace_event(OTTraceOwner owner, unsigned long event, long result);
void ot_trace_poll(unsigned long ticks, int phase, unsigned long last_rx, int force);
#endif
