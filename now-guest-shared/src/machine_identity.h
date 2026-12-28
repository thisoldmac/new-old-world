#ifndef NOW_MACHINE_IDENTITY_H
#define NOW_MACHINE_IDENTITY_H

enum { kMachineUUIDLength = 36, kMachineReceiptCap = 96 };

int now_machine_uuid_valid(const char *uuid);
int now_machine_hello(char *json, long cap);
void now_machine_receipt(const char *offer, char *receipt);

/* File Manager boundary. Missing, readable and damaged are distinct. */
int now_machine_read(char *uuid);
int now_machine_create(const char *uuid);

#endif
