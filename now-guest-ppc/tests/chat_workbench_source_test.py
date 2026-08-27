#!/usr/bin/env python3
"""Source-level Carbon ownership guards for the Chat workbench shell."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
module = (ROOT / "src/chat/chat_module.c").read_text()
sessions = (ROOT / "src/chat/chat_sessions_view.c").read_text()
wire = (ROOT / "src/core/wire.c").read_text()

for constructor in (
    "NewDataBrowserItemDataUPP(item_data)",
    "NewDataBrowserItemNotificationUPP(item_notify)",
):
    if constructor not in sessions:
        raise SystemExit(f"Chat sessions browser lacks real CFM UPP: {constructor}")

if "now_control_adopt(owner, g_browser, kNowControlProcDataBrowser)" not in sessions:
    raise SystemExit("Chat sessions Data Browser is absent from the control registry")

roster = module.split("case kChatAnswerRoster:", 1)[1].split(
    "case kChatAnswerProjects:", 1
)[0]
if roster.count("chat_sessions_view_replace(") != 1:
    raise SystemExit("Saved chats must settle into the Data Browser exactly once")
if roster.index("chat_sessions_view_replace(") < roster.index("} else {"):
    raise SystemExit("Saved chats mutate the Data Browser before paging settles")

if "static ControlRef g_stop_btn;" not in module:
    raise SystemExit("Stop is not a separate stable native control")
if "g_streaming ? \"Queue\"" not in module:
    raise SystemExit("Busy composer does not expose Queue independently of Stop")
if "chat_parse_activity(reply, &g_activity)" not in module:
    raise SystemExit("Chat status bypasses the typed guest lifecycle projection")

send_prompt = module.split("static void send_prompt(void)", 1)[1].split(
    "static const char *current_project_ref", 1
)[0]
run_queue = module.split("static void run_queue(void)\n{", 1)[1].split(
    "static void cancel_queue", 1
)[0]
if "g_running_queue = false;" not in send_prompt:
    raise SystemExit("ordinary sends are incorrectly owned by queue lifecycle")
if "g_running_queue = true;" not in run_queue:
    raise SystemExit("queue runs do not retain their delivery lifecycle")
if "commit_running_queue_prompt();" not in module:
    raise SystemExit("accepted queued work never enters the live transcript")

queue_fn = wire.split("int now_wire_chat_queue(", 1)[1].split(
    "int now_wire_chat_project(", 1
)[0]
for op in ('"replace"', '"run"'):
    if op not in queue_fn:
        raise SystemExit(f"wire queue face lacks {op}")
if "chat_turn_begin();" not in queue_fn:
    raise SystemExit("queue run does not enter the normal streaming lifecycle")

print("chat_workbench_source_test: all passed")
