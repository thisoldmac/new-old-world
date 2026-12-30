#ifndef NOW_DRAG_OWNERS_H
#define NOW_DRAG_OWNERS_H
#include "peek_table.h"

/* Fixed slots keep the PPC exit acknowledgement tied to its original
   generation even when other applications release their handlers. */
static inline int drag_same_process(NowDragPSN a, NowDragPSN b)
{
    return a.high == b.high && a.low == b.low;
}

static inline int drag_owner(volatile NowDragOwners *owners, NowDragPSN psn,
                             NowPeekDragObserve *obs, int *free_slot)
{
    int i, found = -1;
    *free_slot = -1;
    for (i = 0; i < kNowPeekDragObsContextCapacity; ++i) {
        volatile NowDragOwner *slot = &owners->slots[i];
        if (slot->generation && slot->exited_generation == slot->generation) {
            /* The process is gone. Never call Drag Manager on its behalf. */
            slot->generation = 0;
            owners->exits++;
            obs->handler_contexts--;
        }
        if (!slot->generation) {
            if (*free_slot < 0) *free_slot = i;
        } else if (drag_same_process(slot->psn, psn)) {
            found = i;
        }
    }
    return found;
}

static inline void drag_registered(volatile NowDragOwners *owners, int index,
                                   NowDragPSN psn, NowPeekU32 a5,
                                   NowPeekDragObserve *obs)
{
    volatile NowDragOwner *slot = &owners->slots[index];
    slot->psn = psn;
    slot->a5 = a5;
    do { owners->serial++; }
    while (!owners->serial || owners->serial == slot->exited_generation);
    slot->generation = owners->serial;
    obs->handler_contexts++;
    obs->handler_installs++;
}

static inline void drag_removed(volatile NowDragOwners *owners, int index,
                                NowPeekDragObserve *obs, NowPeekI32 error)
{
    if (error) {
        owners->last_remove_error = error;
        owners->remove_failures++;
        return;
    }
    owners->slots[index].generation = 0;
    obs->handler_removes++;
    obs->handler_contexts--;
}
#endif
