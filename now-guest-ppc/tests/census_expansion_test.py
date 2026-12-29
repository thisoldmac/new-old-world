"""Exercise the guest gatherers against a host-side fake CFM and registry."""
from pathlib import Path
import subprocess
import tempfile

src = Path(__file__).resolve().parents[1] / "src/census"
code = (src / "census_probes.c").read_text()


def section(start, end):
    i = code.index(start)
    return code[i:code.index(end, i)]


fixture = r"""
#include "census.h"
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <assert.h>
typedef int OSStatus, RegEntryIter, RegEntryIterationOp, RegEntryID, Boolean;
typedef int CFragConnectionID, CFragSymbolClass;
typedef short SInt16;
typedef unsigned long UInt32, ItemCount, RegPropertyValueSize;
typedef char *Ptr, Str255[256], RegPropertyName;
enum { noErr, kPowerPCCFragArch, kReferenceCFrag, gestaltNameRegistryVersion,
       kRegIterDescendants, kRegIterContinue };
#define CopyCStringToPascal(s,p) strcpy(p,s)
static int modern=1, legacy, pci=1, ids, walks, nodes=64, iter_error=-1, name_error=-1, cs_error;
static int Gestalt(int s,long *v) {return pci ? 0 : -1;}
static int create(int *i) {*i=0; walks++; return 0;}
static int close_iter(int *i) {walks--; return 0;}
static int dispose(int *id) {ids--; return 0;}
static int next(int *i,int op,int *id,int *done) {
    if (*i==iter_error || op!=(*i?kRegIterContinue:kRegIterDescendants)) return -42;
    if (!(*done=*i>=nodes)) {*id=(*i)++; ids++;}
    return 0;
}
static int name(const int *id,const char *key,void *out,RegPropertyValueSize *size) {
    if (strcmp(key,"name") || *id==name_error) return -43;
    *size=snprintf(out,*size,"node%d",*id); return 0;
}
static int info(ItemCount *count, UInt32 *level, UInt32 *version) {
    *count=2; *level=0x501; *version=0x100; return cs_error;
}
static int GetSharedLibrary(char *s,int a,int b,int *conn,Ptr *p,char *e) {
    if (!strcmp(s,"NameRegistryLib")) {assert(pci); *conn=1; return 0;}
    if (!strcmp(s,"PCCard") && modern) {*conn=2; return 0;}
    return -1;
}
static int FindSymbol(int c,char *s,Ptr *p,int *cls) {
#define SYM(sym,f,n) if(c==n && !strcmp(s,#sym)){*p=(Ptr)f;return 0;}
    SYM(RegistryEntryIterateCreate,create,1)
    SYM(RegistryEntryIterate,next,1)
    SYM(RegistryEntryIterateDispose,close_iter,1)
    SYM(RegistryEntryIDDispose,dispose,1)
    SYM(RegistryPropertyGet,name,1)
    SYM(PCCardGetCardServicesInfo,info,2)
    return -1;
}
static int census_trap_ready(void) {legacy++; return 1;}
static int trap_present(int t,char *s,CensusPage *p) {return 1;}
static int census_cs_info(unsigned char *s,unsigned short *n,unsigned short *r,
                          unsigned short *l,unsigned char *v,unsigned short cap) {
    *n=4; *l=0x201; strcpy((char*)v,"Apple"); return 0;
}
"""
tests = r"""
int main(int argc, char **argv) {
    CensusPage p;
    page_init(&p);
    if (argc>1) {
        modern=0;
        gather_pccard(0,&p);
        assert(legacy && p.count==3 && !strcmp(p.rows[1].raw,"4"));
        return 0;
    }
    gather_pccard(0,&p);
    assert(!legacy && p.count>=2 && !strcmp(p.rows[1].raw,"2"));
    cs_error=-7; page_init(&p); gather_pccard(0,&p);
    assert(p.outcome==kCensusFailed && !legacy);
    pci=0; page_init(&p); gather_pci(0,&p); assert(p.outcome==kCensusAbsent);
    pci=1;
    for(int start=0;start<nodes;start+=kCensusPageMax) {
        page_init(&p); gather_pci(start,&p);
        assert(!ids && !walks && p.count==kCensusPageMax && p.outcome==kCensusPresent);
        assert(p.more==(start+p.count<nodes));
        if(p.more) assert(p.next_cursor==start+p.count);
        for(int i=0;i<p.count;i++){
            char expected[32]; sprintf(expected,"node%d",start+i);
            assert(!strcmp(p.rows[i].name,expected));
        }
    }
    iter_error=0; page_init(&p); gather_pci(0,&p);
    assert(p.outcome==kCensusFailed && !walks);
    iter_error=-1; name_error=2; page_init(&p); gather_pci(0,&p);
    assert(p.outcome==kCensusPartial && p.count==kCensusPageMax && !ids && !walks);
    assert(p.more && !strcmp(p.rows[3].name,"node3"));
    name_error=-1; iter_error=3; page_init(&p); gather_pci(0,&p);
    assert(p.outcome==kCensusPartial && p.count==3 && !ids && !walks && !p.more);
    iter_error=-1; nodes=19; page_init(&p); gather_pci(16,&p);
    assert(p.count==3 && !p.more && !ids && !walks);
    name_error=-1; nodes=0; page_init(&p); gather_pci(0,&p);
    assert(p.outcome==kCensusAbsent && !ids && !walks);
    return 0;
}
"""
with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / "expansion"
    source = fixture + section("static void set_row", "/* --- shared resolution") + \
        section("static Ptr resolve_one", "static void resolve_scsi") + \
        section("/* --- pccard:", "/* --- power:") + \
        section("/* --- pci:", "/* --- dispatch") + tests
    subprocess.run(["cc","-std=c11","-I",src,"-x","c","-","-o",exe],
                   input=source, text=True, check=True)
    subprocess.run([exe,"legacy"], check=True)
    subprocess.run([exe], check=True)
