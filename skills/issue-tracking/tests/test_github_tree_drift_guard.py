"""Offline tests for the github-mode drift-prevention contract.

`check-github-tree-drift.ps1` takes -FromJson so live GitHub issues are faked
with zero network calls; `wire-drift-guard.ps1` is exercised against throwaway
git repos, and `issue-tracker-init.ps1 -Apply -DryRun` proves the guard is
wired deterministically on first use.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_DIR / "scripts"
MANIFEST = {
    "schemaVersion": 2,
    "tracker": "github",
    "treeSource": "github",
    "treeFile": ".issues/tree.md",
    "repo": "acme/widgets",
}
TREE = """FILTER|is:issue
SUMMARY|themes=1|issues=2|total=3|P0=0|P1=0|P2=0|P3=0|blocked=0|cap=300|lookback=365

NEXT|0055|0038|none|todo|widget: pane actions

## THEME|0038|none|open|[WB-Widget] widget pane — delivery
- 0055|0038|0038|none|todo|widget: pane actions
- 0065|0038|0038|none|backlog|widget: baseline grounds on a beta release
"""
LIVE = {
    "issues": [
        {"number": 38, "state": "open", "title": "[WB-Widget] widget pane — delivery"},
        {"number": 55, "state": "closed", "state_reason": "completed", "title": "widget: pane actions"},
        {"number": 65, "state": "closed", "state_reason": "completed", "title": "widget: baseline grounds on a beta release"},
        {"number": 99, "state": "open", "title": "a pull request", "pull_request": {"url": "https://api.github.com/repos/acme/widgets/pulls/99"}},
    ]
}


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


@pytest.fixture()
def repo(tmp_path: Path) -> Path:
    subprocess.run(["git", "init", "-q"], cwd=str(tmp_path), check=True)
    (tmp_path / ".issues").mkdir(exist_ok=True)
    return tmp_path


def run_script(pwsh: str, name: str, args: list[str], cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / name), *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


def write_snapshot(repo: Path, tree: str = TREE, manifest: dict | None = None) -> Path:
    (repo / ".issues/issue-tracker.json").write_text(
        json.dumps(manifest if manifest is not None else MANIFEST, indent=2), encoding="utf-8"
    )
    (repo / ".issues/tree.md").write_text(tree, encoding="utf-8")
    fixture = repo / "live.json"
    fixture.write_text(json.dumps(LIVE, indent=2), encoding="utf-8")
    return fixture


def test_drift_check_flags_remote_closes(pwsh_exe: str, repo: Path):
    fixture = write_snapshot(repo)
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", ["-FromJson", str(fixture)], repo)
    assert res.returncode == 1, res.stdout + res.stderr
    assert "#55: tree=todo (open) vs GitHub=closed (completed)" in res.stdout
    assert "#65: tree=backlog (open) vs GitHub=closed (completed)" in res.stdout
    assert "RESULT: stale" in res.stdout


def test_drift_check_is_in_sync_after_reconcile_and_ignores_prs(pwsh_exe: str, repo: Path):
    reconciled = TREE.replace("none|todo|widget: pane actions", "none|done|widget: pane actions").replace(
        "none|backlog|widget: baseline", "none|done|widget: baseline"
    )
    fixture = write_snapshot(repo, tree=reconciled)
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", ["-FromJson", str(fixture)], repo)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "RESULT: in sync" in res.stdout
    assert "GitHub: 3 issue(s)" in res.stdout  # the PR row was ignored


def test_drift_check_flags_title_edit(pwsh_exe: str, repo: Path):
    reconciled = TREE.replace("none|todo|widget: pane actions", "none|done|widget: pane actions").replace(
        "none|backlog|widget: baseline", "none|done|widget: baseline"
    )
    fixture = write_snapshot(repo, tree=reconciled)
    live = json.loads(fixture.read_text(encoding="utf-8"))
    live["issues"][1]["title"] = "widget: renamed pane"
    fixture.write_text(json.dumps(live), encoding="utf-8")
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", ["-FromJson", str(fixture)], repo)
    assert res.returncode == 1, res.stdout + res.stderr
    assert "#55: title differs" in res.stdout


def test_drift_check_fails_closed_on_unreadable_input(pwsh_exe: str, repo: Path):
    # No manifest -> exit 2, never "in sync".
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", [], repo)
    assert res.returncode == 2
    assert "drift-check: ERROR manifest missing" in res.stdout

    fixture = write_snapshot(repo)
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", ["-FromJson", str(repo / "nope.json")], repo)
    assert res.returncode == 2
    assert "drift-check: ERROR" in res.stdout

    (repo / ".issues/tree.md").unlink()
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", ["-FromJson", str(fixture)], repo)
    assert res.returncode == 2
    assert "tree snapshot missing" in res.stdout


def test_drift_check_skips_non_github_tree_source(pwsh_exe: str, repo: Path):
    write_snapshot(repo, manifest={"schemaVersion": 2, "tracker": "local-markdown"})
    res = run_script(pwsh_exe, "check-github-tree-drift.ps1", [], repo)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "drift-check: SKIP" in res.stdout


def test_wire_guard_is_idempotent_and_check_detects_missing_block(pwsh_exe: str, repo: Path):
    write_snapshot(repo)
    hook = repo / ".githooks/pre-push"
    hook.parent.mkdir()
    hook.write_text("#!/bin/sh\necho existing hook\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "config", "core.hooksPath", ".githooks"], check=True)

    for _ in range(2):
        res = run_script(pwsh_exe, "wire-drift-guard.ps1", ["-Apply"], repo)
        assert res.returncode == 0, res.stdout + res.stderr
    text = hook.read_text(encoding="utf-8")
    assert text.count("# >>> issue-tracking drift guard (managed) >>>") == 1
    assert "echo existing hook" in text
    assert "check-github-tree-drift.ps1" in text

    res = run_script(pwsh_exe, "wire-drift-guard.ps1", ["-Check"], repo)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "wire-drift-guard: OK" in res.stdout

    hook.write_text("#!/bin/sh\necho existing hook\n", encoding="utf-8")
    res = run_script(pwsh_exe, "wire-drift-guard.ps1", ["-Check"], repo)
    assert res.returncode == 1
    assert "wire-drift-guard: MISSING" in res.stdout


def test_init_apply_wires_the_guard_at_bootstrap(pwsh_exe: str, repo: Path):
    res = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        ["-Apply", "-Tracker", "github", "-Repo", "acme/widgets", "-DryRun"],
        repo,
    )
    assert res.returncode == 0, res.stdout + res.stderr
    check = run_script(pwsh_exe, "wire-drift-guard.ps1", ["-Check"], repo)
    assert check.returncode == 0, check.stdout + check.stderr
    assert "wire-drift-guard: OK" in check.stdout
