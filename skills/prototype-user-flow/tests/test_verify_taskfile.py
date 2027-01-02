"""Tests for verify_taskfile.py (the Taskfile wiring check of the prototype workflow).

The pure parts run here (include and task extraction, workflow defaults, and the
missing-Taskfile failure); PATH checks are exercised by monkeypatching
shutil.which so they do not depend on the machine.
"""

import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import verify_taskfile as vt  # noqa: E402

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "verify_taskfile.py"


TASKFILE = """version: '3'
includes:
  proto: ./taskfiles/proto.yml
  other: ./taskfiles/other.yml

tasks:
  root-task:
    cmds:
      - echo hi
"""

PROTO = """version: '3'

tasks:

  serve:
    cmds:
      - node tools/serve.mjs --port 8765

  stop:
    cmds:
      - node tools/serve.mjs --stop

  sweep:
    cmds:
      - node tools/sweep-variants.mjs

  map:check:
    cmds:
      - node tools/run-python.mjs tools/generate_flow_map.py --check

  artifacts:check:
    cmds:
      - node tools/check-artifacts.mjs

  capture:
    cmds:
      - node tools/capture-rendered.mjs
"""


def test_included_files_reads_only_the_includes_block():
    assert vt.included_files(TASKFILE) == ["./taskfiles/proto.yml", "./taskfiles/other.yml"]


def test_defined_tasks_lists_two_space_indented_task_names():
    tasks = vt.defined_tasks(PROTO)
    assert {"serve", "stop", "sweep", "map:check", "artifacts:check", "capture"} <= tasks
    # A command line is not a task.
    assert "- node tools/serve.mjs" in PROTO
    assert "node" not in tasks


def test_missing_stop_task_fails(tmp_path):
    (tmp_path / "Taskfile.yml").write_text("includes:\n  proto: ./taskfiles/proto.yml\n", encoding="utf-8")
    (tmp_path / "taskfiles").mkdir()
    (tmp_path / "taskfiles" / "proto.yml").write_text(
        "version: '3'\n\ntasks:\n\n  serve:\n    cmds:\n      - node tools/serve.mjs\n\n"
        "  sweep:\n    cmds:\n      - node tools/sweep-variants.mjs\n",
        encoding="utf-8",
    )
    passes, failures = vt.verify(tmp_path)
    assert any("required task 'stop'" in f for f in failures)


def test_serve_stop_sweep_need_node_not_python(tmp_path, monkeypatch):
    (tmp_path / "Taskfile.yml").write_text("includes:\n  proto: ./taskfiles/proto.yml\n", encoding="utf-8")
    (tmp_path / "taskfiles").mkdir()
    (tmp_path / "taskfiles" / "proto.yml").write_text(
        "version: '3'\n\ntasks:\n\n  serve:\n    cmds:\n      - node tools/serve.mjs\n\n"
        "  stop:\n    cmds:\n      - node tools/serve.mjs --stop\n\n"
        "  sweep:\n    cmds:\n      - node tools/sweep-variants.mjs\n",
        encoding="utf-8",
    )
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    passes, failures = vt.verify(tmp_path)
    assert set(requested) == {"node", "task"}
    assert "python" not in requested
    assert not [f for f in failures if f.startswith("binary:")]


def _write_proto(tmp_path, map_check_command, extra=""):
    (tmp_path / "Taskfile.yml").write_text("includes:\n  proto: ./taskfiles/proto.yml\n", encoding="utf-8")
    (tmp_path / "taskfiles").mkdir(exist_ok=True)
    (tmp_path / "taskfiles" / "proto.yml").write_text(
        "version: '3'\n\ntasks:\n\n"
        "  serve:\n    cmds:\n      - node tools/serve.mjs\n\n"
        "  stop:\n    cmds:\n      - node tools/serve.mjs --stop\n\n"
        "  sweep:\n    cmds:\n      - node tools/sweep-variants.mjs\n\n"
        f"  map:check:\n    cmds:\n      - {map_check_command}\n" + extra,
        encoding="utf-8",
    )


