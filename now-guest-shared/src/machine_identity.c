#include "machine_identity.h"
#include <string.h>

static int requested;

int now_machine_uuid_valid(const char *uuid)
{
    int i;
    if (!uuid || strlen(uuid) != kMachineUUIDLength) return 0;
    for (i = 0; i < kMachineUUIDLength; ++i) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (uuid[i] != '-') return 0;
        } else if (!strchr("0123456789abcdefABCDEF", uuid[i])) return 0;
    }
    return uuid[14] == '4' && strchr("89abAB", uuid[19]) != NULL;
}

int now_machine_hello(char *json, long cap)
{
    char uuid[kMachineUUIDLength + 1];
    long n = (long)strlen(json);
    int state = now_machine_read(uuid);
    requested = state == 0;
    if (n < 1 || json[n - 1] != '}' || cap - n < 56) return 0;
    if (state > 0 && now_machine_uuid_valid(uuid)) {
        strcpy(json + n - 1, ",\"machineUUID\":\"");
        strcat(json, uuid);
        strcat(json, "\"}");
    } else {
        strcpy(json + n - 1, requested ? ",\"machineIdentity\":\"request\"}"
                                      : ",\"machineIdentity\":\"unavailable\"}");
    }
    return 1;
}

void now_machine_receipt(const char *offer, char *receipt)
{
    char saved[kMachineUUIDLength + 1];
    int allowed = requested;
    requested = 0;
    strcpy(receipt, "{\"type\":\"machine.saved\"");
    if (allowed && now_machine_uuid_valid(offer) && now_machine_create(offer)
        && now_machine_read(saved) == 1 && !strcmp(offer, saved)) {
        strcat(receipt, ",\"machineUUID\":\"");
        strcat(receipt, saved);
        strcat(receipt, "\"");
    }
    strcat(receipt, "}");
}
