#include <assert.h>
#include <string.h>
#include "wire_session.h"

static long received;
static void bulk(const unsigned char *bytes, long n)
{
    assert(n == 3 && memcmp(bytes, "abc", 3) == 0);
    received += n;
}

int main(void)
{
    WireReader r = {0};
    char out[5];
    const unsigned char frames[] = {
        1,1,0,1,0,0,0,3,'a','b','c',
        0,1,0,0,0,0,0,5,'1','2','3','4','5',
        0,1,0,0,0,0,0,2,'o','k'
    };
    unsigned long ticks = 0;
    int i;
    wire_reader_reset(&r);
    memcpy(r.rx, frames, sizeof frames);
    r.rx_len = 7;
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameIncomplete);
    r.rx_len = sizeof frames;
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameReady);
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameReady && received == 3);
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameSkipped);
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameReady && !out[0]);
    assert(wire_reader_next(&r,out,sizeof out,bulk) == kFrameReady && !strcmp(out,"ok"));
    r.discard_remaining = 123;
    wire_reader_reset(&r);
    assert(!r.discard_remaining && !r.bulk_remaining && !r.rx_len);
    assert(wire_retry_ticks(0,0) == 120 && wire_retry_ticks(120,0) == 240);
    for (i=0; i<100; ++i) ticks=wire_retry_ticks(ticks,0);
    assert(ticks == 1800 && wire_retry_ticks(ticks,1) == 60);
    assert(!wire_due(0xfffffff0UL,5) && wire_due(5,5) && wire_due(9,0xfffffff0UL));
    return 0;
}