def test_map_check_prefers_python3_on_macos_and_linux(tmp_path, monkeypatch):
    _write_proto(tmp_path, "node tools/run-python.mjs tools/generate_flow_map.py --check")
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    for platform in ("darwin", "linux"):
        requested.clear()
        monkeypatch.setattr(vt.sys, "platform", platform)
        passes, failures = vt.verify(tmp_path)
        assert {"node", "python3", "task"} <= set(requested)
        assert "python" not in requested
        assert any(p.startswith("binary: python3 ->") for p in passes)
        assert not [f for f in failures if f.startswith("binary:")]


def test_map_check_prefers_python_on_windows(tmp_path, monkeypatch):
    _write_proto(tmp_path, "node tools/run-python.mjs tools/generate_flow_map.py --check")
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    monkeypatch.setattr(vt.sys, "platform", "win32")
    passes, failures = vt.verify(tmp_path)
    assert {"node", "python", "task"} <= set(requested)
    assert "python3" not in requested
    assert any(p.startswith("binary: python ->") for p in passes)
    assert not [f for f in failures if f.startswith("binary:")]


def test_map_check_accepts_python_fallback_when_python3_is_missing(tmp_path, monkeypatch):
    _write_proto(tmp_path, "node tools/run-python.mjs tools/generate_flow_map.py --check")
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return None if binary == "python3" else f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    monkeypatch.setattr(vt.sys, "platform", "darwin")
    passes, failures = vt.verify(tmp_path)
    assert ["python3", "python"] == [b for b in requested if b.startswith("python")]
    assert any(p.startswith("binary: python ->") for p in passes)
    assert not [f for f in failures if f.startswith("binary:")]


def test_map_check_reports_both_python_candidates_when_neither_is_on_path(tmp_path, monkeypatch):
    _write_proto(tmp_path, "node tools/run-python.mjs tools/generate_flow_map.py --check")
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return None if binary in {"python", "python3"} else f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    monkeypatch.setattr(vt.sys, "platform", "linux")
    _, failures = vt.verify(tmp_path)
    assert ["python3", "python"] == [b for b in requested if b.startswith("python")]
    assert "binary: python is not on PATH (tried python3, python)" in failures


def test_openpencil_lint_needs_node_and_openpencil_not_pwsh(tmp_path, monkeypatch):
    _write_proto(
        tmp_path,
        "node tools/run-python.mjs tools/generate_flow_map.py --check",
        "\n  openpencil:lint:\n    cmds:\n      - node tools/openpencil-lint.mjs\n",
    )
    (tmp_path / "workflow.json").write_text(json.dumps({"openpencil": True}), encoding="utf-8")
    requested = []

    def fake_which(binary):
        requested.append(binary)
        return f"/fake/{binary}"

    monkeypatch.setattr(vt.shutil, "which", fake_which)
    _, failures = vt.verify(tmp_path)
    assert {"node", "openpencil", "task"} <= set(requested)
    assert "pwsh" not in requested
    assert not [f for f in failures if f.startswith("binary:")]


def test_shipped_taskfile_uses_cross_platform_interpreters():
    assets = Path(__file__).resolve().parent.parent / "assets"
    taskfile = (assets / "taskfile-proto.yml").read_text(encoding="utf-8")
    assert "pwsh" not in taskfile
    assert "node tools/openpencil-lint.mjs" in taskfile
    assert "node tools/run-python.mjs tools/generate_flow_map.py --check" in taskfile
    assert (assets / "run-python.mjs").exists()
    assert (assets / "openpencil-lint.mjs").exists()


def test_load_workflow_defaults_when_absent(tmp_path):
    wf = vt.load_workflow(tmp_path)
    assert wf["audience"] == "developer"
    assert wf["openpencil"] is False
    assert wf["taskfile"] == {"enabled": True, "include": "./taskfiles/proto.yml"}


