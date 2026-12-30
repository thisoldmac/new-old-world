#include <assert.h>
#include <stdio.h>
#include "../../ext/src/now_drag_owners.h"

int main(void)
{
    NowDragOwners owners = {0};
    NowPeekDragObserve obs = {0};
    NowDragPSN a = {1, 41}, b = {2, 41};
    int free_slot;
    NowPeekU32 old;
    assert(drag_owner(&owners, a, &obs, &free_slot) < 0 && free_slot == 0);
    drag_registered(&owners, free_slot, a, 123, &obs);
    old = owners.slots[0].generation;
    assert(drag_owner(&owners, a, &obs, &free_slot) == 0);
    /* Same A5 and low half of the PSN, different process. */
    assert(drag_owner(&owners, b, &obs, &free_slot) < 0 && free_slot == 1);
    drag_registered(&owners, free_slot, b, 123, &obs);
    assert(obs.handler_contexts == 2);
    owners.slots[0].exited_generation = old;
    assert(drag_owner(&owners, b, &obs, &free_slot) == 1 && free_slot == 0);
    assert(owners.exits == 1 && obs.handler_removes == 0 && obs.handler_contexts == 1);
    drag_registered(&owners, free_slot, a, 123, &obs);
    assert(owners.slots[0].generation != old);
    owners.slots[0].exited_generation = old;
    assert(drag_owner(&owners, a, &obs, &free_slot) == 0);
    drag_removed(&owners, 0, &obs, -42);
    assert(owners.remove_failures == 1 && owners.last_remove_error == -42);
    assert(obs.handler_removes == 0 && obs.handler_contexts == 2);
    assert(drag_owner(&owners, a, &obs, &free_slot) == 0);
    drag_removed(&owners, 0, &obs, 0);
    assert(obs.handler_removes == 1 && obs.handler_contexts == 1);
    owners.serial = (NowPeekU32)-1;
    drag_registered(&owners, 0, a, 123, &obs);
    assert(owners.slots[0].generation && owners.slots[0].generation != old);
    assert(obs.handler_installs == obs.handler_removes + owners.exits + obs.handler_contexts);

    /* Fill the rest, then reclaim only the slot confirmed dead. */
    for (unsigned i = 2; i < kNowPeekDragObsContextCapacity; ++i) {
        NowDragPSN owner = {3, i};
        assert(drag_owner(&owners, owner, &obs, &free_slot) < 0);
        assert(free_slot == (int)i);
        drag_registered(&owners, free_slot, owner, 123 + i, &obs);
    }
    NowDragPSN next = {4, 41};
    assert(drag_owner(&owners, next, &obs, &free_slot) < 0 && free_slot == -1);
    owners.slots[1].exited_generation = owners.slots[1].generation;
    assert(drag_owner(&owners, next, &obs, &free_slot) < 0 && free_slot == 1);
    drag_registered(&owners, free_slot, next, 123, &obs);
    assert(drag_owner(&owners, next, &obs, &free_slot) == 1);
    assert(obs.handler_contexts == kNowPeekDragObsContextCapacity);
    assert(obs.handler_installs == obs.handler_removes + owners.exits + obs.handler_contexts);
    puts("drag ownership passed");
    return 0;
}
