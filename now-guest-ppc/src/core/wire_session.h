#ifndef NOW_WIRE_SESSION_H
#define NOW_WIRE_SESSION_H
#include "contract.h"

enum { kRxBufferSize = kNowMaxControl + 512 };
typedef struct {
    unsigned char rx[kRxBufferSize];
    long rx_len;
    long discard_remaining;
    long bulk_remaining;
} WireReader;

enum { kFrameInvalid = -1, kFrameIncomplete, kFrameReady, kFrameSkipped };
void wire_reader_reset(WireReader *reader);
int wire_reader_next(WireReader *reader, char *out, long cap,
                      void (*bulk)(const unsigned char *, long));
unsigned long wire_retry_ticks(unsigned long previous, int seconds);
int wire_due(unsigned long now, unsigned long deadline);
#endif
