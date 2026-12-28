"""Guardrails for the machine-level LLM provider manifest validator.

The validator owns the cross-field rules a JSON Schema cannot express: the
default model must be active, provider ids and model ids are unique, and each
model id carries its provider prefix. Those rules now run on every machine's
$COPILOT_HOME/llm-providers.json, so a regression would let a broken manifest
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
SCRIPT = SKILL / "scripts" / "validate-llm-providers.py"
SCHEMA = REPO / "schemas" / "llm-providers.schema.json"
TEMPLATE = SKILL / "assets" / "llm-providers.template.json"


def run_validator(path: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [
            sys.executable,
            str(SCRIPT),
            "--path",
            str(path),
            "--schema",
            str(SCHEMA),
            "--state-dir",
            str(path.parent / "empty-session-state"),
        ],
        capture_output=True,
        text=True,
        check=False,
    )


def write_manifest(tmp_path: Path, data: dict) -> Path:
    path = tmp_path / "llm-providers.json"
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


def test_template_uses_harness_reported_opencodego_slug() -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    assert data["model"]["default"] == "opencodego/deepseek-v4.1-flash"
    provider = next(p for p in data["model"]["providers"] if p["id"] == "opencodego")
    ids = {entry["id"] for entry in provider["models"]}
    assert "opencodego/deepseek-v4.1-flash" in ids
    assert ids == {
        "opencodego/deepseek-v4.1-flash",
        "opencodego/mimo-v2.6-flash",
    }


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


def test_model_repeating_provider_api_type_is_rejected(tmp_path: Path) -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    for provider in data["model"]["providers"]:
        if provider.get("apiType"):
            provider["models"][0]["apiType"] = provider["apiType"]
            break
    result = run_validator(write_manifest(tmp_path, data))
    assert result.returncode == 1
    assert "repeats provider apiType" in result.stdout


def test_schema_rejects_dropped_capability_field(tmp_path: Path) -> None:
    data = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    data["model"]["providers"][0]["models"][0]["toolCalling"] = True
    path = write_manifest(tmp_path, data)
    result = run_validator(path)
    assert result.returncode == 1
    assert "toolCalling" in result.stdout
