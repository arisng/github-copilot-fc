"""Hermetic environment for every skill test suite.

The skill tests run in two lanes: a developer machine and the `ci` workflow.
They disagreed on one thing - credentials. A local `gh` is authenticated, so a
test whose script reached `gh` passed here; the runner has no `GH_TOKEN`, so the
same test failed there and `main` stayed red for three pushes (retro 2026-12-07).

This conftest makes the local lane look like the runner: no token, no stored
config, and a `gh` on PATH that refuses instead of reaching the network. A test
that needs `gh` provides its own shim on PATH (see issue-tracking's
`make_gh_shim`) and prepends it, so that seam keeps working.

Tests that genuinely need the network are the exception, not the default; opt
out per run with SKILL_TESTS_ALLOW_GH=1.
"""

from __future__ import annotations

import os
import stat
import sys
from pathlib import Path

import pytest

SHIM_MESSAGE = (
    "gh is unavailable in skill tests: this suite is hermetic (no network, no "
    "credentials). Use the script's own fixture seam (for example -FromJson) or "
    "install a local gh shim on PATH. Set SKILL_TESTS_ALLOW_GH=1 to run against "
    "the real CLI."
)


def _write_gh_shim(shim_dir: Path) -> None:
    """A `gh` that fails loudly. Windows resolves gh.cmd via PATHEXT."""
    script = shim_dir / "gh_shim.py"
    script.write_text(
        "import sys\n"
        f"print({SHIM_MESSAGE!r}, file=sys.stderr)\n"
        "sys.exit(1)\n",
        encoding="utf-8",
    )
    exe = sys.executable.replace("%", "%%")
    (shim_dir / "gh.cmd").write_text(
        f'@echo off\r\n"{exe}" "{script}" %*\r\n', encoding="utf-8"
    )
    sh = shim_dir / "gh"
    sh.write_text(f'#!/bin/sh\nexec "{exe}" "{script}" "$@"\n', encoding="utf-8")
    os.chmod(sh, sh.stat().st_mode | stat.S_IEXEC | stat.S_IXGRP | stat.S_IXOTH)


@pytest.fixture(scope="session", autouse=True)
def hermetic_gh(tmp_path_factory: pytest.TempPathFactory) -> None:
    if os.environ.get("SKILL_TESTS_ALLOW_GH") == "1":
        return

    scratch = tmp_path_factory.mktemp("hermetic-gh")
    config_dir = scratch / "gh-config"
    config_dir.mkdir()
    shim_dir = scratch / "gh-shim"
    shim_dir.mkdir()
    _write_gh_shim(shim_dir)

    os.environ["GH_CONFIG_DIR"] = str(config_dir)
    os.environ["GH_PROMPT_DISABLED"] = "1"
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN"):
        os.environ.pop(name, None)
    os.environ["PATH"] = str(shim_dir) + os.pathsep + os.environ.get("PATH", "")
