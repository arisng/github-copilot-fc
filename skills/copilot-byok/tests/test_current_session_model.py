"""Guardrails for the current-session model lookup and its validator integration.

Run with: python3 -m pytest skills/copilot-byok/tests -q
"""

from __future__ import annotations

import importlib.util
import json
import subprocess
import sys
from pathlib import Path

SKILL = Path(__file__).resolve().parents[1]
REPO = SKILL.parents[1]
SCRIPT = SKILL / "scripts" / "current-session-model.py"
VALIDATOR = SKILL / "scripts" / "validate-model-allowlist.py"
SCHEMA = REPO / "schemas" / "model-allowlist.schema.json"


def _load():
    spec = importlib.util.spec_from_file_location("current_session_model", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


current = _load()


def write_events(state_dir: Path, session: str, events: list[dict], mtime_offset: float = 0) -> Path:
    folder = state_dir / session
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "events.jsonl"
    path.write_text("\n".join(json.dumps(e) for e in events) + "\n", encoding="utf-8")
    if mtime_offset:
        import os

        os.utime(path, (path.stat().st_mtime + mtime_offset, path.stat().st_mtime + mtime_offset))
    return path


def test_reads_selected_model_and_display_name_from_newest_events(tmp_path: Path) -> None:
    write_events(
        tmp_path,
        "older",
        [{"type": "session.start", "data": {"selectedModel": "opencodego/old-model"}}],
        mtime_offset=-100,
    )
    new_file = write_events(
        tmp_path,
        "newer",
        [
            {
                "type": "session.start",
                "data": {
                    "selectedModel": "commandcode-goat/tencent/hy4.1-flash",
                    "providerRouting": {"registeredModel": "commandcode-goat/tencent/hy4.1-flash"},
                },
            },
            {
                "type": "session.usage_record",
                "data": {
                    "usage": {
                        "model": "tencent/hy4.1-flash",
                        "modelDisplayName": "Tencent Hy4.1 Flash",
                        "apiEndpoint": "/responses",
                        "reasoningEffort": "high",
                    }
                },
            },
        ],
    )
    result = current.session_model(current.read_events(current.latest_events_file(tmp_path)))
    assert result["selectedModel"] == "commandcode-goat/tencent/hy4.1-flash"
    assert result["modelDisplayName"] == "Tencent Hy4.1 Flash"
    assert result["apiEndpoint"] == "/responses"
    assert result["reasoningEffort"] == "high"
    assert new_file.exists()


def test_falls_back_to_usage_record_when_start_is_absent(tmp_path: Path) -> None:
    write_events(
        tmp_path,
        "s1",
        [
            {
                "type": "session.usage_record",
                "data": {"usage": {"model": "tencent/hy4.1-flash", "modelDisplayName": "Tencent Hy4.1 Flash"}},
            }
        ],
    )
    result = current.session_model(current.read_events(current.latest_events_file(tmp_path)))
    assert result["selectedModel"] == "tencent/hy4.1-flash"
    assert result["registeredModel"] is None


def test_cli_returns_2_when_no_events_exist(tmp_path: Path) -> None:
    result = subprocess.run(
        [sys.executable, str(SCRIPT), "--state-dir", str(tmp_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 2
    assert "no events.jsonl" in result.stderr


def test_validator_flags_current_session_model_missing_from_active_provider(tmp_path: Path) -> None:
    state_dir = tmp_path / "state"
    write_events(
        state_dir,
        "s1",
        [{"type": "session.start", "data": {"selectedModel": "commandcode-goat/tencent/hy4.1-flash"}}],
    )
    manifest = tmp_path / "model-allowlist.json"
    manifest.write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "model": {
                    "default": "opencodego/model",
                    "rule": "test rule",
                    "providers": [
                        {
                            "id": "opencodego",
                            "name": "OpenCode Go",
                            "vendor": "customendpoint",
                            "active": True,
                            "models": [{"id": "opencodego/model"}],
                        },
                        {
                            "id": "commandcode-goat",
                            "name": "Command Code GOAT",
                            "vendor": "customendpoint",
                            "active": False,
                            "models": [{"id": "commandcode-goat/tencent/hy4.1-flash"}],
                        },
                    ],
                },
            }
        ),
        encoding="utf-8",
    )
    result = subprocess.run(
        [
            sys.executable,
            str(VALIDATOR),
            "--path",
            str(manifest),
            "--schema",
            str(SCHEMA),
            "--state-dir",
            str(state_dir),
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 1
    assert "current session model 'commandcode-goat/tencent/hy4.1-flash'" in result.stdout
