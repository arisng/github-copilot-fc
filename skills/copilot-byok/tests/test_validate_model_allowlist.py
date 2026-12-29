"""Guardrails for the machine-level model allowlist manifest validator.

The validator owns the cross-field rules a JSON Schema cannot express: the
default model must be active, provider ids and model ids are unique, and each
model id carries its provider prefix. Those rules now run on every machine's
$COPILOT_HOME/model-allowlist.json, so a regression would let a broken manifest
pass setup silently. These tests pin the rules against the shipped template and
a few minimal manifests.

Run with: python3 -m pytest skills/copilot-byok/tests -q
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

SKILL = Path(__file__).resolve().parents[1]
REPO = SKILL.parents[1]
SCRIPT = SKILL / "scripts" / "validate-model-allowlist.py"
SCHEMA = REPO / "schemas" / "model-allowlist.schema.json"
TEMPLATE = SKILL / "assets" / "model-allowlist.template.json"


def run_validator(path: Path, state_dir: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [
            sys.executable,
            str(SCRIPT),
            "--path",
            str(path),
            "--schema",
            str(SCHEMA),
            "--state-dir",
            str(state_dir or (path.parent / "empty-session-state")),
        ],
        capture_output=True,
        text=True,
        check=False,
    )


def write_session_state(tmp_path: Path, selected: str, display_name: str | None = None) -> Path:
    """Write a one-session state dir so the validator's current-model check runs."""
    session_dir = tmp_path / "session-state" / "session-a"
    session_dir.mkdir(parents=True)
    events = [{"type": "session.start", "data": {"selectedModel": selected}}]
    if display_name is not None:
        events.append(
            {
                "type": "session.usage_record",
                "data": {"usage": {"model": selected, "modelDisplayName": display_name}},
            }
        )
    (session_dir / "events.jsonl").write_text(
        "\n".join(json.dumps(event) for event in events) + "\n", encoding="utf-8"
    )
    return tmp_path / "session-state"


def write_manifest(tmp_path: Path, data: dict) -> Path:
    path = tmp_path / "model-allowlist.json"
    path.write_text(json.dumps(data), encoding="utf-8")
    return path


def manifest(default: str, providers: list[dict]) -> dict:
    return {
        "schemaVersion": 1,
        "model": {"default": default, "rule": "test rule", "providers": providers},
    }


def provider(pid: str, active: bool = True, models: list[str] | None = None) -> dict:
    return {
        "id": pid,
        "name": pid,
        "vendor": "customendpoint",
        "active": active,
        "models": [{"id": mid} for mid in (models or [f"{pid}/model"])],
    }


def test_shipped_template_is_valid() -> None:
    result = run_validator(TEMPLATE)
    assert result.returncode == 0, result.stdout + result.stderr


def test_legacy_llm_providers_json_is_migrated(tmp_path: Path) -> None:
    """A machine that only installs the updated skill self-migrates: the
    validator renames llm-providers.json -> model-allowlist.json on first run."""
    import os

    home = tmp_path / "copilot-home"
    home.mkdir()
    template = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    (home / "llm-providers.json").write_text(json.dumps(template), encoding="utf-8")
    env = dict(os.environ)
    env["COPILOT_HOME"] = str(home)
    result = subprocess.run(
        [sys.executable, str(SCRIPT)],
        capture_output=True,
        text=True,
        check=False,
        env=env,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "[MIGRATE]" in result.stdout
    assert (home / "model-allowlist.json").is_file()
    assert not (home / "llm-providers.json").exists()


def test_legacy_migration_never_overwrites_existing_allowlist(tmp_path: Path) -> None:
    import os

    home = tmp_path / "copilot-home"
    home.mkdir()
    template = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    (home / "llm-providers.json").write_text(json.dumps(template), encoding="utf-8")
    (home / "model-allowlist.json").write_text(json.dumps(template), encoding="utf-8")
    before = (home / "model-allowlist.json").read_text(encoding="utf-8")
    env = dict(os.environ)
    env["COPILOT_HOME"] = str(home)
    result = subprocess.run(
        [sys.executable, str(SCRIPT)],
        capture_output=True,
        text=True,
        check=False,
        env=env,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "[MIGRATE]" not in result.stdout
    assert (home / "model-allowlist.json").read_text(encoding="utf-8") == before
    assert (home / "llm-providers.json").is_file()


def test_template_uses_harness_reported_opencodego_slug() -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    assert data["model"]["default"] == "opencodego/deepseek-v4.1-flash"
    provider = next(p for p in data["model"]["providers"] if p["id"] == "opencodego")
    ids = {entry["id"] for entry in provider["models"]}
    assert "opencodego/deepseek-v4.1-flash" in ids
    assert ids == {
        "opencodego/deepseek-v4.1-flash",
        "opencodego/mimo-v2.6-flash",
        "opencodego/muse-ember-1.1",
    }
    # apiType is wiring config owned by chatLanguageModels.json, never the
    # reference manifest - neither provider nor model entries may carry it.
    for entry_provider in data["model"]["providers"]:
        assert "apiType" not in entry_provider
        for entry in entry_provider["models"]:
            assert "apiType" not in entry


def test_missing_manifest_returns_2(tmp_path: Path) -> None:
    result = run_validator(tmp_path / "absent.json")
    assert result.returncode == 2


def test_default_on_inactive_provider_is_rejected(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "opencode-go/model",
            [provider("opencode-go", active=False), provider("commandcode", active=True)],
        ),
    )
    result = run_validator(path)
    assert result.returncode == 1
    assert "inactive provider" in result.stdout


def test_duplicate_provider_id_is_rejected(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "opencode-go/model",
            [
                provider("opencode-go", models=["opencode-go/model"]),
                provider("opencode-go", models=["opencode-go/other"]),
            ],
        ),
    )
    result = run_validator(path)
    assert result.returncode == 1
    assert "duplicate provider id" in result.stdout


