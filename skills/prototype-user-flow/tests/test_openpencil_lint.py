"""Tests for assets/openpencil-lint.mjs: the cross-platform OpenPencil lint runner.

A fake `openpencil` executable on PATH returns a canned JSON report, so the
tests pin the reporting, aggregation, strict-mode exit code, and the
nothing-to-lint exit code without needing OpenPencil installed.
"""

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

HELPER = Path(__file__).resolve().parent.parent / "assets" / "openpencil-lint.mjs"

pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is not on PATH")


def _install_fake_openpencil(bin_dir: Path, report: dict) -> None:
    bin_dir.mkdir(exist_ok=True)
    script = bin_dir / "fake-openpencil.mjs"
    script.write_text(
        f"const report = {json.dumps(report)};\nconsole.log(JSON.stringify(report));\n",
        encoding="utf-8",
    )
    if os.name == "nt":
        (bin_dir / "openpencil.cmd").write_text(
            f'@echo off\r\nnode "{script}" %*\r\n',
            encoding="utf-8",
        )
    else:
        runner = bin_dir / "openpencil"
        runner.write_text(f'#!/bin/sh\nexec node "{script}" "$@"\n', encoding="utf-8")
        runner.chmod(0o755)


def _run(tmp_path: Path, *args: str, report: dict | None = None) -> subprocess.CompletedProcess:
    bin_dir = tmp_path / "bin"
    _install_fake_openpencil(bin_dir, report or {"errorCount": 0, "messages": []})
    runner = tmp_path / "tools" / "openpencil-lint.mjs"
    runner.parent.mkdir(exist_ok=True)
    shutil.copyfile(HELPER, runner)

    env = os.environ.copy()
    path_key = next((key for key in env if key.upper() == "PATH"), "PATH")
    env[path_key] = str(bin_dir) + os.pathsep + env.get(path_key, "")
    return subprocess.run(
        ["node", str(runner), *args],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )


def _write_docs(tmp_path: Path, *names: str) -> None:
    docs = tmp_path / ".openpencil"
    docs.mkdir(exist_ok=True)
    for name in names:
        (docs / name).write_bytes(b"fig")


def test_no_documents_exits_two_with_guidance(tmp_path):
    result = _run(tmp_path)
    assert result.returncode == 2
    assert "No OpenPencil documents in .openpencil/." in result.stdout


def test_reports_grouped_errors_and_only_fails_in_strict_mode(tmp_path):
    _write_docs(tmp_path, "sample.fig")
    report = {
        "errorCount": 3,
        "messages": [
            {"severity": "error", "ruleId": "contrast", "nodePath": ["page", "frame", "button"], "message": "Fix contrast"},
            {"severity": "error", "ruleId": "contrast", "nodePath": ["page", "frame", "button"], "message": "Fix contrast"},
            {"severity": "error", "ruleId": "touch-target", "nodePath": ["page", "frame", "icon"], "message": "Enlarge target"},
            {"severity": "warning", "ruleId": "other", "nodePath": ["page"], "message": "Ignore me"},
        ],
    }

    result = _run(tmp_path, report=report)
    assert result.returncode == 0, result.stderr
    assert "sample" in result.stdout
    assert "errors=3" in result.stdout
    assert "2x contrast :: frame/button | Fix contrast" in result.stdout
    assert "1x touch-target :: frame/icon | Enlarge target" in result.stdout
    assert result.stdout.index("2x contrast") < result.stdout.index("1x touch-target")
    assert "Ignore me" not in result.stdout
    assert "TOTAL accessibility errors: 3" in result.stdout

    strict = _run(tmp_path, "--strict", report=report)
    assert strict.returncode == 1


def test_strict_passes_when_every_document_is_clean(tmp_path):
    _write_docs(tmp_path, "clean.fig")
    result = _run(tmp_path, "--strict", report={"errorCount": 0, "messages": []})
    assert result.returncode == 0, result.stderr
    assert "clean" in result.stdout
    assert "TOTAL accessibility errors: 0" in result.stdout


def test_lints_every_document_in_name_order_and_sums_errors(tmp_path):
    _write_docs(tmp_path, "beta.fig", "alpha.fig")
    report = {"errorCount": 1, "messages": []}
    result = _run(tmp_path, report=report)
    assert result.returncode == 0, result.stderr
    assert result.stdout.index("alpha") < result.stdout.index("beta")
    assert "TOTAL accessibility errors: 2" in result.stdout
