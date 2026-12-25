#include "wire_session.h"
#include <string.h>

void wire_reader_reset(WireReader *r)
{
    r->rx_len = r->discard_remaining = r->bulk_remaining = 0;
}

static void consume(WireReader *r, long count)
{
    r->rx_len -= count;
    memmove(r->rx, r->rx + count, r->rx_len);
}

/* Each successful step consumes bytes. Empty output denotes progress on a
   streamed frame, so a following buffered message never waits for new I/O. */
int wire_reader_next(WireReader *r, char *out, long cap,
                     void (*bulk)(const unsigned char *, long))
{
    unsigned long length;
    long total;
    if (cap < 1) return kFrameInvalid;
    out[0] = 0;
    if (r->bulk_remaining || r->discard_remaining) {
        long *left = r->bulk_remaining ? &r->bulk_remaining : &r->discard_remaining;
        long take = *left < r->rx_len ? *left : r->rx_len;
        if (!take) return kFrameIncomplete;
        if (r->bulk_remaining) bulk(r->rx, take);
        *left -= take;
        consume(r, take);
        return kFrameReady;
    }
    if (r->rx_len < kNowFrameHeaderBytes) return kFrameIncomplete;
    length = ((unsigned long)r->rx[4] << 24) | ((unsigned long)r->rx[5] << 16)
        | ((unsigned long)r->rx[6] << 8) | r->rx[7];
    if (length > kNowMaxPayload) return kFrameInvalid;
    if (r->rx[0] != kNowChannelControl) {
        r->bulk_remaining = (long)length;
        consume(r, kNowFrameHeaderBytes);
        return kFrameReady;
    }
    if (length >= (unsigned long)cap) {
        r->discard_remaining = (long)length;
        consume(r, kNowFrameHeaderBytes);
        return kFrameSkipped;
    }
    total = kNowFrameHeaderBytes + (long)length;
    if (r->rx_len < total) return kFrameIncomplete;
    memcpy(out, r->rx + kNowFrameHeaderBytes, length);
    out[length] = 0;
    consume(r, total);
    return kFrameReady;
}

unsigned long wire_retry_ticks(unsigned long previous, int seconds)
{
    if (seconds > 0) return (unsigned long)seconds * 60;
    if (previous < 60) return 120;
    return previous >= 900 ? 1800 : previous * 2;
}

int wire_due(unsigned long now, unsigned long deadline)
{
    /* TickCount wraps at 32 bits, even on the 64-bit native test runner. */
    return ((now - deadline) & 0x80000000UL) == 0;
}
