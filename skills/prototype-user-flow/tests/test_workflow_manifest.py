"""Tests for the workflow.json commands in manifest_cli.py.

The workflow manifest records how the prototype workflow runs in a repo
(optional tools such as OpenPencil, the Taskfile wiring). It is separate from
flows.json, which records what the prototype contains. An absent file is
valid and means the defaults, so these tests pin both the defaults and the
refusals.
"""

import json
import subprocess
import sys
from pathlib import Path

CLI = Path(__file__).resolve().parent.parent / "scripts" / "manifest_cli.py"


def run(*args, cwd):
    return subprocess.run(
        [sys.executable, str(CLI), *args],
        cwd=cwd,
        capture_output=True,
        text=True,
    )


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def test_absent_workflow_manifest_validates_as_defaults(tmp_path):
    result = run("validate-workflow", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    assert "absent: using defaults" in result.stdout
    assert "audience=developer" in result.stdout
    assert "openpencil=off" in result.stdout
    # Nothing is written by a validation.
    assert not (tmp_path / "workflow.json").exists()


def test_init_writes_minimal_manifest_and_refuses_to_overwrite(tmp_path):
    result = run("init-workflow", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    data = read(tmp_path / "workflow.json")
    assert data["schema_version"] == "1.0"
    # OpenPencil is opt-in: a default init does not record it at all.
    assert "openpencil" not in data
    assert data["taskfile"] == {"enabled": True, "include": "./taskfiles/proto.yml"}

    again = run("init-workflow", cwd=tmp_path)
    assert again.returncode == 1
    assert "already exists" in again.stderr


def test_init_openpencil_and_force(tmp_path):
    assert run("init-workflow", "--openpencil", cwd=tmp_path).returncode == 0
    assert read(tmp_path / "workflow.json")["openpencil"] is True
    forced = run("init-workflow", "--force", cwd=tmp_path)
    assert forced.returncode == 0, forced.stderr
    assert "openpencil" not in read(tmp_path / "workflow.json")


def test_set_workflow_top_level_and_dotted_keys(tmp_path):
    run("init-workflow", cwd=tmp_path)
    assert run("set-workflow", "--key", "openpencil", "--value", "true", cwd=tmp_path).returncode == 0
    assert run("set-workflow", "--key", "taskfile.enabled", "--value", "false", cwd=tmp_path).returncode == 0
    assert run("set-workflow", "--key", "taskfile.include", "--value", "./taskfiles/custom.yml", cwd=tmp_path).returncode == 0
    data = read(tmp_path / "workflow.json")
    assert data["openpencil"] is True
    assert data["taskfile"] == {"enabled": False, "include": "./taskfiles/custom.yml"}


def test_set_workflow_refuses_bad_values_and_unknown_keys(tmp_path):
    run("init-workflow", cwd=tmp_path)
    bad_bool = run("set-workflow", "--key", "openpencil", "--value", "maybe", cwd=tmp_path)
    assert bad_bool.returncode == 1
    assert "takes true or false" in bad_bool.stderr

    bad_nested = run("set-workflow", "--key", "taskfile.enabled", "--value", "maybe", cwd=tmp_path)
    assert bad_nested.returncode == 1

    unknown = run("set-workflow", "--key", "nope", "--value", "1", cwd=tmp_path)
    assert unknown.returncode == 1
    assert "Unknown workflow key" in unknown.stderr

    bare_object = run("set-workflow", "--key", "taskfile", "--value", "x", cwd=tmp_path)
    assert bare_object.returncode == 1
    assert "is an object" in bare_object.stderr


def test_validate_workflow_reports_shape_errors(tmp_path):
    path = tmp_path / "workflow.json"
    path.write_text(json.dumps({"schema_version": "1.0", "openpencil": "yes", "taskfile": {"enabled": True, "extra": 1}}), encoding="utf-8")
    result = run("validate-workflow", cwd=tmp_path)
    assert result.returncode == 1
    assert "'openpencil' must be true or false" in result.stderr
    assert "unknown field(s): extra" in result.stderr

    path.write_text(json.dumps({"schema_version": "9"}), encoding="utf-8")
    wrong_version = run("validate-workflow", cwd=tmp_path)
    assert wrong_version.returncode == 1
    assert "schema_version must be '1.0'" in wrong_version.stderr


def test_init_workflow_non_dev_records_consumer_posture(tmp_path):
    result = run("init-workflow", "--audience", "non-dev", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    data = read(tmp_path / "workflow.json")
    assert data["audience"] == "non-dev"
    assert data["taskfile"] == {"enabled": False, "include": "./taskfiles/proto.yml"}
    assert "openpencil" not in data

    validated = run("validate-workflow", cwd=tmp_path)
    assert validated.returncode == 0, validated.stderr
    assert "audience=non-dev" in validated.stdout
    assert "openpencil=off" in validated.stdout
    assert "'enabled': False" in validated.stdout


def test_init_workflow_non_dev_refuses_openpencil_opt_in(tmp_path):
    result = run("init-workflow", "--audience", "non-dev", "--openpencil", cwd=tmp_path)
    assert result.returncode == 1
    assert "keeps OpenPencil off" in result.stderr
    assert not (tmp_path / "workflow.json").exists()


def test_set_workflow_audience_non_dev_disables_tools_and_keeps_include(tmp_path):
    run("init-workflow", cwd=tmp_path)
    assert run("set-workflow", "--key", "openpencil", "--value", "true", cwd=tmp_path).returncode == 0
    assert run("set-workflow", "--key", "taskfile.include", "--value", "./taskfiles/custom.yml", cwd=tmp_path).returncode == 0

    result = run("set-workflow", "--key", "audience", "--value", "non-dev", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    data = read(tmp_path / "workflow.json")
    assert data["audience"] == "non-dev"
    assert data["openpencil"] is False
    assert data["taskfile"] == {"enabled": False, "include": "./taskfiles/custom.yml"}
    assert run("validate-workflow", cwd=tmp_path).returncode == 0


def test_non_dev_refuses_explicit_tool_opt_ins(tmp_path):
    run("init-workflow", "--audience", "non-dev", cwd=tmp_path)
    for key in ("openpencil", "taskfile.enabled"):
        result = run("set-workflow", "--key", key, "--value", "true", cwd=tmp_path)
        assert result.returncode == 1
        assert "non-dev" in result.stderr
        assert "developer" in result.stderr
    data = read(tmp_path / "workflow.json")
    assert data["taskfile"]["enabled"] is False
    assert "openpencil" not in data


def test_validate_workflow_rejects_non_dev_with_enabled_tools(tmp_path):
    path = tmp_path / "workflow.json"
    path.write_text(
        json.dumps(
            {
                "schema_version": "1.0",
                "audience": "non-dev",
                "openpencil": True,
                "taskfile": {"enabled": True},
            }
        ),
        encoding="utf-8",
    )
    result = run("validate-workflow", cwd=tmp_path)
    assert result.returncode == 1
    assert "keeps openpencil off" in result.stderr
    assert "disables the task surface" in result.stderr


def test_set_workflow_audience_rejects_unknown_value(tmp_path):
    run("init-workflow", cwd=tmp_path)
    result = run("set-workflow", "--key", "audience", "--value", "consumer", cwd=tmp_path)
    assert result.returncode == 1
    assert "must be one of developer, non-dev" in result.stderr
    assert "audience" not in read(tmp_path / "workflow.json")


def test_taskfile_include_under_non_dev_stays_disabled(tmp_path):
    (tmp_path / "workflow.json").write_text(
        json.dumps({"schema_version": "1.0", "audience": "non-dev"}), encoding="utf-8"
    )
    result = run("set-workflow", "--key", "taskfile.include", "--value", "./taskfiles/custom.yml", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    data = read(tmp_path / "workflow.json")
    assert data["taskfile"] == {"enabled": False, "include": "./taskfiles/custom.yml"}


def test_switching_back_to_developer_keeps_conservative_posture_until_opted_in(tmp_path):
    run("init-workflow", cwd=tmp_path)
    assert run("set-workflow", "--key", "openpencil", "--value", "true", cwd=tmp_path).returncode == 0
    assert run("set-workflow", "--key", "audience", "--value", "non-dev", cwd=tmp_path).returncode == 0
    switched = run("set-workflow", "--key", "audience", "--value", "developer", cwd=tmp_path)
    assert switched.returncode == 0, switched.stderr
    data = read(tmp_path / "workflow.json")
    assert data["audience"] == "developer"
    assert data["openpencil"] is False
    assert data["taskfile"]["enabled"] is False
    assert run("set-workflow", "--key", "openpencil", "--value", "true", cwd=tmp_path).returncode == 0
    assert run("set-workflow", "--key", "taskfile.enabled", "--value", "true", cwd=tmp_path).returncode == 0
    assert read(tmp_path / "workflow.json")["taskfile"]["enabled"] is True
