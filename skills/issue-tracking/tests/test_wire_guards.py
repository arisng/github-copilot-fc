"""wire-guards.ps1 aggregator tests.

Existing consumer repos upgrade one guard at a time: after
`npx skills update issue-tracking` the new skill copy ships a guard the repo
has not wired yet. wire-guards.ps1 is the single every-run entry point that
checks or applies every github preToolUse guard wire script, so an upgrade is
detected (MISSING or STALE) and applied without naming each guard.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_DIR / "scripts"

GITHUB_MANIFEST = {
    "schemaVersion": 2,
    "tracker": "github",
    "treeSource": "github",
    "repo": "acme/widgets",
}

GUARD_WIRE_SCRIPTS = (
    "wire-filing-guard.ps1",
    "wire-pr-body-guard.ps1",
    "wire-body-format-guard.ps1",
)
GUARD_HOOKS = (
    ".github/hooks/issue-filing-guard.ps1",
    ".github/hooks/pr-body-acceptance-criteria-guard.ps1",
    ".github/hooks/issue-body-format-guard.ps1",
)
GUARD_HOOK_NAMES = (
    "issue-filing-guard.ps1",
    "pr-body-acceptance-criteria-guard.ps1",
    "issue-body-format-guard.ps1",
)


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


@pytest.fixture()
def repo(tmp_path: Path) -> Path:
    root = tmp_path / "repo"
    (root / ".issues").mkdir(parents=True)
    (root / ".issues" / "issue-tracker.json").write_text(
        json.dumps(GITHUB_MANIFEST, indent=2), encoding="utf-8"
    )
    return root


def run_script(pwsh: str, name: str, args: list[str], cwd: Path):
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / name), *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )


def test_check_reports_missing_then_apply_wires_all_guards(pwsh_exe: str, repo: Path) -> None:
    check = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert check.returncode == 1, check.stdout + check.stderr
    for wire in GUARD_WIRE_SCRIPTS:
        stem = wire.removesuffix(".ps1")
        assert f"{stem}: MISSING" in check.stdout
    assert "wire-guards: FAILED 3 of 3 guard(s)" in check.stdout
    assert not any((repo / hook).exists() for hook in GUARD_HOOKS)

    applied = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr
    for wire in GUARD_WIRE_SCRIPTS:
        stem = wire.removesuffix(".ps1")
        assert f"{stem}: INSTALLED" in applied.stdout
    assert "wire-guards: OK all 3 github guard(s)" in applied.stdout
    assert all((repo / hook).exists() for hook in GUARD_HOOKS)

    doc = json.loads((repo / ".github/hooks/hooks.json").read_text(encoding="utf-8"))
    commands = [
        entry.get("powershell", "")
        for entry in doc["hooks"]["preToolUse"]
    ]
    for hook_name in GUARD_HOOK_NAMES:
        assert any(cmd.endswith(hook_name) for cmd in commands)

    ok = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert ok.returncode == 0, ok.stdout + ok.stderr
    for wire in GUARD_WIRE_SCRIPTS:
        stem = wire.removesuffix(".ps1")
        assert f"{stem}: OK" in ok.stdout
    assert "wire-guards: OK all 3 github guard(s)" in ok.stdout


def test_apply_is_idempotent(pwsh_exe: str, repo: Path) -> None:
    first = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert first.returncode == 0, first.stdout + first.stderr
    hooks_json = repo / ".github/hooks/hooks.json"
    before = hooks_json.read_text(encoding="utf-8")

    second = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert second.returncode == 0, second.stdout + second.stderr
    assert "INSTALLED" not in second.stdout
    assert "wire-guards: OK all 3 github guard(s)" in second.stdout
    assert hooks_json.read_text(encoding="utf-8") == before


def test_existing_repo_upgrade_wires_only_the_new_guard(pwsh_exe: str, repo: Path) -> None:
    for wire in ("wire-filing-guard.ps1", "wire-pr-body-guard.ps1"):
        seeded = run_script(pwsh_exe, wire, ["-Apply"], repo)
        assert seeded.returncode == 0, seeded.stdout + seeded.stderr

    check = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert check.returncode == 1, check.stdout + check.stderr
    assert "wire-filing-guard: OK" in check.stdout
    assert "wire-pr-body-guard: OK" in check.stdout
    assert "wire-body-format-guard: MISSING" in check.stdout

    applied = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr
    assert "wire-body-format-guard: INSTALLED" in applied.stdout
    assert "wire-filing-guard: INSTALLED" not in applied.stdout
    assert "wire-pr-body-guard: INSTALLED" not in applied.stdout

    ok = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert ok.returncode == 0, ok.stdout + ok.stderr


def test_check_reports_stale_guard_and_apply_refreshes(pwsh_exe: str, repo: Path) -> None:
    applied = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr

    hook = repo / ".github/hooks/issue-body-format-guard.ps1"
    hook.write_text(hook.read_text(encoding="utf-8") + "\n# locally edited\n", encoding="utf-8")

    stale = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert stale.returncode == 1, stale.stdout + stale.stderr
    assert "wire-body-format-guard: STALE" in stale.stdout
    assert "wire-guards: FAILED 1 of 3 guard(s): wire-body-format-guard.ps1" in stale.stdout

    refreshed = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert refreshed.returncode == 0, refreshed.stdout + refreshed.stderr
    assert "wire-body-format-guard: INSTALLED" in refreshed.stdout
    assert "wire-filing-guard: INSTALLED" not in refreshed.stdout

    ok = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert ok.returncode == 0, ok.stdout + ok.stderr


def test_non_github_tracker_skips_all_guards(pwsh_exe: str, repo: Path) -> None:
    (repo / ".issues" / "issue-tracker.json").write_text(
        json.dumps({"schemaVersion": 2, "tracker": "local-markdown"}), encoding="utf-8"
    )
    check = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], repo)
    assert check.returncode == 0, check.stdout + check.stderr
    assert check.stdout.count("SKIP") == 3
    assert "wire-guards: OK all 3 github guard(s)" in check.stdout

    applied = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr
    assert not (repo / ".github").exists()


def test_repo_root_works_from_another_directory(
    pwsh_exe: str, repo: Path, tmp_path: Path
) -> None:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    check = run_script(
        pwsh_exe, "wire-guards.ps1", ["-Check", "-RepoRoot", str(repo)], elsewhere
    )
    assert check.returncode == 1, check.stdout + check.stderr
    assert "wire-body-format-guard: MISSING" in check.stdout

    applied = run_script(
        pwsh_exe, "wire-guards.ps1", ["-Apply", "-RepoRoot", str(repo)], elsewhere
    )
    assert applied.returncode == 0, applied.stdout + applied.stderr
    assert all((repo / hook).exists() for hook in GUARD_HOOKS)


def test_missing_manifest_and_mode_validation(pwsh_exe: str, tmp_path: Path) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()

    missing = run_script(pwsh_exe, "wire-guards.ps1", ["-Check"], empty)
    assert missing.returncode == 2, missing.stdout + missing.stderr
    assert "wire-guards: FAILED 3 of 3 guard(s)" in missing.stdout

    both = run_script(pwsh_exe, "wire-guards.ps1", ["-Apply", "-Check"], empty)
    assert both.returncode == 2
    neither = run_script(pwsh_exe, "wire-guards.ps1", [], empty)
    assert neither.returncode == 2


def test_aggregator_lists_every_github_guard_wire_script() -> None:
    source = (SCRIPTS / "wire-guards.ps1").read_text(encoding="utf-8")
    match = re.search(r"\$guards\s*=\s*@\((?P<body>.*?)\)", source, re.S)
    assert match is not None
    listed = set(re.findall(r"'([^']+\.ps1)'", match.group("body")))
    # wire-drift-guard.ps1 owns the pre-push block (different contract: no -RepoRoot).
    guard_wires = {
        path.name
        for path in SCRIPTS.glob("wire-*-guard.ps1")
        if path.name != "wire-drift-guard.ps1"
    }
    assert listed == guard_wires