def test_non_dev_audience_disables_task_check_without_a_taskfile(tmp_path):
    (tmp_path / "workflow.json").write_text(
        json.dumps({"schema_version": "1.0", "audience": "non-dev"}), encoding="utf-8"
    )
    wf = vt.load_workflow(tmp_path)
    assert wf["audience"] == "non-dev"
    assert wf["openpencil"] is False
    assert wf["taskfile"]["enabled"] is False

    passes, failures = vt.verify(tmp_path)
    assert failures == []
    assert any("workflow: openpencil=off" in p for p in passes)
    assert any("disabled" in p for p in passes)


def test_non_dev_audience_overrides_stored_tool_opt_ins(tmp_path):
    (tmp_path / "workflow.json").write_text(
        json.dumps(
            {
                "schema_version": "1.0",
                "audience": "non-dev",
                "openpencil": True,
                "taskfile": {"enabled": True, "include": "./taskfiles/proto.yml"},
            }
        ),
        encoding="utf-8",
    )
    wf = vt.load_workflow(tmp_path)
    assert wf["openpencil"] is False
    assert wf["taskfile"]["enabled"] is False
    passes, failures = vt.verify(tmp_path)
    assert failures == []
    assert any("disabled" in p for p in passes)


def test_load_workflow_reads_partial_taskfile_object(tmp_path):
    (tmp_path / "workflow.json").write_text(json.dumps({"openpencil": True, "taskfile": {"include": "./taskfiles/x.yml"}}), encoding="utf-8")
    wf = vt.load_workflow(tmp_path)
    assert wf["openpencil"] is True
    # A partial object fills the missing field from the defaults.
    assert wf["taskfile"] == {"enabled": True, "include": "./taskfiles/x.yml"}


def test_missing_taskfile_fails_when_enabled(tmp_path):
    passes, failures = vt.verify(tmp_path)
    assert any("Taskfile.yml is missing" in f for f in failures)


def test_disabled_taskfile_skips_the_check(tmp_path):
    (tmp_path / "workflow.json").write_text(json.dumps({"taskfile": {"enabled": False}}), encoding="utf-8")
    passes, failures = vt.verify(tmp_path)
    assert failures == []
    assert any("disabled" in p for p in passes)


def test_include_not_listed_fails(tmp_path):
    (tmp_path / "Taskfile.yml").write_text("includes:\n  other: ./taskfiles/other.yml\n", encoding="utf-8")
    passes, failures = vt.verify(tmp_path)
    assert any("does not include ./taskfiles/proto.yml" in f for f in failures)


def test_script_exits_one_on_a_missing_taskfile(tmp_path):
    result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(tmp_path)], capture_output=True, text=True)
    assert result.returncode == 1
    assert "FAIL taskfile" in result.stdout


def test_load_workflow_reads_prototypes_workflow_json(tmp_path):
    proto = tmp_path / "prototypes"
    proto.mkdir()
    (proto / "workflow.json").write_text(json.dumps({"openpencil": True}), encoding="utf-8")
    wf = vt.load_workflow(tmp_path)
    assert wf["openpencil"] is True


def test_multi_app_workspace_reads_each_app_workflow(tmp_path):
    proto = tmp_path / "prototypes"
    (proto / "app-a").mkdir(parents=True)
    (proto / "app-b").mkdir(parents=True)
    (proto / "manifest.json").write_text(
        json.dumps(
            {
                "schema_version": "1.0",
                "layout": "multi-app",
                "apps": [
                    {"slug": "app-a", "name": "App A"},
                    {"slug": "app-b", "name": "App B"},
                ],
            }
        ),
        encoding="utf-8",
    )
    (proto / "app-a" / "workflow.json").write_text(json.dumps({"openpencil": True}), encoding="utf-8")
    (proto / "app-b" / "workflow.json").write_text(json.dumps({"taskfile": {"enabled": False}}), encoding="utf-8")
    scopes = vt.workflow_scopes(tmp_path)
    assert [label for label, _ in scopes] == ["app-a", "app-b"]
    assert scopes[0][1]["openpencil"] is True
    assert scopes[1][1]["taskfile"]["enabled"] is False
