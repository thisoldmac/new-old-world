#include "machine_identity.h"
#include <Files.h>
#include <Folders.h>
#include <OSUtils.h>
#include <string.h>

/* One name across architectures, side builds and application reinstalls. */
static OSErr identity_file(FSSpec *spec)
{
    static const unsigned char name[] = "\016NOW Machine ID";
    OSErr err = FindFolder(kOnSystemDisk, kPreferencesFolderType, kCreateFolder,
                           &spec->vRefNum, &spec->parID);
    if (!err) memcpy(spec->name, name, sizeof name);
    return err;
}

int now_machine_read(char *uuid)
{
    FSSpec spec;
    short file;
    long size, count = kMachineUUIDLength;
    OSErr err;
    if (identity_file(&spec)) return -1;
    err = FSpOpenDF(&spec, fsRdPerm, &file);
    if (err == fnfErr) return 0;
    if (err) return -1;
    err = GetEOF(file, &size);
    if (!err && size == count) err = FSRead(file, &count, uuid);
    if (FSClose(file) || err || size != kMachineUUIDLength || count != size) return -1;
    uuid[count] = 0;
    return now_machine_uuid_valid(uuid) ? 1 : -1;
}

int now_machine_create(const char *uuid)
{
    FSSpec spec;
    short file;
    long count = kMachineUUIDLength;
    OSErr err;
    /* Never open a pre-existing file for writing, even on a racing offer. */
    if (identity_file(&spec) || FSpCreate(&spec, 'NOWo', 'pref', smSystemScript))
        return 0;
    err = FSpOpenDF(&spec, fsWrPerm, &file);
    if (!err) {
        err = FSWrite(file, &count, uuid);
        if (FSClose(file) && !err) err = ioErr;
    }
    if (err || count != kMachineUUIDLength) {
        (void)FSpDelete(&spec);
        return 0;
    }
    return FlushVol(NULL, spec.vRefNum) == noErr;
}