def test_unprefixed_model_id_is_rejected(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "opencode-go/model",
            [provider("opencode-go", models=["commandcode/model"])],
        ),
    )
    result = run_validator(path)
    assert result.returncode == 1
    assert "does not start with provider id" in result.stdout


def test_provider_api_type_is_rejected(tmp_path: Path) -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    data["model"]["providers"][1]["apiType"] = "chat-completions"
    result = run_validator(write_manifest(tmp_path, data))
    assert result.returncode == 1
    assert "apiType" in result.stdout


def test_model_api_type_is_rejected(tmp_path: Path) -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    data["model"]["providers"][1]["models"][0]["apiType"] = "responses"
    result = run_validator(write_manifest(tmp_path, data))
    assert result.returncode == 1
    assert "apiType" in result.stdout


def test_schema_rejects_dropped_capability_field(tmp_path: Path) -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    data["model"]["providers"][0]["models"][0]["toolCalling"] = True
    path = write_manifest(tmp_path, data)
    result = run_validator(path)
    assert result.returncode == 1
    assert "toolCalling" in result.stdout


def test_customendpoint_session_model_resolves_via_display_name_slug(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "xiaomi-token-plan/mimo-v2.6-flash",
            [
                provider(
                    "xiaomi-token-plan",
                    models=[
                        "xiaomi-token-plan/mimo-v2.6-flash",
                        "xiaomi-token-plan/mimo-v2.6-pro",
                    ],
                )
            ],
        ),
    )
    state = write_session_state(
        tmp_path,
        "customendpoint/Xiaomi MiMo Token Plan/mimo-v2.6-flash",
        "MiMo V2.6 Flash (xiaomi-token-plan)",
    )
    result = run_validator(path, state)
    assert result.returncode == 0, result.stdout + result.stderr


def test_session_model_absent_from_resolved_provider_is_rejected(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "xiaomi-token-plan/mimo-v2.6-pro",
            [provider("xiaomi-token-plan", models=["xiaomi-token-plan/mimo-v2.6-pro"])],
        ),
    )
    state = write_session_state(
        tmp_path,
        "customendpoint/Xiaomi MiMo Token Plan/mimo-v2.6-flash",
        "MiMo V2.6 Flash (xiaomi-token-plan)",
    )
    result = run_validator(path, state)
    assert result.returncode == 1
    assert "not listed under active provider 'xiaomi-token-plan'" in result.stdout


def test_single_segment_session_model_resolves_by_provider_prefix(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "opencodego/deepseek-v4.1-flash",
            [provider("opencodego", models=["opencodego/deepseek-v4.1-flash"])],
        ),
    )
    state = write_session_state(tmp_path, "opencodego/deepseek-v4.1-flash")
    result = run_validator(path, state)
    assert result.returncode == 0, result.stdout + result.stderr


def test_unmatched_session_provider_still_fails(tmp_path: Path) -> None:
    path = write_manifest(
        tmp_path,
        manifest(
            "opencodego/deepseek-v4.1-flash",
            [provider("opencodego", models=["opencodego/deepseek-v4.1-flash"])],
        ),
    )
    state = write_session_state(
        tmp_path,
        "customendpoint/Some Other Provider/mimo-v2.6-flash",
        "MiMo V2.6 Flash (some-other-provider)",
    )
    result = run_validator(path, state)
    assert result.returncode == 1
    assert "not listed under active provider 'customendpoint'" in result.stdout
