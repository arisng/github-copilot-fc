"""Issue-body format guard tests.

Upstreamed from dprocess-dotnet-starter-kit (.github/hooks/issue-body-format-guard.ps1
and its Pester suite). An issue body authored as multi-line markdown collapses
onto one line when a PowerShell native command round-trip passes a line array
(`string[]`) where a string is expected: `$OFS` (a space) joins the lines.
issue-body-format-guard.ps1 refuses the coercion and any collapsed body on
`gh issue create|edit`; wire-body-format-guard.ps1 manages the wired copy and
its hooks.json registration.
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
HOOK_COMMAND = "pwsh -NoProfile -File .github/hooks/issue-body-format-guard.ps1"

GITHUB_MANIFEST = {
    "schemaVersion": 2,
    "tracker": "github",
    "treeSource": "github",
    "repo": "acme/widgets",
}

COLLAPSED_BODY = (
    "## Task subtype  follow-up - this re-skins the prototype  ## Goal  The two new flows "
    "live in the workspace  ## Scope and approach  1. Register the flows in the manifest. "
    "- [x] The manifest registers both flows and the variant sweep passes."
)

FORMATTED_BODY = (
    "## Task subtype\n\nfollow-up.\n\n## Goal\n\nThe two new flows live in the workspace.\n\n"
    "## Acceptance criteria\n\n- [x] The manifest registers both flows.\n"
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
        timeout=120,
    )


def run_guard(
    pwsh: str,
    repo: Path,
    payload_text: str,
    env_extra: dict[str, str] | None = None,
):
    env = None
    if env_extra:
        env = dict(os.environ)
        env.update(env_extra)
    proc = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCRIPTS / "issue-body-format-guard.ps1")],
        cwd=str(repo),
        input=payload_text,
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


def payload_for(command: str, cwd: Path, envelope: bool = False) -> str:
    args = {"command": command}
    if envelope:
        return json.dumps({"cwd": str(cwd), "toolCalls": [{"name": "powershell", "args": args}]})
    return json.dumps({"cwd": str(cwd), "toolName": "powershell", "toolArgs": args})


def test_denies_array_coercion_to_write_all_text(pwsh_exe: str, repo: Path) -> None:
    command = (
        "$body = gh issue view 1583 --repo owner/repo --json body --jq .body\n"
        "$body = $body.Replace('with 4 pages', 'with 3 pages')\n"
        "$body = $body.Replace('- [ ]', '- [x]')\n"
        '[System.IO.File]::WriteAllText("$env:TEMP\\issue-1583-body.md", $body)\n'
        'gh issue edit 1583 --repo owner/repo --body-file "$env:TEMP\\issue-1583-body.md"'
    )
    verdict = run_guard(pwsh_exe, repo, payload_for(command, repo))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    assert "WriteAllText" in verdict["permissionDecisionReason"]
    assert "-join" in verdict["permissionDecisionReason"]


def test_denies_inline_body_from_native_command_variable(pwsh_exe: str, repo: Path) -> None:
    command = (
        "$body = gh issue view 1583 --json body --jq .body\n"
        'gh issue edit 1583 --body "$body"'
    )
    verdict = run_guard(pwsh_exe, repo, payload_for(command, repo))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    assert "-join" in verdict["permissionDecisionReason"]


def test_allows_round_trip_when_body_is_joined_first(pwsh_exe: str, repo: Path) -> None:
    command = (
        "$body = gh issue view 1583 --repo owner/repo --json body --jq .body\n"
        '$text = ($body -join "`n")\n'
        '[System.IO.File]::WriteAllText("$env:TEMP\\issue-body-guard-scratch.md", $text)\n'
        'gh issue edit 1583 --repo owner/repo --body-file "$env:TEMP\\issue-body-guard-scratch.md"'
    )
    assert run_guard(pwsh_exe, repo, payload_for(command, repo)) is None


def test_denies_collapsed_body_file(pwsh_exe: str, repo: Path, tmp_path: Path) -> None:
    collapsed = tmp_path / "collapsed-body.md"
    collapsed.write_text(COLLAPSED_BODY, encoding="utf-8")
    command = f"gh issue edit 1583 --body-file '{collapsed}'"
    verdict = run_guard(pwsh_exe, repo, payload_for(command, repo))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    assert "collapsed onto one line" in verdict["permissionDecisionReason"]


def test_resolves_env_temp_in_body_file_path(
    pwsh_exe: str, repo: Path, tmp_path: Path
) -> None:
    scratch = tmp_path / "scratch"
    scratch.mkdir()
    (scratch / "collapsed-body.md").write_text(COLLAPSED_BODY, encoding="utf-8")
    command = 'gh issue edit 1583 --body-file "$env:TEMP/collapsed-body.md"'
    verdict = run_guard(
        pwsh_exe, repo, payload_for(command, repo), env_extra={"TEMP": str(scratch)}
    )
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"


def test_denies_inline_body_with_headings_on_one_line(pwsh_exe: str, repo: Path) -> None:
    command = (
        'gh issue edit 1583 --body "## Task subtype  follow-up  ## Goal  '
        'the flows live in the workspace"'
    )
    verdict = run_guard(pwsh_exe, repo, payload_for(command, repo))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"


def test_denies_collapsed_body_in_toolcalls_envelope(
    pwsh_exe: str, repo: Path, tmp_path: Path
) -> None:
    collapsed = tmp_path / "collapsed-body.md"
    collapsed.write_text(COLLAPSED_BODY, encoding="utf-8")
    command = f"gh issue create --title 'x' --body-file '{collapsed}'"
    verdict = run_guard(pwsh_exe, repo, payload_for(command, repo, envelope=True))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"


def test_allows_formatted_body_file(pwsh_exe: str, repo: Path, tmp_path: Path) -> None:
    formatted = tmp_path / "formatted-body.md"
    formatted.write_text(FORMATTED_BODY, encoding="utf-8")
    command = f"gh issue edit 1583 --body-file '{formatted}'"
    assert run_guard(pwsh_exe, repo, payload_for(command, repo)) is None


def test_allows_multiline_here_string_body(pwsh_exe: str, repo: Path) -> None:
    command = (
        "gh issue create --title 'x' --body @\"\n"
        "## Goal\n\n"
        "The flows live in the workspace.\n"
        '"@'
    )
    assert run_guard(pwsh_exe, repo, payload_for(command, repo)) is None


@pytest.mark.parametrize(
    "command",
    [
        "gh issue view 1583 --json body --jq .body",
        "gh issue edit 1583 --body-file does-not-exist-in-this-directory.md",
        'gh issue edit 1583 --add-label "area:ui"',
        "git status --short",
    ],
)
def test_allows_read_only_and_unrelated_commands(
    pwsh_exe: str, repo: Path, command: str
) -> None:
    assert run_guard(pwsh_exe, repo, payload_for(command, repo)) is None


def test_malformed_payload_exits_zero_with_no_output(pwsh_exe: str, repo: Path) -> None:
    assert run_guard(pwsh_exe, repo, "{ not json") is None


def normalized(text: str) -> str:
    return text.replace("\r\n", "\n")


def test_wire_apply_then_check_is_idempotent(pwsh_exe: str, repo: Path) -> None:
    missing = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Check"], repo)
    assert missing.returncode == 1 and "MISSING" in missing.stdout

    first = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Apply"], repo)
    assert first.returncode == 0, first.stdout + first.stderr
    assert "wire-body-format-guard: INSTALLED" in first.stdout

    hook = repo / ".github/hooks/issue-body-format-guard.ps1"
    source = (SCRIPTS / "issue-body-format-guard.ps1").read_text(encoding="utf-8")
    assert normalized(hook.read_text(encoding="utf-8")) == normalized(source)

    doc = json.loads((repo / ".github/hooks/hooks.json").read_text(encoding="utf-8"))
    ours = [
        entry
        for entry in doc["hooks"]["preToolUse"]
        if entry.get("powershell", "").endswith("issue-body-format-guard.ps1")
    ]
    assert ours == [
        {
            "type": "command",
            "powershell": HOOK_COMMAND,
            "matcher": "^powershell$",
            "timeoutSec": 30,
        }
    ]

    check = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Check"], repo)
    assert check.returncode == 0, check.stdout + check.stderr
    assert "wire-body-format-guard: OK" in check.stdout

    second = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Apply"], repo)
    assert second.returncode == 0, second.stdout + second.stderr
    assert "INSTALLED" not in second.stdout
    assert "wire-body-format-guard: OK" in second.stdout

    hooks_after = json.loads((repo / ".github/hooks/hooks.json").read_text(encoding="utf-8"))
    assert hooks_after == doc


def test_wire_skips_non_github_tracker(pwsh_exe: str, repo: Path) -> None:
    (repo / ".issues" / "issue-tracker.json").write_text(
        json.dumps({"schemaVersion": 2, "tracker": "local-markdown"}), encoding="utf-8"
    )
    result = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Apply"], repo)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "SKIP" in result.stdout
    assert not (repo / ".github/hooks/issue-body-format-guard.ps1").exists()


def test_init_apply_wires_body_format_guard(pwsh_exe: str, tmp_path: Path) -> None:
    fresh = tmp_path / "fresh"
    fresh.mkdir()
    out = run_script(
        pwsh_exe,
        "issue-tracker-init.ps1",
        ["-Apply", "-Tracker", "github", "-Repo", "acme/widgets", "-TreeSource", "github"],
        fresh,
    )
    assert out.returncode == 0, out.stdout + out.stderr
    assert "wire-body-format-guard: INSTALLED" in out.stdout
    hooks = json.loads((fresh / ".github" / "hooks" / "hooks.json").read_text(encoding="utf-8"))
    assert any(
        "issue-body-format-guard.ps1" in str(entry)
        for entry in hooks["hooks"]["preToolUse"]
    )
    check = run_script(pwsh_exe, "wire-body-format-guard.ps1", ["-Check"], fresh)
    assert check.returncode == 0, check.stdout + check.stderr
    assert "wire-body-format-guard: OK" in check.stdout
