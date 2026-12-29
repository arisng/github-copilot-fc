"""Tests for the create_session model guard and its installer.

assets/create-session-model-guard.ps1 is the canonical preToolUse guard: it
reads the machine manifest owned by copilot-byok ($COPILOT_HOME/model-allowlist.json)
and denies create_session when model is omitted or not served by an active
provider. scripts/ensure-session-model-guard.ps1 installs/repairs the guard in
Machine (default) or Repo scope.

Every test isolates COPILOT_HOME and any repo under tmp_path - never the real
user profile. Run with: python3 -m pytest skills/copilot-session-management/tests -q
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
ASSET = SKILL_DIR / "assets" / "create-session-model-guard.ps1"
INSTALLER = SKILL_DIR / "scripts" / "ensure-session-model-guard.ps1"

MANIFEST = {
    "schemaVersion": 1,
    "model": {
        "default": "opencodego/deepseek-v4.1-flash",
        "rule": "test manifest: ids are <provider-id>/<model-id>",
        "providers": [
            {
                "id": "github-copilot",
                "name": "GitHub Copilot",
                "vendor": "copilot",
                "active": False,
                "models": [{"id": "github-copilot/copilot-default"}],
            },
            {
                "id": "opencodego",
                "name": "OpenCode Go",
                "vendor": "customendpoint",
                "active": True,
                "models": [
                    {"id": "opencodego/deepseek-v4.1-flash"},
                    {"id": "opencodego/hy4-flash"},
                ],
            },
        ],
    },
}


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


@pytest.fixture()
def home(tmp_path: Path) -> Path:
    copilot_home = tmp_path / "copilot-home"
    copilot_home.mkdir()
    write_manifest(copilot_home, MANIFEST)
    return copilot_home


def write_manifest(copilot_home: Path, manifest: dict | None) -> None:
    copilot_home.mkdir(parents=True, exist_ok=True)
    path = copilot_home / "model-allowlist.json"
    if manifest is None:
        if path.exists():
            path.unlink()
        return
    path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")


def run_ps(
    pwsh: str,
    script: Path,
    args: tuple[str, ...],
    cwd: Path,
    home: Path,
    stdin_text: str = "",
) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ)
    env["COPILOT_HOME"] = str(home)
    return subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-File", str(script), *args],
        cwd=str(cwd),
        input=stdin_text,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
        env=env,
    )


def run_installer(
    pwsh: str,
    home: Path,
    cwd: Path,
    *args: str,
    script: Path = INSTALLER,
) -> subprocess.CompletedProcess[str]:
    return run_ps(pwsh, script, args, cwd, home)


def run_guard(
    pwsh: str,
    home: Path,
    payload: dict | str,
    guard: Path = ASSET,
) -> tuple[str, dict | None]:
    text = payload if isinstance(payload, str) else json.dumps(payload)
    proc = run_ps(pwsh, guard, (), home, home, stdin_text=text)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    raw = proc.stdout.strip()
    if not raw:
        return raw, None
    assert raw.startswith("{") and raw.endswith("}"), raw
    verdict = json.loads(raw)
    assert set(verdict) == {"permissionDecision", "permissionDecisionReason"}
    assert verdict["permissionDecision"] in {"allow", "deny"}
    assert isinstance(verdict["permissionDecisionReason"], str)
    return raw, verdict


def create_payload(model: str | None = None, *, envelope: bool = False) -> dict:
    args: dict[str, object] = {"title": "probe", "prompt": "hi"}
    if model is not None:
        args["model"] = model
    if envelope:
        return {"toolCalls": [{"name": "create_session", "args": args}]}
    return {"toolName": "create_session", "toolArgs": args}


def read_hooks(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def pre_entries(document: dict) -> list[dict]:
    return document.get("hooks", {}).get("preToolUse", [])


def our_entries(entries: list[dict]) -> list[dict]:
    return [
        entry
        for entry in entries
        if isinstance(entry, dict)
        and "create-session-model-guard.ps1" in str(entry.get("powershell", ""))
    ]


def test_guard_migrates_legacy_llm_providers_json(pwsh_exe: str, tmp_path: Path) -> None:
    """A machine that only installs the updated skill self-migrates on first
    create_session: the guard renames llm-providers.json -> model-allowlist.json."""
    copilot_home = tmp_path / "legacy-home"
    copilot_home.mkdir()
    (copilot_home / "llm-providers.json").write_text(json.dumps(MANIFEST), encoding="utf-8")
    _, verdict = run_guard(
        pwsh_exe, copilot_home, create_payload("opencodego/deepseek-v4.1-flash")
    )
    assert verdict is not None
    assert verdict["permissionDecision"] == "allow"
    assert (copilot_home / "model-allowlist.json").is_file()
    assert not (copilot_home / "llm-providers.json").exists()


def test_installer_migrates_legacy_llm_providers_json(pwsh_exe: str, tmp_path: Path) -> None:
    copilot_home = tmp_path / "legacy-installer-home"
    copilot_home.mkdir()
    (copilot_home / "llm-providers.json").write_text(json.dumps(MANIFEST), encoding="utf-8")
    proc = run_installer(pwsh_exe, copilot_home, tmp_path, "-Apply")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (copilot_home / "model-allowlist.json").is_file()
    assert not (copilot_home / "llm-providers.json").exists()


# --- the guard -----------------------------------------------------------------


@pytest.mark.parametrize("envelope", [False, True], ids=["toolName-toolArgs", "toolCalls"])
def test_guard_denies_omitted_model_in_both_payload_shapes(
    pwsh_exe: str, home: Path, envelope: bool
) -> None:
    raw, verdict = run_guard(pwsh_exe, home, create_payload(envelope=envelope))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "Pass model 'opencodego/deepseek-v4.1-flash'" in reason
    assert "model_not_supported" in reason
    assert "claude-sonnet-5.5" in reason
    assert raw.count("\n") == 0


@pytest.mark.parametrize(
    "model",
    ["github-copilot/copilot-default", "claude-sonnet-5.5", "opencode-go/deepseek-v4.1-flash"],
)
def test_guard_denies_models_not_served_by_an_active_provider(
    pwsh_exe: str, home: Path, model: str
) -> None:
    _, verdict = run_guard(pwsh_exe, home, create_payload(model))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "not served by an active provider" in reason
    assert "Pass model 'opencodego/deepseek-v4.1-flash'" in reason
    assert "model_not_supported" in reason


@pytest.mark.parametrize("envelope", [False, True], ids=["toolName-toolArgs", "toolCalls"])
@pytest.mark.parametrize(
    "model",
    [
        "opencodego/deepseek-v4.1-flash",
        "opencodego/hy4-flash",
        "opencodego/newly-released-model",
    ],
)
def test_guard_allows_models_served_by_an_active_provider(
    pwsh_exe: str, home: Path, envelope: bool, model: str
) -> None:
    _, verdict = run_guard(pwsh_exe, home, create_payload(model, envelope=envelope))
    assert verdict is not None
    assert verdict["permissionDecision"] == "allow"
    assert "opencodego" in verdict["permissionDecisionReason"]


def test_guard_allows_exact_model_id_listed_under_active_provider(
    pwsh_exe: str, home: Path
) -> None:
    manifest = json.loads(json.dumps(MANIFEST))
    manifest["model"]["providers"][1]["models"].append({"id": "legacy/shared-model"})
    write_manifest(home, manifest)
    _, verdict = run_guard(pwsh_exe, home, create_payload("legacy/shared-model"))
    assert verdict is not None
    assert verdict["permissionDecision"] == "allow"


def test_guard_handles_tool_args_json_string(pwsh_exe: str, home: Path) -> None:
    _, omitted = run_guard(
        pwsh_exe,
        home,
        {"toolName": "create_session", "toolArgs": json.dumps({"title": "x", "prompt": "hi"})},
    )
    assert omitted is not None and omitted["permissionDecision"] == "deny"
    _, allowed = run_guard(
        pwsh_exe,
        home,
        {
            "toolName": "create_session",
            "toolArgs": json.dumps(
                {"title": "x", "prompt": "hi", "model": "opencodego/deepseek-v4.1-flash"}
            ),
        },
    )
    assert allowed is not None and allowed["permissionDecision"] == "allow"


@pytest.mark.parametrize(
    "payload",
    [
        {"toolName": "view", "toolArgs": {"path": "README.md"}},
        {"toolName": "list_sessions", "toolArgs": {}},
        {"toolCalls": [{"name": "view", "args": {"path": "README.md"}}]},
        {"toolCalls": []},
    ],
    ids=["toolName", "list_sessions", "toolCalls", "empty-toolCalls"],
)
def test_guard_ignores_tools_other_than_create_session(
    pwsh_exe: str, home: Path, payload: dict
) -> None:
    raw, verdict = run_guard(pwsh_exe, home, payload)
    assert raw == ""
    assert verdict is None


def test_guard_denies_when_manifest_is_missing(pwsh_exe: str, tmp_path: Path) -> None:
    empty_home = tmp_path / "empty-home"
    empty_home.mkdir()
    _, verdict = run_guard(pwsh_exe, empty_home, create_payload("opencodego/deepseek-v4.1-flash"))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "manifest is missing" in reason
    assert "copilot-byok" in reason
    assert "model_not_supported" in reason


def test_guard_denies_when_manifest_has_no_active_provider(
    pwsh_exe: str, home: Path
) -> None:
    manifest = json.loads(json.dumps(MANIFEST))
    manifest["model"]["providers"][1]["active"] = False
    write_manifest(home, manifest)
    _, verdict = run_guard(pwsh_exe, home, create_payload("opencodego/deepseek-v4.1-flash"))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    reason = verdict["permissionDecisionReason"]
    assert "no active provider" in reason
    assert "copilot-byok" in reason
    assert "model_not_supported" in reason


def test_guard_denies_unreadable_manifest_json(pwsh_exe: str, tmp_path: Path) -> None:
    bad_home = tmp_path / "bad-home"
    bad_home.mkdir()
    (bad_home / "model-allowlist.json").write_text("{not json", encoding="utf-8")
    _, verdict = run_guard(pwsh_exe, bad_home, create_payload("opencodego/deepseek-v4.1-flash"))
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    assert "not valid JSON" in verdict["permissionDecisionReason"]
    assert "model_not_supported" in verdict["permissionDecisionReason"]


def test_guard_denies_on_invalid_payload_json(pwsh_exe: str, home: Path) -> None:
    _, verdict = run_guard(pwsh_exe, home, "{broken json")
    assert verdict is not None
    assert verdict["permissionDecision"] == "deny"
    assert "model_not_supported" in verdict["permissionDecisionReason"]


# --- the installer -------------------------------------------------------------


def test_machine_install_check_apply_and_idempotent(
    pwsh_exe: str, home: Path, tmp_path: Path
) -> None:
    repo = tmp_path / "unrelated-repo"
    repo.mkdir()

    check = run_installer(pwsh_exe, home, repo, "-Check")
    assert check.returncode == 1, check.stdout + check.stderr
    assert "MISSING" in check.stdout
    assert "create-session-model-guard.ps1" in check.stdout

    applied = run_installer(pwsh_exe, home, repo, "-Apply")
    assert applied.returncode == 0, applied.stdout + applied.stderr
    assert "INSTALLED" in applied.stdout
    assert "OK self-check omitted model -> deny" in applied.stdout
    assert "OK self-check model.default 'opencodego/deepseek-v4.1-flash' -> allow" in applied.stdout

    guard = home / "hooks" / "create-session-model-guard.ps1"
    hooks_path = home / "hooks" / "hooks.json"
    assert guard.read_bytes() == ASSET.read_bytes()
    assert not (repo / ".github" / "hooks").exists(), "Machine scope must not write the repo"

    document = read_hooks(hooks_path)
    entries = our_entries(pre_entries(document))
    assert len(entries) == 1
    entry = entries[0]
    expected_path = str(guard).replace("\\", "/")
    assert entry["type"] == "command"
    assert entry["matcher"] == "^create_session$"
    assert entry["timeoutSec"] == 30
    assert entry["powershell"].lower() == f"pwsh -NoProfile -File {expected_path}".lower()

    clean = run_installer(pwsh_exe, home, repo, "-Check")
    assert clean.returncode == 0, clean.stdout + clean.stderr
    assert "OK" in clean.stdout

    guard_before = guard.read_bytes()
    hooks_before = hooks_path.read_bytes()
    rerun = run_installer(pwsh_exe, home, repo, "-Apply")
    assert rerun.returncode == 0, rerun.stdout + rerun.stderr
    assert "INSTALLED" not in rerun.stdout
    assert guard.read_bytes() == guard_before
    assert hooks_path.read_bytes() == hooks_before

    # The installed guard enforces the same contract as the bundled asset.
    _, denied = run_guard(pwsh_exe, home, create_payload(), guard=guard)
    assert denied is not None and denied["permissionDecision"] == "deny"
    _, allowed = run_guard(
        pwsh_exe, home, create_payload("opencodego/deepseek-v4.1-flash"), guard=guard
    )
    assert allowed is not None and allowed["permissionDecision"] == "allow"


def test_repo_install_uses_relative_command_and_preserves_unrelated_hooks(
    pwsh_exe: str, home: Path, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    hooks_dir = repo / ".github" / "hooks"
    hooks_dir.mkdir(parents=True)
    existing = {
        "version": 1,
        "hooks": {
            "preToolUse": [
                {
                    "type": "command",
                    "powershell": "pwsh -NoProfile -File .github/hooks/existing.ps1",
                    "matcher": "^powershell$",
                    "timeoutSec": 30,
                },
                {
                    "type": "command",
                    "powershell": "pwsh -NoProfile -File .github/hooks/create-session-model-guard.ps1",
                    "matcher": "^(create_session|send_message)$",
                    "timeoutSec": 10,
                },
            ],
            "postToolUse": [
                {
                    "type": "command",
                    "powershell": "pwsh -NoProfile -File .github/hooks/post.ps1",
                    "timeoutSec": 5,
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

    check = run_installer(pwsh_exe, home, repo, "-Check", "-Scope", "Repo", "-RepoRoot", str(repo))
    assert check.returncode == 1, check.stdout + check.stderr
    assert "MISSING" in check.stdout or "STALE" in check.stdout

    applied = run_installer(pwsh_exe, home, repo, "-Apply", "-Scope", "Repo", "-RepoRoot", str(repo))
    assert applied.returncode == 0, applied.stdout + applied.stderr

    guard = repo / ".github" / "hooks" / "create-session-model-guard.ps1"
    assert guard.read_bytes() == ASSET.read_bytes()
    assert not (home / "hooks").exists(), "Repo scope must not write the machine hooks folder"

    document = read_hooks(hooks_dir / "hooks.json")
    entries = pre_entries(document)
    ours = our_entries(entries)
    assert len(ours) == 1
    assert ours[0]["powershell"] == (
        "pwsh -NoProfile -File .github/hooks/create-session-model-guard.ps1"
    )
    assert ours[0]["matcher"] == "^create_session$"
    assert ours[0]["timeoutSec"] == 30
    assert any(e.get("powershell", "").endswith("existing.ps1") for e in entries)
    assert document["hooks"]["postToolUse"] == existing["hooks"]["postToolUse"]
    assert document["hooks"]["agentStop"] == existing["hooks"]["agentStop"]

    clean = run_installer(pwsh_exe, home, repo, "-Check", "-Scope", "repo", "-RepoRoot", str(repo))
    assert clean.returncode == 0, clean.stdout + clean.stderr

    hooks_before = (hooks_dir / "hooks.json").read_bytes()
    rerun = run_installer(pwsh_exe, home, repo, "-Apply", "-Scope", "Repo", "-RepoRoot", str(repo))
    assert rerun.returncode == 0, rerun.stdout + rerun.stderr
    assert "INSTALLED" not in rerun.stdout
    assert (hooks_dir / "hooks.json").read_bytes() == hooks_before


def test_stale_guard_is_reported_and_repaired(pwsh_exe: str, home: Path, tmp_path: Path) -> None:
    applied = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert applied.returncode == 0, applied.stdout + applied.stderr
    guard = home / "hooks" / "create-session-model-guard.ps1"
    guard.write_text("# outdated guard\n", encoding="utf-8")

    check = run_installer(pwsh_exe, home, tmp_path, "-Check")
    assert check.returncode == 1, check.stdout + check.stderr
    assert "STALE" in check.stdout

    repaired = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert repaired.returncode == 0, repaired.stdout + repaired.stderr
    assert "INSTALLED" in repaired.stdout
    assert guard.read_bytes() == ASSET.read_bytes()
    assert run_installer(pwsh_exe, home, tmp_path, "-Check").returncode == 0


def test_stale_registration_is_reported_and_repaired(
    pwsh_exe: str, home: Path, tmp_path: Path
) -> None:
    applied = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert applied.returncode == 0, applied.stdout + applied.stderr
    hooks_path = home / "hooks" / "hooks.json"
    document = read_hooks(hooks_path)
    entries = pre_entries(document)
    for entry in our_entries(entries):
        entry["matcher"] = "^view$"
    document["hooks"]["preToolUse"] = entries + [
        {
            "type": "command",
            "powershell": "pwsh -NoProfile -File .github/hooks/other.ps1",
            "matcher": "^powershell$",
            "timeoutSec": 30,
        }
    ]
    hooks_path.write_text(json.dumps(document, indent=2), encoding="utf-8")

    check = run_installer(pwsh_exe, home, tmp_path, "-Check")
    assert check.returncode == 1, check.stdout + check.stderr
    assert "STALE registration" in check.stdout

    repaired = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert repaired.returncode == 0, repaired.stdout + repaired.stderr
    updated = read_hooks(hooks_path)
    ours = our_entries(pre_entries(updated))
    assert len(ours) == 1
    assert ours[0]["matcher"] == "^create_session$"
    assert any(e.get("powershell", "").endswith("other.ps1") for e in pre_entries(updated))
    assert run_installer(pwsh_exe, home, tmp_path, "-Check").returncode == 0


def test_missing_registration_is_reported_and_repaired(
    pwsh_exe: str, home: Path, tmp_path: Path
) -> None:
    assert run_installer(pwsh_exe, home, tmp_path, "-Apply").returncode == 0
    hooks_path = home / "hooks" / "hooks.json"
    document = read_hooks(hooks_path)
    document["hooks"]["preToolUse"] = [
        e for e in pre_entries(document) if not our_entries([e])
    ]
    hooks_path.write_text(json.dumps(document, indent=2), encoding="utf-8")

    check = run_installer(pwsh_exe, home, tmp_path, "-Check")
    assert check.returncode == 1, check.stdout + check.stderr
    assert "MISSING registration" in check.stdout

    repaired = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert repaired.returncode == 0, repaired.stdout + repaired.stderr
    assert len(our_entries(pre_entries(read_hooks(hooks_path)))) == 1
    assert run_installer(pwsh_exe, home, tmp_path, "-Check").returncode == 0


def test_invalid_hooks_json_exits_2_without_writing(
    pwsh_exe: str, home: Path, tmp_path: Path
) -> None:
    hooks_dir = home / "hooks"
    hooks_dir.mkdir()
    hooks_path = hooks_dir / "hooks.json"
    hooks_path.write_text("{ not valid json", encoding="utf-8")

    check = run_installer(pwsh_exe, home, tmp_path, "-Check")
    assert check.returncode == 2, check.stdout + check.stderr
    assert "not valid JSON" in check.stdout

    applied = run_installer(pwsh_exe, home, tmp_path, "-Apply")
    assert applied.returncode == 2, applied.stdout + applied.stderr
    assert hooks_path.read_text(encoding="utf-8") == "{ not valid json"
    assert not (hooks_dir / "create-session-model-guard.ps1").exists()


def test_missing_manifest_reports_dependency_and_exits_2(
    pwsh_exe: str, tmp_path: Path
) -> None:
    empty_home = tmp_path / "empty-home"
    empty_home.mkdir()

    check = run_installer(pwsh_exe, empty_home, tmp_path, "-Check")
    assert check.returncode == 2, check.stdout + check.stderr
    assert "copilot-byok" in check.stdout
    assert "guided setup" in check.stdout
    assert "MISSING" in check.stdout

    applied = run_installer(pwsh_exe, empty_home, tmp_path, "-Apply")
    assert applied.returncode == 2, applied.stdout + applied.stderr
    assert "INSTALLED" in applied.stdout
    assert "OK self-check omitted model -> deny" in applied.stdout
    assert "copilot-byok" in applied.stdout
    assert "guided setup" in applied.stdout
    assert (empty_home / "hooks" / "create-session-model-guard.ps1").exists()

    write_manifest(empty_home, MANIFEST)
    clean = run_installer(pwsh_exe, empty_home, tmp_path, "-Check")
    assert clean.returncode == 0, clean.stdout + clean.stderr


def test_manifest_without_active_provider_exits_2(pwsh_exe: str, home: Path, tmp_path: Path) -> None:
    manifest = json.loads(json.dumps(MANIFEST))
    manifest["model"]["providers"][1]["active"] = False
    write_manifest(home, manifest)
    check = run_installer(pwsh_exe, home, tmp_path, "-Check")
    assert check.returncode == 2, check.stdout + check.stderr
    assert "no active provider" in check.stdout
    assert "copilot-byok" in check.stdout


def test_unreadable_manifest_exits_2(pwsh_exe: str, tmp_path: Path) -> None:
    bad_home = tmp_path / "bad-home"
    bad_home.mkdir()
    (bad_home / "model-allowlist.json").write_text("{not json", encoding="utf-8")
    check = run_installer(pwsh_exe, bad_home, tmp_path, "-Check")
    assert check.returncode == 2, check.stdout + check.stderr
    assert "not valid JSON" in check.stdout
    assert "copilot-byok" in check.stdout


def test_missing_bundled_asset_exits_2(pwsh_exe: str, home: Path, tmp_path: Path) -> None:
    isolated_script = tmp_path / "isolated-skill" / "scripts" / "ensure-session-model-guard.ps1"
    isolated_script.parent.mkdir(parents=True)
    shutil.copy2(INSTALLER, isolated_script)
    result = run_installer(pwsh_exe, home, tmp_path, "-Check", script=isolated_script)
    assert result.returncode == 2, result.stdout + result.stderr
    assert "bundled asset missing" in result.stdout


@pytest.mark.parametrize(
    "args",
    [(), ("-Check", "-Apply"), ("-Check", "-Scope", "Workspace")],
    ids=["neither", "both", "invalid-scope"],
)
def test_installer_argument_validation_exits_2(
    pwsh_exe: str, home: Path, tmp_path: Path, args: tuple[str, ...]
) -> None:
    result = run_installer(pwsh_exe, home, tmp_path, *args)
    assert result.returncode == 2, result.stdout + result.stderr
