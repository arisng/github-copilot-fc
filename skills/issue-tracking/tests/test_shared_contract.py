"""The shared issue contract (references/issue-field-contract.md).

Pins the three behaviours the 3.0 contract change introduced:

1. **Manifest relocation** - every script reads `.issues/issue-tracker.json`
   and refuses a legacy `.github/issue-tracker.json` with the exact migration
   command instead of silently running on defaults (or writing a second
   manifest beside the legacy one).
2. **GitHub-native statuses** - the canonical set (draft, backlog, todo,
   in-progress, in-review, done, not-planned, duplicate, plus the sanctioned
   local extension `blocked`) passes the gate, the pre-3.0 aliases `open` and
   `dropped` stay accepted, and the acceptance-criteria scope covers every live
   status while settled statuses stay exempt.
3. **New shared-contract fields** - `milestone`, `development` and
   `relationships` are core fields (never "unknown frontmatter"), with their
   shapes and relationship targets gated.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]

MANIFEST = {
    "schemaVersion": 2,
    "tracker": "local-markdown",
    "issuesDir": ".issues",
    "treeFile": ".issues/tree.md",
}

CANONICAL_STATUSES = [
    "draft",
    "backlog",
    "todo",
    "in-progress",
    "in-review",
    "blocked",
    "done",
    "not-planned",
    "duplicate",
]


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


@pytest.fixture
def skill(tmp_path: Path) -> Path:
    """A consumer-style install: the skill copied into the temp dir."""
    dst = tmp_path / "skill-install"
    shutil.copytree(SKILL_DIR, dst)
    return dst


def run_script(
    pwsh: str, script: Path, args: tuple, cwd: Path
) -> subprocess.CompletedProcess:
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(script), *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )


def issue_doc(
    number: str,
    *,
    status: str,
    type: str = "task",
    theme: str | None = "0001",
    parent: str | None = None,
    ac: str = "full",
    extra: tuple[str, ...] = (),
) -> str:
    front = [
        "---",
        f'id: "{number}"',
        f'title: "Issue {number}"',
        f"status: {status}",
        "priority: P2",
        f"type: {type}",
        "created: 2026-01-01",
    ]
    if theme is not None:
        front.append(f"theme: {theme}")
    if parent is not None:
        front.append(f"parent: {parent}")
    front.extend(extra)
    front += ["---", "", "## Summary", "", "Body.", ""]
    if type != "theme" and ac == "full":
        front += ["## Acceptance Criteria", "", "- [ ] Body holds", ""]
    elif type != "theme" and ac == "heading":
        front += ["## Acceptance Criteria", ""]
    front += ["## Notes", "", "Notes.", ""]
    return "\n".join(front)


def write(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8")


def make_repo(tmp_path: Path, files: dict[str, str], manifest: dict | None = MANIFEST) -> Path:
    repo = tmp_path / "repo"
    (repo / ".issues").mkdir(parents=True)
    if manifest is not None:
        write(repo / ".issues" / "issue-tracker.json", json.dumps(manifest))
    for name, text in files.items():
        write(repo / ".issues" / name, text)
    return repo


def run_gate(pwsh: str, skill: Path, repo: Path, *args: str) -> subprocess.CompletedProcess:
    return run_script(pwsh, skill / "scripts" / "issue-tree.ps1", args, repo)


# ---------------------------------------------------------------------------
# 1. Manifest relocation: legacy path refused with the migration command
# ---------------------------------------------------------------------------

LEGACY_MIGRATION_NEEDLE = (
    "legacy manifest at .github/issue-tracker.json - migrate it first: "
    "New-Item -ItemType Directory -Force .issues; "
    "git mv .github/issue-tracker.json .issues/issue-tracker.json"
)


@pytest.mark.parametrize(
    ("script", "args"),
    [
        ("issue-tree.ps1", ()),
        ("issue-new-id.ps1", ()),
        ("render-issue-tree.ps1", ()),
        ("sync-github-tree.ps1", ()),
        ("issue-template.ps1", ("-Validate",)),
        ("issue-tracker-init.ps1", ("-Apply", "-Tracker", "local-markdown")),
    ],
)
def test_legacy_manifest_is_refused_with_migration(
    tmp_path: Path, pwsh_exe: str, skill: Path, script: str, args: tuple
) -> None:
    # A repo that has not migrated: only the legacy manifest exists. Every
    # entry point must stop with the migration command rather than run on
    # defaults (which would silently ignore the configured tracker) or write a
    # second manifest beside the legacy one.
    repo = tmp_path / "repo"
    (repo / ".github").mkdir(parents=True)
    write(repo / ".github" / "issue-tracker.json", json.dumps(MANIFEST))
    out = run_script(pwsh_exe, skill / "scripts" / script, args, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert LEGACY_MIGRATION_NEEDLE in out.stdout, out.stdout
    assert not (repo / ".issues" / "issue-tracker.json").exists(), "no second manifest"


def test_probe_reports_the_legacy_manifest(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # -Probe is evidence-only: it must surface the legacy path (and the move)
    # so step 0 can migrate instead of inferring a fresh tracker.
    repo = tmp_path / "repo"
    (repo / ".github").mkdir(parents=True)
    write(repo / ".github" / "issue-tracker.json", json.dumps(MANIFEST))
    out = run_script(
        pwsh_exe, skill / "scripts" / "issue-tracker-init.ps1", ("-Probe",), repo
    )
    assert out.returncode == 0, out.stdout + out.stderr
    assert "MANIFEST|absent|.issues/issue-tracker.json" in out.stdout, out.stdout
    assert "MANIFEST|legacy|.github/issue-tracker.json" in out.stdout, out.stdout
    assert "MIGRATE|git mv .github/issue-tracker.json .issues/issue-tracker.json" in out.stdout


# ---------------------------------------------------------------------------
# 2. Statuses: canonical set accepted, aliases kept, AC scope = live work
# ---------------------------------------------------------------------------

def test_canonical_statuses_pass_the_gate(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # One theme plus a child per canonical status: every value the shared
    # contract declares must parse and validate (the theme stays `todo` while
    # its children are live work).
    files = {"0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None)}
    for offset, status in enumerate(CANONICAL_STATUSES[:6], start=2):
        number = f"{offset:04d}"
        files[f"{number}-work.md"] = issue_doc(number, status=status)
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr


def test_legacy_status_aliases_still_pass(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # open -> todo, dropped -> not-planned: a pre-3.0 store keeps passing
    # without being rewritten.
    files = {
        "0001-waves.md": issue_doc("0001", status="open", type="theme", theme=None),
        "0002-old.md": issue_doc("0002", status="open"),
        "0003-ancient.md": issue_doc("0003", status="dropped", ac="none"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr


@pytest.mark.parametrize("status", ["todo", "draft", "in-review", "backlog"])
def test_every_live_status_owes_acceptance_criteria(
    tmp_path: Path, pwsh_exe: str, skill: Path, status: str
) -> None:
    # The default checklistStatuses scope is the whole live set, so a newly
    # canonical live status without a written criterion fails closed.
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-bare.md": issue_doc("0002", status=status, ac="heading"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "needs at least one written checklist item" in out.stdout, out.stdout


@pytest.mark.parametrize("status", ["done", "not-planned", "duplicate", "dropped"])
def test_settled_statuses_are_exempt_from_acceptance_criteria(
    tmp_path: Path, pwsh_exe: str, skill: Path, status: str
) -> None:
    # Closed work is never backfilled: a settled record with no Acceptance
    # Criteria section passes (the theme is settled to match its completion).
    files = {
        "0001-waves.md": issue_doc("0001", status="not-planned", type="theme", theme=None),
        "0002-done.md": issue_doc("0002", status=status, ac="none"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr


def test_closed_without_completing_leaves_the_denominator(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # done + not-planned + duplicate: countable = 1, done = 1 -> the theme is
    # 100% and must carry a settled status. A `todo` theme at that completion
    # fails; a `not-planned` theme passes. Only `dropped` was excluded before
    # the contract change, so this pins the widened exclusion set.
    theme = issue_doc("0001", status="todo", type="theme", theme=None)
    children = {
        "0002-a.md": issue_doc("0002", status="done", ac="none"),
        "0003-b.md": issue_doc("0003", status="not-planned", ac="none"),
        "0004-c.md": issue_doc("0004", status="duplicate", ac="none"),
    }
    repo = make_repo(tmp_path, {"0001-waves.md": theme, **children})
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "theme is 100% complete" in out.stdout, out.stdout
    assert "set a settled status" in out.stdout, out.stdout

    settled_theme = issue_doc("0001", status="not-planned", type="theme", theme=None)
    repo2 = make_repo(tmp_path / "b", {"0001-waves.md": settled_theme, **children})
    out2 = run_gate(pwsh_exe, skill, repo2)
    assert out2.returncode == 0, out2.stdout + out2.stderr


# ---------------------------------------------------------------------------
# 3. Shared-contract fields: milestone, development, relationships
# ---------------------------------------------------------------------------

def test_contract_fields_are_accepted(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-linked.md": issue_doc(
            "0002",
            status="todo",
            extra=(
                "milestone: v3.0",
                "development: https://github.com/arisng/github-copilot-fc/pull/12, arisng/github-copilot-fc#34",
                "relationships: relates-to:0003, blocked-by:0004, duplicates:0005",
            ),
        ),
        "0003-peer.md": issue_doc("0003", status="todo"),
        "0004-blocker.md": issue_doc("0004", status="todo"),
        "0005-orig.md": issue_doc("0005", status="todo"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr


@pytest.mark.parametrize(
    ("extra", "needle"),
    [
        (("development: not-a-ref",), "development 'not-a-ref' is not a URL"),
        (("relationships: part-of:0003",), "unknown relation 'part-of'"),
        (("relationships: blocked-by:9999",), "relationships 'blocked-by:9999' does not exist"),
        (("relationships: blocked-by:0002",), "points at itself"),
        (("relationships: blocked-by:3",), "target '3' is not a 4-digit issue id"),
    ],
)
def test_contract_field_shapes_are_gated(
    tmp_path: Path, pwsh_exe: str, skill: Path, extra: tuple[str, ...], needle: str
) -> None:
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-bad.md": issue_doc("0002", status="todo", extra=extra),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout


# ---------------------------------------------------------------------------
# 4. Parent/child type equality: a child may not repeat its parent's type
# ---------------------------------------------------------------------------

PARENT_TYPE_ERROR = "a child issue must not repeat its parent's type"


def test_child_repeating_its_parents_type_fails(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # task under task: the rule is type-agnostic, so the default taxonomy's
    # own types are covered without any manifest override.
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-task.md": issue_doc("0002", status="todo", type="task"),
        "0003-subtask.md": issue_doc("0003", status="todo", type="task", parent="0002"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "0003-subtask.md" in out.stdout, out.stdout
    assert PARENT_TYPE_ERROR in out.stdout, out.stdout
    assert "'task'" in out.stdout, out.stdout


def test_epic_under_epic_fails(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # epic is an extension type, so the fixture opts in via issueTypes (which
    # must still carry theme - a theme is an issue, references/ADR-0001).
    manifest = {**MANIFEST, "issueTypes": ["task", "bug", "feature", "theme", "epic"]}
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-epic.md": issue_doc("0002", status="todo", type="epic"),
        "0003-nested.md": issue_doc("0003", status="todo", type="epic", parent="0002"),
    }
    repo = make_repo(tmp_path, files, manifest=manifest)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    assert PARENT_TYPE_ERROR in out.stdout, out.stdout


def test_different_types_pass(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # bug under task: a different-type pair is fine (this is also why epic
    # under task stays legal, test_tracker_matrix).
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-task.md": issue_doc("0002", status="todo", type="task"),
        "0003-bug.md": issue_doc("0003", status="todo", type="bug", parent="0002"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr


def test_deep_chain_reports_every_adjacent_conflict(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The walk checks every adjacent pair in the chain and keeps going after a
    # conflict: 0004 -> 0003 -> 0002 is feature under feature under feature, so
    # one record's walk prints two lines. Only adjacent pairs are gated - a
    # grandchild that repeats a grandparent's type with a different type in
    # between is legal (that is also why epic under task stays legal).
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-feature.md": issue_doc("0002", status="todo", type="feature"),
        "0003-feature.md": issue_doc("0003", status="todo", type="feature", parent="0002"),
        "0004-feature.md": issue_doc("0004", status="todo", type="feature", parent="0003"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 1, out.stdout + out.stderr
    lines = [ln for ln in out.stdout.splitlines() if "0004-feature.md" in ln and PARENT_TYPE_ERROR in ln]
    assert len(lines) == 2, out.stdout


def test_non_adjacent_type_repeat_is_allowed(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # feature grandparent, bug parent, feature grandchild: no adjacent pair repeats.
    files = {
        "0001-waves.md": issue_doc("0001", status="todo", type="theme", theme=None),
        "0002-feature.md": issue_doc("0002", status="todo", type="feature"),
        "0003-bug.md": issue_doc("0003", status="todo", type="bug", parent="0002"),
        "0004-feature.md": issue_doc("0004", status="todo", type="feature", parent="0003"),
    }
    repo = make_repo(tmp_path, files)
    out = run_gate(pwsh_exe, skill, repo)
    assert out.returncode == 0, out.stdout + out.stderr
