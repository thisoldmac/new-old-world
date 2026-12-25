"""ToolServer jobs must advance with the Workshop closed or on another page."""
from pathlib import Path

src = Path(__file__).resolve().parents[1] / "src"
main = (src / "main.c").read_text()
page = (src / "development/development_module.c").read_text()
tick = "now_development_runtime_idle();"
loop = main[main.index("dispatch_pending_menu_choice();"):main.index("now_receive_progress_idle();")]
assert loop.count(tick) == 1 and loop.index(tick) < loop.index("workshop_idle();"), (
    "missing page-independent development tick before Workshop refresh")
assert tick not in page, "Projects would double-pump the ToolServer job"
