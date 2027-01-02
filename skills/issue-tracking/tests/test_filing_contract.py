"""The shared filing contract (references/filing-contract.md).

Repo-agnostic rule: every new issue carries a native parent issue (--parent)
and the repository's single active milestone (--milestone). The manifest key
activeMilestone declares that milestone (a literal name or a date-token
template); issue-filing-guard.ps1 enforces the contract as a preToolUse hook;
wire-filing-guard.ps1 manages the wired copy and its hooks.json registration so
a repo bootstrapped before the contract - or refreshed by `npx skills update` -
sees STALE until -Apply.

Origin: consumer feedback (2026-12-25) after a repo filed an issue with no
native parent and the wrong milestone; extracted here so every consumer gets
the same rule and guard on first setup and after a skill update.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_DIR / "scripts"
HOOK_COMMAND = "pwsh -NoProfile -File .github/hooks/issue-filing-guard.ps1"

GITHUB_MANIFEST = {
    "schemaVersion": 2,
    "tracker": "github",
    "treeSource": "github",
    "treeFile": ".issues/tree.md",
    "repo": "acme/widgets",
    "activeMilestone": "Milestone {yyMM}",
}
DEC_2026 = "2026-12-25"
JAN_2027 = "2027-01-05"


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


@pytest.fixture()
def repo(tmp_path: Path) -> Path:
    repo = tmp_path / "repo"
    repo.mkdir()
    return repo


def run_script(
    pwsh: str,
    name: str,
    args: list[str] | tuple[str, ...],
    cwd: Path,
    env_extra: dict[str, str] | None = None,
) -> subprocess.CompletedProcess:
    env = None
    if env_extra is not None:
        env = dict(os.environ)
        for key, value in env_extra.items():
            if value is None:
                env.pop(key, None)
            else:
                env[key] = value
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / name), *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
        env=env,
    )


def write_manifest(repo: Path, manifest: dict | None = GITHUB_MANIFEST) -> None:
    (repo / ".issues").mkdir(exist_ok=True)
    (repo / ".issues" / "issue-tracker.json").write_text(
        json.dumps(manifest if manifest is not None else {}, indent=2), encoding="utf-8"
    )


def run_guard(
    pwsh: str,
    repo: Path,
    command: str | None = None,
    args: tuple[str, ...] = (),
    env_extra: dict[str, str | None] | None = None,
):
    payload = (
        json.dumps({"toolName": "powershell", "toolArgs": {"command": command}})
        if command is not None
        else None
    )
    return run_guard_payload(pwsh, repo, payload, args, env_extra)


def run_guard_payload(
    pwsh: str,
    repo: Path,
    payload_text: str | None,
    args: tuple[str, ...] = (),
    env_extra: dict[str, str | None] | None = None,
):
    env = dict(os.environ)
    # The guard reads the parent's native type and the repo's milestones with gh
    # unless the seams are defined; default both so every test is hermetic.
    env["ISSUE_TRACKING_PARENT_TYPE_MAP"] = ""
    env["ISSUE_TRACKING_EXISTING_MILESTONES"] = "Milestone 2612,Milestone 2701"
    for key, value in (env_extra or {}).items():
        if value is None:
            env.pop(key, None)
        else:
            env[key] = value
    proc = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / "issue-filing-guard.ps1"), *args],
        cwd=str(repo),
        input=payload_text if payload_text is not None else "",
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
        env=env,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    text = proc.stdout.strip()
    return json.loads(text) if text else None


def normalized(text: str) -> str:
    return text.replace("\r\n", "\n")


# --- the guard ----------------------------------------------------------------


def test_denies_create_missing_both_contract_fields(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe, repo, 'gh issue create --title "x" --type Task', ("-AsOf", DEC_2026)
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "a native parent issue (--parent <number>)" in reason
    assert 'the active milestone (--milestone "Milestone 2612")' in reason
    assert "filing-contract.md" in reason
    assert "gh issue edit <n> --parent <n>" in reason


def test_denies_non_active_milestone(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --parent 1322 --milestone "Lifeline App"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    assert (
        'the active milestone (--milestone "Milestone 2612", not "Lifeline App")'
        in verdict["permissionDecisionReason"]
    )


def test_denies_missing_parent_only(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --milestone "Milestone 2612"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is not None and "a native parent issue" in verdict["permissionDecisionReason"]
    assert "the active milestone" not in verdict["permissionDecisionReason"]


def test_allows_root_theme_without_parent(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --type Theme --milestone "Milestone 2612"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is None


def test_allows_root_theme_declared_with_equals_and_any_case(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --type=theme --milestone "Milestone 2612"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is None


def test_root_theme_still_requires_the_active_milestone(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --type Theme --milestone "Lifeline App"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert 'the active milestone (--milestone "Milestone 2612", not "Lifeline App")' in reason
    assert "a native parent issue" not in reason


def test_denies_parentless_issue_whose_type_is_not_theme(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --type Task --milestone "Milestone 2612"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is not None
    assert "a native parent issue (--parent <number>)" in verdict["permissionDecisionReason"]


@pytest.mark.parametrize(
    "command",
    [
        'gh issue create --title "x" --type Task --parent 1322 --milestone "Milestone 2612"',
        'gh issue create --title "x" --parent=1322 --milestone="Milestone 2612"',
        'gh issue create --title "x" -m "Milestone 2612" --parent 1322',
        'gh issue create --title "x" -m="Milestone 2612" --parent 1322',
        '& gh issue create --title "x" --parent 1322 --milestone "Milestone 2612"',
    ],
    ids=["flags", "equals", "short-m", "short-m-equals", "call-operator"],
)
def test_allows_contract_satisfying_create(pwsh_exe: str, repo: Path, command: str):
    write_manifest(repo)
    assert run_guard(pwsh_exe, repo, command, ("-AsOf", DEC_2026)) is None


def test_treats_flag_followed_by_flag_as_missing_value(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --parent --milestone "Milestone 2612"',
        ("-AsOf", DEC_2026),
    )
    assert verdict is not None and "a native parent issue" in verdict["permissionDecisionReason"]


def test_active_milestone_pattern_rolls_with_the_filing_date(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    assert (
        run_guard(
            pwsh_exe,
            repo,
            'gh issue create --title "x" --parent 1 --milestone "Milestone 2701"',
            ("-AsOf", JAN_2027),
        )
        is None
    )
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --parent 1 --milestone "Milestone 2612"',
        ("-AsOf", JAN_2027),
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    assert 'the active milestone (--milestone "Milestone 2701", not "Milestone 2612")' in (
        verdict["permissionDecisionReason"]
    )


def test_asof_env_var_pins_the_filing_date(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    assert (
        run_guard(
            pwsh_exe,
            repo,
            'gh issue create --title "x" --parent 1 --milestone "Milestone 2701"',
            env_extra={"ISSUE_TRACKING_ASOF": JAN_2027},
        )
        is None
    )


def test_literal_active_milestone_is_compared_verbatim(pwsh_exe: str, repo: Path):
    write_manifest(repo, {**GITHUB_MANIFEST, "activeMilestone": "Release 5"})
    env = {"ISSUE_TRACKING_EXISTING_MILESTONES": "Milestone 2612,Release 5"}
    assert (
        run_guard(
            pwsh_exe,
            repo,
            'gh issue create --title "x" --parent 1 --milestone "Release 5"',
            env_extra=env,
        )
        is None
    )
    verdict = run_guard(
        pwsh_exe,
        repo,
        'gh issue create --title "x" --parent 1 --milestone "Milestone 2612"',
        env_extra=env,
    )
    assert verdict is not None and '"Release 5"' in verdict["permissionDecisionReason"]


def test_without_active_milestone_still_requires_a_milestone(pwsh_exe: str, repo: Path):
    manifest = {k: v for k, v in GITHUB_MANIFEST.items() if k != "activeMilestone"}
    write_manifest(repo, manifest)
    verdict = run_guard(pwsh_exe, repo, 'gh issue create --title "x" --parent 1')
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    assert "a milestone (--milestone <name>)" in verdict["permissionDecisionReason"]
    assert (
        run_guard(
            pwsh_exe, repo, 'gh issue create --title "x" --parent 1 --milestone "Anything"'
        )
        is None
    )


def test_guard_is_inert_outside_the_github_tracker(pwsh_exe: str, repo: Path):
    # No manifest at all.
    assert run_guard(pwsh_exe, repo, 'gh issue create --title "x"', ("-AsOf", DEC_2026)) is None

    write_manifest(repo, {"schemaVersion": 2, "tracker": "local-markdown"})
    assert run_guard(pwsh_exe, repo, 'gh issue create --title "x"', ("-AsOf", DEC_2026)) is None

    write_manifest(
        repo, {"schemaVersion": 2, "tracker": "azure-devops", "org": "o", "project": "p"}
    )
    assert run_guard(pwsh_exe, repo, 'gh issue create --title "x"', ("-AsOf", DEC_2026)) is None


def test_guard_fails_open_on_unreadable_manifest(pwsh_exe: str, repo: Path):
    (repo / ".issues").mkdir()
    (repo / ".issues" / "issue-tracker.json").write_text("{not json", encoding="utf-8")
    assert run_guard(pwsh_exe, repo, 'gh issue create --title "x"', ("-AsOf", DEC_2026)) is None


# --- the parent/child type rule -------------------------------------------------

TASK_UNDER_TASK = (
    'gh issue create --title "[Task] follow-up" --type Task --parent 1386 '
    '--milestone "Milestone 2612"'
)


@pytest.mark.parametrize("command", ["gh issue create --help", "gh issue create -h"])
def test_allows_create_help(pwsh_exe: str, repo: Path, command: str):
    write_manifest(repo)
    assert run_guard(pwsh_exe, repo, command, ("-AsOf", DEC_2026)) is None


@pytest.mark.parametrize(
    "command",
    [
        TASK_UNDER_TASK,
        'gh issue create --title "[Task] follow-up" --type=Task --parent=1386 '
        '--milestone="Milestone 2612"',
    ],
    ids=["flags", "equals"],
)
def test_denies_child_type_repeating_parent_type(pwsh_exe: str, repo: Path, command: str):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        command,
        ("-AsOf", DEC_2026),
        env_extra={"ISSUE_TRACKING_PARENT_TYPE_MAP": "1386=Task,1577=Feature"},
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "differs from its parent's" in reason
    assert "#1386" in reason


def test_allows_child_type_differing_from_parent_type(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    assert (
        run_guard(
            pwsh_exe,
            repo,
            'gh issue create --title "[Feature] x" --type Feature --parent 1386 '
            '--milestone "Milestone 2612"',
            ("-AsOf", DEC_2026),
            env_extra={"ISSUE_TRACKING_PARENT_TYPE_MAP": "1386=Task"},
        )
        is None
    )


def test_allows_when_parent_type_is_unknown(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    # The map seam is defined but names no type for the parent.
    assert run_guard(pwsh_exe, repo, TASK_UNDER_TASK, ("-AsOf", DEC_2026)) is None


def test_allows_when_parent_type_lookup_is_unavailable(pwsh_exe: str, repo: Path):
    # No manifest repo and no map seam: the guard cannot look the parent up.
    write_manifest(repo, {k: v for k, v in GITHUB_MANIFEST.items() if k != "repo"})
    assert (
        run_guard(
            pwsh_exe,
            repo,
            TASK_UNDER_TASK,
            ("-AsOf", DEC_2026),
            env_extra={"ISSUE_TRACKING_PARENT_TYPE_MAP": None},
        )
        is None
    )


# --- the active milestone must exist on GitHub ----------------------------------

CREATE_JAN_2701 = 'gh issue create --title "[Task] x" --parent 1 --milestone "Milestone 2701"'


def test_denies_when_the_active_milestone_does_not_exist_yet(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    verdict = run_guard(
        pwsh_exe,
        repo,
        CREATE_JAN_2701,
        ("-AsOf", JAN_2027),
        env_extra={"ISSUE_TRACKING_EXISTING_MILESTONES": "Milestone 2612"},
    )
    assert verdict is not None and verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "has no such milestone yet" in reason
    assert "ensure-active-milestone.ps1" in reason


def test_allows_when_the_active_milestone_exists(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    assert (
        run_guard(
            pwsh_exe,
            repo,
            CREATE_JAN_2701,
            ("-AsOf", JAN_2027),
            env_extra={"ISSUE_TRACKING_EXISTING_MILESTONES": "Milestone 2612,Milestone 2701"},
        )
        is None
    )


def test_allows_when_the_milestone_lookup_is_unavailable(pwsh_exe: str, repo: Path):
    write_manifest(repo, {k: v for k, v in GITHUB_MANIFEST.items() if k != "repo"})
    assert (
        run_guard(
            pwsh_exe,
            repo,
            CREATE_JAN_2701,
            ("-AsOf", JAN_2027),
            env_extra={"ISSUE_TRACKING_EXISTING_MILESTONES": None},
        )
        is None
    )


@pytest.mark.parametrize(
    "command",
    [
        'gh issue edit 1533 --parent 1322 --milestone "Milestone 2612"',
        'gh issue edit 1533 --milestone "Milestone 2612"',
        "gh issue edit 1533 --remove-parent",
        'gh issue list --milestone "Milestone 2612"',
        "gh issue edit 1 --label P2 # gh issue create --title x",
    ],
    ids=["backfill", "edit-milestone", "remove-parent", "read-only", "comment"],
)
def test_allows_non_create_commands(pwsh_exe: str, repo: Path, command: str):
    write_manifest(repo)
    assert run_guard(pwsh_exe, repo, command, ("-AsOf", DEC_2026)) is None


def test_allows_here_string_body_and_quoted_title(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    here_string = (
        "$body = @'\ngh issue create --title x\n'@\n"
        'gh issue edit 1 --milestone "Milestone 2612"'
    )
    assert run_guard(pwsh_exe, repo, here_string, ("-AsOf", DEC_2026)) is None
    quoted = 'gh issue create --title "gh issue create --title x" --parent 1 --milestone "Milestone 2612"'
    assert run_guard(pwsh_exe, repo, quoted, ("-AsOf", DEC_2026)) is None


def test_denies_in_tool_calls_envelope(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    payload = {
        "toolCalls": [
            {"name": "powershell", "args": {"command": 'gh issue create --title "x"'}}
        ]
    }
    verdict = run_guard_payload(pwsh_exe, repo, json.dumps(payload), ("-AsOf", DEC_2026))
    assert verdict is not None and verdict["permissionDecision"] == "deny"


@pytest.mark.parametrize(
    "raw",
    ["", "not json", '{"toolName":"powershell"}', '{"toolName":"powershell","toolArgs":{"command":null}}'],
    ids=["empty", "not-json", "no-toolargs", "null-command"],
)
def test_guard_fails_open_on_malformed_payload(pwsh_exe: str, repo: Path, raw: str):
    write_manifest(repo)
    assert run_guard_payload(pwsh_exe, repo, raw, ("-AsOf", DEC_2026)) is None


def test_allows_non_powershell_tool(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    payload = {
        "toolName": "create",
        "toolArgs": {"file_text": 'gh issue create --title "x"'},
    }
    assert run_guard_payload(pwsh_exe, repo, json.dumps(payload), ("-AsOf", DEC_2026)) is None


# --- the wiring ---------------------------------------------------------------


def test_wire_apply_installs_guard_and_registration_idempotently(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    for _ in range(2):
        res = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
        assert res.returncode == 0, res.stdout + res.stderr

    hook = repo / ".github/hooks/issue-filing-guard.ps1"
    source = (SCRIPTS / "issue-filing-guard.ps1").read_text(encoding="utf-8")
    assert normalized(hook.read_text(encoding="utf-8")) == normalized(source)

    doc = json.loads((repo / ".github/hooks/hooks.json").read_text(encoding="utf-8"))
    ours = [
        entry
        for entry in doc["hooks"]["preToolUse"]
        if entry.get("powershell", "").endswith("issue-filing-guard.ps1")
    ]
    assert ours == [
        {
            "type": "command",
            "powershell": HOOK_COMMAND,
            "matcher": "^powershell$",
            "timeoutSec": 30,
        }
    ]

    check = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert check.returncode == 0, check.stdout + check.stderr
    assert "wire-filing-guard: OK" in check.stdout


def test_wire_apply_preserves_existing_hooks_and_registrations(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    hooks_dir = repo / ".github/hooks"
    hooks_dir.mkdir(parents=True)
    existing = {
        "version": 1,
        "hooks": {
            "preToolUse": [
                {
                    "type": "command",
                    "powershell": "pwsh -NoProfile -File .github/hooks/other.ps1",
                    "matcher": "^powershell$",
                    "timeoutSec": 30,
                }
            ],
            "agentStop": [
                {
                    "type": "command",
                    "powershell": "pwsh -NoProfile -File .github/hooks/stop.ps1",
                    "timeoutSec": 60,
                }
            ],
        },
    }
    (hooks_dir / "hooks.json").write_text(json.dumps(existing, indent=2), encoding="utf-8")

    res = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert res.returncode == 0, res.stdout + res.stderr
    doc = json.loads((hooks_dir / "hooks.json").read_text(encoding="utf-8"))
    assert [entry["powershell"] for entry in doc["hooks"]["preToolUse"]] == [
        "pwsh -NoProfile -File .github/hooks/other.ps1",
        HOOK_COMMAND,
    ]
    assert doc["hooks"]["agentStop"][0]["powershell"].endswith("stop.ps1")


def test_wire_check_reports_missing_then_stale_then_refreshes(pwsh_exe: str, repo: Path):
    write_manifest(repo)

    check = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert check.returncode == 1, check.stdout + check.stderr
    assert "MISSING" in check.stdout

    applied = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr

    hook = repo / ".github/hooks/issue-filing-guard.ps1"
    hook.write_text(hook.read_text(encoding="utf-8") + "\n# edited locally\n", encoding="utf-8")
    stale = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert stale.returncode == 1, stale.stdout + stale.stderr
    assert "STALE" in stale.stdout

    refreshed = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert refreshed.returncode == 0, refreshed.stdout + refreshed.stderr
    ok = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert ok.returncode == 0, ok.stdout + ok.stderr


def test_wire_check_flags_stale_registration_and_apply_rewrites_it(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    applied = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert applied.returncode == 0, applied.stdout + applied.stderr

    hooks_json = repo / ".github/hooks/hooks.json"
    doc = json.loads(hooks_json.read_text(encoding="utf-8"))
    doc["hooks"]["preToolUse"][0]["timeoutSec"] = 99
    hooks_json.write_text(json.dumps(doc, indent=2), encoding="utf-8")

    stale = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert stale.returncode == 1, stale.stdout + stale.stderr
    assert "STALE registration" in stale.stdout

    rewritten = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert rewritten.returncode == 0, rewritten.stdout + rewritten.stderr
    doc = json.loads(hooks_json.read_text(encoding="utf-8"))
    assert doc["hooks"]["preToolUse"][0]["timeoutSec"] == 30


def test_wire_skips_non_github_tracker(pwsh_exe: str, repo: Path):
    write_manifest(repo, {"schemaVersion": 2, "tracker": "local-markdown"})
    res = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "SKIP" in res.stdout
    assert not (repo / ".github/hooks/issue-filing-guard.ps1").exists()


def test_wire_refuses_missing_manifest(pwsh_exe: str, repo: Path):
    res = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply"], repo)
    assert res.returncode == 2, res.stdout + res.stderr
    assert "manifest missing" in res.stdout


def test_wire_requires_exactly_one_mode(pwsh_exe: str, repo: Path):
    write_manifest(repo)
    both = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Apply", "-Check"], repo)
    assert both.returncode == 2
    neither = run_script(pwsh_exe, "wire-filing-guard.ps1", [], repo)
    assert neither.returncode == 2


# --- the manifest writer (-ActiveMilestone) ----------------------------------


def test_init_apply_writes_active_milestone_and_wires_the_filing_guard(
    pwsh_exe: str, repo: Path
):
    res = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        [
            "-Apply",
            "-Tracker",
            "github",
            "-Repo",
            "owner/name",
            "-ActiveMilestone",
            "Milestone {yyMM}",
            "-DryRun",
        ],
        repo,
    )
    assert res.returncode == 0, res.stdout + res.stderr
    manifest = json.loads((repo / ".issues/issue-tracker.json").read_text(encoding="utf-8"))
    assert manifest["activeMilestone"] == "Milestone {yyMM}"

    check = run_script(pwsh_exe, "wire-filing-guard.ps1", ["-Check"], repo)
    assert check.returncode == 0, check.stdout + check.stderr
    assert "wire-filing-guard: OK" in check.stdout


def test_init_force_rewrite_carries_active_milestone_over(pwsh_exe: str, repo: Path):
    base = ["-Apply", "-Tracker", "github", "-Repo", "owner/name", "-DryRun"]
    first = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        [*base, "-ActiveMilestone", "Milestone {yyMM}"],
        repo,
    )
    assert first.returncode == 0, first.stdout + first.stderr

    second = run_script(pwsh_exe, "issue-tracker-init.ps1", [*base, "-Force"], repo)
    assert second.returncode == 0, second.stdout + second.stderr
    manifest = json.loads((repo / ".issues/issue-tracker.json").read_text(encoding="utf-8"))
    assert manifest["activeMilestone"] == "Milestone {yyMM}"


def test_init_rejects_unknown_active_milestone_token(pwsh_exe: str, repo: Path):
    res = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        [
            "-Apply",
            "-Tracker",
            "github",
            "-Repo",
            "owner/name",
            "-ActiveMilestone",
            "Milestone {qq}",
            "-DryRun",
        ],
        repo,
    )
    assert res.returncode == 1, res.stdout + res.stderr
    assert "activeMilestone token '{qq}'" in res.stdout
    assert not (repo / ".issues/issue-tracker.json").exists()


def test_init_rejects_active_milestone_outside_github(pwsh_exe: str, repo: Path):
    res = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        ["-Apply", "-Tracker", "local-markdown", "-ActiveMilestone", "Release 5"],
        repo,
    )
    assert res.returncode == 1, res.stdout + res.stderr
    assert "-ActiveMilestone only applies to tracker github" in res.stdout
    assert not (repo / ".issues/issue-tracker.json").exists()


# --- ensure-active-milestone.ps1 ------------------------------------------------

STUB_GH = """\
Add-Content -LiteralPath $env:STUB_GH_LOG -Value ($args -join ' ')
if (($args -join ' ') -match '\\?state=') {
    foreach ($t in ($env:STUB_GH_MILESTONES -split ';')) { if ($t) { $t } }
    exit 0
}
'42'
exit 0
"""


def run_ensure(
    pwsh: str, repo: Path, tmp_path: Path, args: list[str], milestones: str
):
    stub = tmp_path / "stub-gh.ps1"
    stub.write_text(STUB_GH, encoding="utf-8")
    log = tmp_path / "gh.log"
    proc = run_script(
        pwsh,
        "ensure-active-milestone.ps1",
        ["-GhCmd", str(stub), *args],
        repo,
        env_extra={"STUB_GH_LOG": str(log), "STUB_GH_MILESTONES": milestones},
    )
    logged = log.read_text(encoding="utf-8") if log.exists() else ""
    return proc, logged


def test_ensure_active_milestone_creates_the_rolled_milestone(
    pwsh_exe: str, repo: Path, tmp_path: Path
):
    write_manifest(repo)
    proc, logged = run_ensure(pwsh_exe, repo, tmp_path, ["-AsOf", JAN_2027], "Milestone 2612")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert 'CREATED "Milestone 2701"' in proc.stdout
    assert "repos/acme/widgets/milestones?state=all" in logged
    assert "title=Milestone 2701" in logged


def test_ensure_active_milestone_is_idempotent(pwsh_exe: str, repo: Path, tmp_path: Path):
    write_manifest(repo)
    proc, logged = run_ensure(
        pwsh_exe, repo, tmp_path, ["-AsOf", JAN_2027], "Milestone 2612;Milestone 2701"
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert 'OK "Milestone 2701" already exists' in proc.stdout
    assert "title=" not in logged
    assert len(logged.strip().splitlines()) == 1


def test_ensure_active_milestone_check_reports_missing_without_creating(
    pwsh_exe: str, repo: Path, tmp_path: Path
):
    write_manifest(repo)
    proc, logged = run_ensure(
        pwsh_exe, repo, tmp_path, ["-Check", "-AsOf", JAN_2027], "Milestone 2612"
    )
    assert proc.returncode == 1, proc.stdout + proc.stderr
    assert 'MISSING "Milestone 2701"' in proc.stdout
    assert "title=" not in logged


def test_ensure_active_milestone_skips_non_github_tracker(
    pwsh_exe: str, repo: Path, tmp_path: Path
):
    write_manifest(repo, {"schemaVersion": 2, "tracker": "local-markdown"})
    proc, logged = run_ensure(pwsh_exe, repo, tmp_path, ["-AsOf", JAN_2027], "Milestone 2612")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "SKIP" in proc.stdout
    assert logged == ""
