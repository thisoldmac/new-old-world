"""Run the guest recorder against a log sink and synthetic notifier events."""
from pathlib import Path
import subprocess
import tempfile

src = Path(__file__).resolve().parents[1] / "src"
core = src / "core"
events = """
enum { kOTProviderIsDisconnected = 1, kOTProviderIsReconnected,
       kOTProviderWillClose, kOTProviderIsClosed, kOTPortDisabled,
       kOTPortEnabled, kOTPortOffline, kOTPortOnline, kOTPortNetworkChange,
       T_DISCONNECT, T_ORDREL, T_BINDCOMPLETE, T_DATA };
"""
driver = r"""
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include "ot_trace.h"
#include "OpenTransport.h"
#include "nowlog.h"
static char log_lines[8192];
static int flushes;
void now_log(LogLevel level, const char *area, const char *fmt, ...) {
    va_list ap;
    size_t n = strlen(log_lines);
    va_start(ap, fmt);
    vsnprintf(log_lines + n, 100, fmt, ap);
    va_end(ap);
    strcat(log_lines, "\n");
}
Boolean now_log_disk_on(void) { return 1; }
void now_log_flush(void) { ++flushes; }
int main(void) {
    ot_trace_poll(10, 0, 0, 0);
    ot_trace_open(kTraceWire, 0, 1);
    ot_trace_open(kTraceWorker, -23, 0);
    ot_trace_open(kTraceUDP, 0, 1);
    ot_trace_close(kTraceUDP, -5, 0);
    ot_trace_close(kTraceWire, 0, -12);
    log_lines[0] = 0;
    ot_trace_event(kTraceWire, kOTProviderWillClose, -3);
    ot_trace_event(kTraceWire, kOTProviderIsClosed, -8);
    ot_trace_event(kTraceWire, T_DATA, 0);
    if (log_lines[0] || flushes != 1) return 1;
    ot_trace_poll(311, 4, 301, 0);
    ot_trace_poll(312, 4, 301, 0);
    if (flushes != 2) return 2;
    ot_trace_poll(313, 0, 301, 1);
    if (flushes != 3) return 3;
    puts(log_lines);
    return 0;
}
"""
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "Carbon.h").write_text("typedef unsigned char Boolean;\n")
    (root / "OpenTransport.h").write_text(events)
    (root / "driver.c").write_text(driver)
    subprocess.run(["cc", "-std=c99", "-I", str(root), "-I", str(core),
                    str(root / "driver.c"), str(core / "ot_trace.c"),
                    "-o", str(root / "trace")], check=True)
    lines = subprocess.check_output([str(root / "trace")], text=True)
    for expected in ("wire open=1 close=0 openErr=0 closeErr=1",
                     "udp open=1 close=1 openErr=0 closeErr=0",
                     "worker open=0 close=0 openErr=1 closeErr=0",
                     "tick=311 phase=4 rxAgeTicks=10", "tick=313 phase=0"):
        assert expected in lines, expected
    assert lines.count("wire events=2 last=0x4 result=-8") == 1, lines

main = (src / "main.c").read_text()
assert main.index("now_continuity_shutdown();") < main.index("conn_trace_poll(1);")
for path, opens in (("core/wire.c", 1), ("input/continuity_intake.c", 1),
                    ("web/web_proxy_ot.c", 2)):
    source = (src / path).read_text()
    assert source.count("now_provider_open(") == opens, path
    assert source.count("now_provider_close(") == 1, path
    assert "now_provider_event(" in source, path
    assert "gNowOT.openEndpoint(" not in source and "gNowOT.closeProvider(" not in source
provider = (core / "ot_provider.c").read_text()
assert "ot_trace_open(owner, *err, ep" in provider
assert "ot_trace_close(owner, unbind, closed)" in provider
assert "ot_trace_event(owner, event, result)" in provider
assert main.index("now_continuity_shutdown();") < main.index("now_ot_shutdown();")
udp = (src / "input/continuity_intake.c").read_text().split("static int open_udp(")[1].split("\n}")[0]
assert udp.index("gNowOT.bind(") < udp.index("gNowOT.setAsynchronous(")
assert "now_peek_withdraw_endpoint();" in (core / "wire.c").read_text().split("void conn_shutdown(void)")[1].split("\n}")[0]
