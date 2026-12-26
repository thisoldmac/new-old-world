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

show = module.split("static void chat_show(Boolean visible)\n{", 1)[1].split("HideControl(g_more_btn)", 1)[0]
if "set_visible(g_harness, g_r.sidebar_visible > 0, true)" not in show:
    raise SystemExit("Returning to Chat must restore the harness picker even without a new roster")

roster = module.split("case kChatAnswerRoster:", 1)[1].split(
    "case kChatAnswerProjects:", 1
)[0]
if roster.count("chat_sessions_view_replace(") != 1:
    raise SystemExit("Saved chats must settle into the Data Browser exactly once")
if roster.index("chat_sessions_view_replace(") < roster.index("} else {"):
    raise SystemExit("Saved chats mutate the Data Browser before paging settles")

if "\n        inval(&g_r.sidebar)" in roster:
    raise SystemExit("A roster page repaints the native browser before settlement")
if "chat_sessions_pulse(" in module:
    raise SystemExit("Idle activity timer repaints the native browser")
opened = module.split("static void opened_chat(int row)\n{", 1)[1].split("\n}", 1)[0]
if "inval(&g_body)" in opened:
    raise SystemExit("Opening a thread erases the navigator")

if "static ControlRef g_stop_btn;" not in module:
    raise SystemExit("Stop is not a separate stable native control")
if "chat_show_stop(g_streaming" not in module or "g_visible && !stop" not in module:
    raise SystemExit("Busy composer must switch the primary action when the draft changes")
if "case autoKey:" not in (ROOT / "src/main.c").read_text() or "chat_repeat_key(&event)" not in (ROOT / "src/main.c").read_text():
    raise SystemExit("Native key repeat never reaches the Chat editor")
if "chat_parse_activity(reply, &g_activity)" not in module:
    raise SystemExit("Chat status bypasses the typed guest lifecycle projection")

prompt_set = module.split("static void prompt_set(const char *text)", 1)[1].split("\n}", 1)[0]
popup = module.split("static void rebuild_model_popup(void)", 1)[1].split("\n}", 1)[0]
damage = []
if "inval(&g_r.input)" not in prompt_set:
    damage.append("restoring a queued prompt leaves TextEdit blank")
if "inval(&g_r.transcript)" not in popup:
    damage.append("model changes leave the empty transcript stale")
if damage:
    raise SystemExit(", ".join(damage))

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

result_answer = wire.split("static void chat_result_answer(", 1)[1].split(
    "static void service_chat", 1
)[0]
if "if (running > g.offer_seq) g.offer_seq = running;" not in result_answer:
    raise SystemExit("Rejoining a previous session can reuse the running id for a new ask")

for required in ("g_chatask.kind == kChatAnswerQueued",
                 "!now_json_find_bool(reply, \"ok\", 1)",
                 "id == g_chatask.id",
                 "g_chatask.pending = false;",
                 "chat_note(kChatAnswerResult, reply);"):
    if required not in result_answer:
        raise SystemExit(
            "A correlated queue refusal no longer clears the sole ask and "
            "reaches the ordinary result handler: missing " + required
        )

result_case = module.split("case kChatAnswerResult:", 1)[1].split(
    "case kChatAnswerError:", 1
)[0]
if "g_queue_run_after_replace = false;" not in result_case:
    raise SystemExit(
        "A refused queue replace leaves its run continuation armed"
    )

print("chat_workbench_source_test: all passed")
