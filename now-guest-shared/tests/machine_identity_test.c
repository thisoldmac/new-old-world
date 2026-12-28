#include "../src/machine_identity.h"
#include <assert.h>
#include <string.h>

static const char uuid[] = "baddeed0-5678-4abc-8def-0123456789ab";
static const char other[] = "12345678-1234-4321-9abc-000000000001";
static int state, writes, mismatch, fail;

int now_machine_read(char *out)
{
    if (state == 1) strcpy(out, mismatch ? other : uuid);
    return state;
}

int now_machine_create(const char *value)
{
    ++writes;
    assert(!strcmp(value, uuid));
    if (state || fail) return 0;
    state = 1;
    return 1;
}

static void greeting(const char *field)
{
    char hello[128] = "{\"type\":\"hello\"}";
    assert(now_machine_hello(hello, sizeof hello));
    assert(strstr(hello, field));
}

int main(void)
{
    char receipt[kMachineReceiptCap];
    assert(now_machine_uuid_valid(uuid));
    assert(!now_machine_uuid_valid("baddeed0-5678-1abc-8def-0123456789ab"));
    assert(!now_machine_uuid_valid("baddeed0-5678-4abc-0def-0123456789ab"));
    assert(!now_machine_uuid_valid("baddeed0-5678-4abc-8def-0123456789abX"));
    greeting("request");
    now_machine_receipt("broken", receipt);
    assert(!writes && !strstr(receipt, "machineUUID"));
    greeting("request");
    fail = 1;
    now_machine_receipt(uuid, receipt);
    assert(writes == 1 && !strstr(receipt, "machineUUID"));
    fail = 0;
    greeting("request");
    mismatch = 1;
    now_machine_receipt(uuid, receipt);
    assert(!strstr(receipt, "machineUUID"));
    state = -1;
    greeting("unavailable");
    now_machine_receipt(uuid, receipt);
    assert(writes == 2);
    state = mismatch = 0;
    greeting("request");
    now_machine_receipt(uuid, receipt);
    assert(strstr(receipt, uuid));
    greeting(uuid);
    now_machine_receipt(other, receipt);
    assert(writes == 3 && !strstr(receipt, other));
    return 0;
}
