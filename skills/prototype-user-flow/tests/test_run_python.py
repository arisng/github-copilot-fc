"""Tests for assets/run-python.mjs: the platform-ordered Python launcher.

Fake `python`/`python3` executables on PATH record which launcher was chosen,
so the tests pin the platform preference order and the fallback without
depending on the Python installations of the machine.
"""

import os
import shutil
import subprocess
from pathlib import Path

import pytest

HELPER = Path(__file__).resolve().parent.parent / "assets" / "run-python.mjs"

pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is not on PATH")


def _install_python(bin_dir: Path, name: str, exit_code: int = 0) -> None:
    bin_dir.mkdir(exist_ok=True)
    if os.name == "nt":
        body = (
            "@echo off\r\n"
            'if "%~1"=="--version" exit /b 0\r\n'
            f"echo {name}-run %*\r\n"
            f"exit /b {exit_code}\r\n"
        )
        (bin_dir / f"{name}.cmd").write_text(body, encoding="utf-8")
    else:
        body = (
            "#!/bin/sh\n"
            'if [ "$1" = "--version" ]; then exit 0; fi\n'
            f'echo {name}-run "$@"\n'
            f"exit {exit_code}\n"
        )
        runner = bin_dir / name
        runner.write_text(body, encoding="utf-8")
        runner.chmod(0o755)


def _run(tmp_path: Path, *args: str, candidates: tuple[str, ...] | None = None, exit_code: int = 0):
    bin_dir = tmp_path / "bin"
    if bin_dir.exists():
        shutil.rmtree(bin_dir)
    for name in candidates if candidates is not None else ("python3", "python"):
        _install_python(bin_dir, name, exit_code)

    env = os.environ.copy()
    path_key = next((key for key in env if key.upper() == "PATH"), "PATH")
    node_bin = Path(shutil.which("node")).resolve().parent
    env[path_key] = os.pathsep.join([str(bin_dir), str(node_bin)])
    return subprocess.run(
        ["node", str(HELPER), *args],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )


def _plain(output: str) -> str:
    return output.replace('"', "")


def test_prefers_python3_on_posix_and_python_on_windows(tmp_path):
    expected = "python" if os.name == "nt" else "python3"
    result = _run(tmp_path, "script.py", "--check")
    assert result.returncode == 0, result.stderr
    assert f"{expected}-run script.py --check" in _plain(result.stdout)


def test_falls_back_to_the_second_candidate(tmp_path):
    if os.name == "nt":
        result = _run(tmp_path, "script.py", candidates=("python3",))
        expected = "python3"
    else:
        result = _run(tmp_path, "script.py", candidates=("python",))
        expected = "python"
    assert result.returncode == 0, result.stderr
    assert f"{expected}-run script.py" in _plain(result.stdout)


def test_propagates_the_script_exit_code(tmp_path):
    result = _run(tmp_path, "script.py", exit_code=7)
    assert result.returncode == 7
    assert "script.py" in _plain(result.stdout)


def test_missing_script_argument_exits_two_with_usage(tmp_path):
    result = _run(tmp_path, candidates=())
    assert result.returncode == 2
    assert "Usage: node tools/run-python.mjs <script> [args...]" in result.stderr
