#!/usr/bin/env python3
"""Drive the final-PEF load-time dependency guard through its real CLI."""

from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
GUARD = ROOT / "tools/verify-ppc-pef-imports"


def run_guard(imports: str) -> subprocess.CompletedProcess[str]:
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        xcoff = directory / "guest.xcoff"
        makepef = directory / "MakePEF"
        xcoff.write_bytes(b"fixture")
        makepef.write_text(
            "#!/bin/sh\n"
            "cat <<'EOF'\n"
            f"{imports}\n"
            "EOF\n"
            "exit 0\n"
        )
        makepef.chmod(0o755)
        return subprocess.run(
            [str(GUARD), str(xcoff), str(makepef)],
            capture_output=True,
            text=True,
            check=False,
        )


safe = run_guard('Imported Library 0: PEF name "CarbonLib"')
assert safe.returncode == 0, safe.stderr
assert "InterfaceLib/MLTE no" in safe.stdout

for unsafe in (
    'Imported Library 1: PEF name "InterfaceLib"',
    'Imported Library 1: PEF name "Textension"',
    'Imported Library 1: PEF name "Textension_CL"',
    "opened /toolchain/universal/libppc/libTextension.a for TXNNewObject",
):
    result = run_guard(
        'Imported Library 0: PEF name "CarbonLib"\n' + unsafe
    )
    assert result.returncode == 1, unsafe
    if "Textension" in unsafe:
        assert "REFUSED load-time MLTE" in result.stderr, result.stderr

missing_carbon = run_guard('Imported Library 0: PEF name "SomethingElse"')
assert missing_carbon.returncode == 1
assert "does not import CarbonLib" in missing_carbon.stderr

print("test_ppc_pef_import_guard: all passed")
