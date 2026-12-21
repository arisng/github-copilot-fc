"""Tests for the workspace manifest and the design_system binding.

`prototypes/manifest.json` declares the single-app/multi-app layout, and the
`design_system` block in flows.json records the mifi lock binding. Both are
validated by manifest_cli.py; these tests pin the shapes and the refusals.
"""

import hashlib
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


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data), encoding="utf-8")


def base_flows():
    return {
        "schema_version": "1.0",
        "title": "T",
        "fidelity": "mifi",
        "viewport": "responsive",
        "roles": [],
        "flows": [],
        "pages": [],
        "screens": [],
        "screen_variants": [],
        "components": [],
        "component_variants": [],
        "transitions": [],
    }


def test_absent_workspace_manifest_passes(tmp_path):
    (tmp_path / "prototypes").mkdir()
    result = run("validate-workspace", "--root", "prototypes", cwd=tmp_path)
    assert result.returncode == 0, result.stderr
    assert "no manifest.json" in result.stdout


def test_multi_app_manifest_requires_declared_folders_and_flows(tmp_path):
    root = tmp_path / "prototypes"
    write_json(
        root / "manifest.json",
        {
            "schema_version": "1.0",
            "layout": "multi-app",
            "apps": [{"slug": "playground-lifeline-v2", "name": "Lifeline V2"}],
        },
    )
    missing = run("validate-workspace", "--root", "prototypes", cwd=tmp_path)
    assert missing.returncode == 1
    assert "folder is missing" in missing.stderr

    write_json(root / "playground-lifeline-v2" / "flows.json", base_flows())
    assert run("validate-workspace", "--root", "prototypes", cwd=tmp_path).returncode == 0

    # An undeclared app folder holding a flows.json is reported.
    write_json(root / "stray-app" / "flows.json", base_flows())
    undeclared = run("validate-workspace", "--root", "prototypes", cwd=tmp_path)
    assert undeclared.returncode == 1
    assert "undeclared app folder 'stray-app'" in undeclared.stderr


def test_workspace_manifest_refuses_bad_shape(tmp_path):
    path = tmp_path / "manifest.json"
    write_json(
        path,
        {
            "schema_version": "1.0",
            "layout": "multi-app",
            "apps": [
                {"slug": "Bad_Slug", "name": "Bad"},
                {"slug": "ok", "name": ""},
                {"slug": "ok", "name": "Dup", "path": "../outside"},
            ],
        },
    )
    result = run("validate-workspace", "--file", str(path), cwd=tmp_path)
    assert result.returncode == 1
    assert "kebab-case" in result.stderr
    assert "name" in result.stderr
    assert "Duplicate app slug" in result.stderr
    assert "stay inside" in result.stderr


def test_set_design_system_computes_hash_and_validates(tmp_path):
    flows = tmp_path / "flows.json"
    write_json(flows, base_flows())
    tokens = tmp_path / "design-system" / "app" / "variant" / "tokens.json"
    tokens.parent.mkdir(parents=True)
    tokens.write_text('{"color": {}}', encoding="utf-8")

    result = run(
        "set-design-system",
        "--file",
        str(flows),
        "--app",
        "Playground.Lifeline.V2",
        "--app-slug",
        "playground-lifeline-v2",
        "--variant",
        "lifeline-v2",
        "--baseline",
        "design-system/playground-lifeline-v2/lifeline-v2/MASTER.md",
        "--tokens",
        "design-system/app/variant/tokens.json",
        "--fidelity",
        "mifi",
        cwd=tmp_path,
    )
    assert result.returncode == 0, result.stderr
    block = read(flows)["design_system"]
    assert block["tokensSha256"] == hashlib.sha256(tokens.read_bytes()).hexdigest()
    assert block["appSlug"] == "playground-lifeline-v2"
    assert run("validate", "--file", str(flows), cwd=tmp_path).returncode == 0


def test_set_design_system_refuses_missing_tokens_file(tmp_path):
    flows = tmp_path / "flows.json"
    write_json(flows, base_flows())
    result = run(
        "set-design-system",
        "--file",
        str(flows),
        "--app",
        "A",
        "--app-slug",
        "a",
        "--variant",
        "v",
        "--baseline",
        "design-system/a/v/MASTER.md",
        "--tokens",
        "design-system/a/v/tokens.json",
        cwd=tmp_path,
    )
    assert result.returncode == 1
    assert "Tokens file not found" in result.stderr


def test_validate_rejects_malformed_design_system_block(tmp_path):
    flows = tmp_path / "flows.json"
    data = base_flows()
    data["design_system"] = {
        "app": "A",
        "appSlug": "a",
        "variant": "v",
        "baseline": "/abs/MASTER.md",
        "tokens": "design-system/a/v/tokens.json",
        "tokensSha256": "not-a-hash",
        "fidelity": "lofi",
        "extra": 1,
    }
    write_json(flows, data)
    result = run("validate", "--file", str(flows), cwd=tmp_path)
    assert result.returncode == 1
    assert "64 lowercase hex" in result.stderr
    assert "fidelity" in result.stderr
    assert "repo-relative" in result.stderr
    assert "unknown field" in result.stderr
