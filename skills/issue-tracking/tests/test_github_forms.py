"""GitHub Issue Forms guidance, filing guard, and PR-body AC guard tests.

Consumer feedback: `tracker: github` repos ship `.github/ISSUE_TEMPLATE/*.yml`
form definitions that github.com enforces in the web UI only; `gh issue create`
bypasses every validation. These tests prove the skill derives the form shape,
enforces it at the tool edge, and keeps the issue body's acceptance-criteria
checkboxes as the single status surface.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_DIR / "scripts"

FORM_YML = """name: Task
title: "[Task] <plain English description>"
body:
  - type: markdown
    attributes:
      value: |
        ## Not a required section
  - type: dropdown
    id: subtype
    attributes:
      label: Task subtype
      options:
        - refactor
        - follow-up
    validations:
      required: true
  - type: textarea
    id: goal
    attributes:
      label: Goal
      description: |
        ## Fenced example
        placeholder only
      placeholder: |
        - [ ] fake
    validations:
      required: true
  - type: textarea
    id: ac
    attributes:
      label: Acceptance criteria
      placeholder: |
        - [ ] <observable outcome>
    validations:
      required: true
  - type: textarea
    id: context
    attributes:
      label: Additional context
"""

GOOD_BODY = (
    "## Task subtype\n\nfollow-up\n\n"
    "## Goal\n\nReduce drift\n\n"
    "## Acceptance criteria\n\n- [ ] The form shape is enforced\n"
)

GITHUB_MANIFEST = {
    "schemaVersion": 2,
    "tracker": "github",
    "treeSource": "github",
    "repo": "acme/widgets",
    # Literal on purpose: the guard compares the milestone verbatim, so the
    # fixture must not depend on the month the suite runs in.
    "activeMilestone": "Milestone 2612",
}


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
    (root / ".github" / "ISSUE_TEMPLATE").mkdir(parents=True)
    (root / ".github" / "hooks").mkdir(parents=True)
    (root / ".issues" / "issue-tracker.json").write_text(
        json.dumps(GITHUB_MANIFEST, indent=2), encoding="utf-8"
    )
    (root / ".github" / "ISSUE_TEMPLATE" / "task.yml").write_text(FORM_YML, encoding="utf-8")
    (root / ".github" / "ISSUE_TEMPLATE" / "config.yml").write_text(
        "blank_issues_enabled: false\n", encoding="utf-8"
    )
    return root


def run_script(pwsh: str, name: str, args: list[str], cwd: Path):
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / name), *args],
        cwd=str(cwd), capture_output=True, text=True,
        encoding="utf-8", errors="replace", timeout=120,
    )


def run_guard(pwsh: str, repo: Path, name: str, command: str):
    import os
    payload = json.dumps({"toolName": "powershell", "toolArgs": {"command": command}})
    env = dict(os.environ)
    # The guard reads parent types and milestones with gh unless the seams are set.
    env["ISSUE_TRACKING_PARENT_TYPE_MAP"] = ""
    env["ISSUE_TRACKING_EXISTING_MILESTONES"] = "Milestone 2612"
    proc = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / name)],
        cwd=str(repo), input=payload, capture_output=True, text=True,
        encoding="utf-8", errors="replace", timeout=60, env=env,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    text = proc.stdout.strip()
    return json.loads(text) if text else None


def test_form_reader_ignores_config_markdown_and_block_scalars(repo: Path) -> None:
    # Probed through the CLI: config.yml excluded, markdown + fenced headings
    # ignored, required dropdown/textarea labels kept in form order.
    import shutil as _shutil
    skill = repo.parent / "skill"
    _shutil.copytree(SKILL_DIR, skill)
    listed = subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(skill / "scripts" / "issue-template.ps1"), "-List"],
        cwd=str(repo), capture_output=True, text=True, encoding="utf-8", errors="replace",
        timeout=120,
    )
    assert listed.returncode == 0, listed.stdout + listed.stderr
    assert listed.stdout.strip() == "FORM|task|[Task]|Task subtype; Goal; Acceptance criteria"

    shown = subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(skill / "scripts" / "issue-template.ps1"), "-Show", "[Task]"],
        cwd=str(repo), capture_output=True, text=True, encoding="utf-8", errors="replace",
        timeout=120,
    )
    assert shown.returncode == 0, shown.stdout + shown.stderr
    assert "## Task subtype" in shown.stdout
    assert "## Acceptance criteria" in shown.stdout
    assert "- [ ] <observable outcome>" in shown.stdout
    assert "## Not a required section" not in shown.stdout


def test_filing_guard_enforces_form_title_sections_and_ac_item(
    pwsh_exe: str, repo: Path
) -> None:
    cmd = (
        'gh issue create --title "[Task] do it" --parent 1 --milestone "Milestone 2612" '
        f'--body "{GOOD_BODY}"'
    )
    assert run_guard(pwsh_exe, repo, "issue-filing-guard.ps1", cmd) is None

    no_prefix = run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "do it" --parent 1 --milestone "Milestone 2612"',
    )
    assert no_prefix is not None and "[Task]" in no_prefix["permissionDecisionReason"]

    (repo / "draft.md").write_text(
        "## Task subtype\n\nfollow-up\n\n## Goal\n\ng\n\n"
        "## Acceptance criteria\n\n- [ ] TBD\n",
        encoding="utf-8",
    )
    placeholder = run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "[Task] do it" --parent 1 --milestone "Milestone 2612" '
        "--body-file draft.md",
    )
    assert placeholder is not None
    assert "written acceptance-criteria checklist item" in placeholder["permissionDecisionReason"]

    missing = run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "[Task] do it" --parent 1 --milestone "Milestone 2612" '
        '--body "## Goal\\n\\ng"',
    )
    assert missing is not None
    assert "'## Task subtype'" in missing["permissionDecisionReason"]

    # A here-string body is deliberately not inspected (the hook strips it to
    # avoid tokenizing the body as statements); the title prefix still applies.
    here = (
        'gh issue create --title "[Task] do it" --parent 1 --milestone "Milestone 2612" --body @\'\n'
        "## Goal\n\ng\n'@"
    )
    assert run_guard(pwsh_exe, repo, "issue-filing-guard.ps1", here) is None

    # An inline `#` comment after a valid create must still allow the call.
    assert run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "[Task] do it" --parent 1 --milestone "Milestone 2612" # note',
    ) is None


def test_filing_guard_allows_root_theme_without_parent_or_form(
    pwsh_exe: str, repo: Path
) -> None:
    # A Theme is the root issue type: no parent to name, and no Issue Form exists
    # for it, so --type Theme passes the parent and form rules even without a
    # form title prefix or required sections.
    theme = run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "Make pre-merge verification hermetic" --type Theme '
        '--milestone "Milestone 2612" --body "## Summary\\n\\nx"',
    )
    assert theme is None

    task = run_guard(
        pwsh_exe, repo, "issue-filing-guard.ps1",
        'gh issue create --title "[Task] do it" --type Task --milestone "Milestone 2612"',
    )
    assert task is not None
    assert "a native parent issue (--parent <number>)" in task["permissionDecisionReason"]


def test_wire_pr_body_guard_and_ac_enforcement(pwsh_exe: str, repo: Path) -> None:
    check = run_script(pwsh_exe, "wire-pr-body-guard.ps1", ["-Check"], repo)
    assert check.returncode == 1 and "MISSING" in check.stdout
    applied = run_script(pwsh_exe, "wire-pr-body-guard.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr
    check = run_script(pwsh_exe, "wire-pr-body-guard.ps1", ["-Check"], repo)
    assert check.returncode == 0 and "OK" in check.stdout
    hooks = json.loads((repo / ".github" / "hooks" / "hooks.json").read_text(encoding="utf-8"))
    assert any("pr-body-acceptance-criteria-guard.ps1" in str(e) for e in hooks["hooks"]["preToolUse"])

    # Wired hook denies a PR body restating acceptance criteria.
    deny = run_guard(
        pwsh_exe, repo, "pr-body-acceptance-criteria-guard.ps1",
        'gh pr create --title "Fix" --body "## Acceptance criteria\\n\\n- [x] Done"',
    )
    assert deny is not None and deny["permissionDecision"] == "deny"

    allow = run_guard(
        pwsh_exe, repo, "pr-body-acceptance-criteria-guard.ps1",
        'gh pr create --title "Fix" --body "Refs: #12 - criteria recorded and ticked on the issue"',
    )
    assert allow is None


def test_init_apply_wires_all_github_guards(pwsh_exe: str, repo: Path) -> None:
    # Bootstrap writes a fresh manifest and installs all three github guards.
    fresh = repo.parent / "fresh"
    fresh.mkdir()
    out = run_script(
        pwsh_exe, "issue-tracker-init.ps1",
        ["-Apply", "-Tracker", "github", "-Repo", "acme/widgets", "-TreeSource", "github"],
        fresh,
    )
    assert out.returncode == 0, out.stdout + out.stderr
    assert "wire-filing-guard: INSTALLED" in out.stdout
    assert "wire-pr-body-guard: INSTALLED" in out.stdout
    assert "wire-body-format-guard: INSTALLED" in out.stdout
    assert "wire-guards: OK all 3 github guard(s)" in out.stdout
