#include "ot_trace.h"
#include "nowlog.h"
#include <OpenTransport.h>

typedef struct {
    unsigned long opened, closed, open_errors, close_errors;
    unsigned long seen;
    /* One notifier per owner. Publish the sequence last. No heap, Toolbox,
       log writes or OT queries from deferred-task context. */
    volatile unsigned long sequence, event;
    volatile long result;
} Trace;

static Trace traces[kTraceOwners];
static const char *const names[] = {"wire", "udp", "listener", "worker"};
static int dirty;

void ot_trace_error(OTTraceOwner owner, const char *operation, long result)
{
    now_log(kLogWarn, "net", "%s %s result=%ld", names[owner], operation, result);
    dirty = 1;
}

void ot_trace_open(OTTraceOwner owner, long error, int valid)
{
    Trace *t = &traces[owner];
    if (valid && !error) {
        ++t->opened;
    } else {
        ++t->open_errors;
        ot_trace_error(owner, valid ? "open" : "open-invalid", error);
    }
}

void ot_trace_close(OTTraceOwner owner, long unbind, long error)
{
    Trace *t = &traces[owner];
    if (error) ++t->close_errors;
    else ++t->closed;
    /* Unbind can legitimately fail on a connected endpoint. Count only
       provider closes as releases and avoid flushing for each web client. */
    if (owner != kTraceWorker || error)
        now_log(error ? kLogWarn : kLogInfo, "net",
                "%s unbind=%ld close=%ld", names[owner], unbind, error);
    if (error) dirty = 1;
}

void ot_trace_event(OTTraceOwner owner, unsigned long event, long result)
{
    Trace *t = &traces[owner];
    switch (event) {
    case kOTProviderIsDisconnected:
    case kOTProviderIsReconnected:
    case kOTProviderWillClose:
    case kOTProviderIsClosed:
    case kOTPortDisabled:
    case kOTPortEnabled:
    case kOTPortOffline:
    case kOTPortOnline:
    case kOTPortNetworkChange:
    case T_DISCONNECT:
    case T_ORDREL:
    case T_BINDCOMPLETE:
        t->event = event;
        t->result = result;
        ++t->sequence;
        break;
    }
}

void ot_trace_poll(unsigned long ticks, int phase, unsigned long last_rx, int force)
{
    static unsigned long previous;
    static int started;
    int i;
    for (i = 0; i < kTraceOwners; ++i) {
        Trace *t = &traces[i];
        unsigned long seq = t->sequence;
        unsigned long event;
        long result;
        if (seq == t->seen) continue;
        event = t->event;
        result = t->result;
        if (seq != t->sequence) continue;
        /* Report coalescing explicitly. Never reset a notifier-owned count. */
        now_log(kLogInfo, "net", "%s events=%lu last=0x%lx result=%ld",
                names[i], seq - t->seen, event, result);
        t->seen = seq;
        if (event != T_ORDREL && event != T_BINDCOMPLETE) dirty = 1;
    }
    if (!force && started && ticks - previous < (dirty ? 300UL : 1800UL)) return;
    previous = ticks;
    started = 1;
    dirty = 0;
    now_log(kLogInfo, "net", "tick=%lu phase=%d rxAgeTicks=%ld disk=%d",
            ticks, phase, last_rx ? (long)(ticks - last_rx) : -1L,
            (int)now_log_disk_on());
    for (i = 0; i < kTraceOwners; ++i) {
        Trace *t = &traces[i];
        now_log(kLogInfo, "net", "%s open=%lu close=%lu openErr=%lu closeErr=%lu",
                names[i], t->opened, t->closed, t->open_errors, t->close_errors);
    }
    now_log_flush();
}
