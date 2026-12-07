"""Regression tests for `skills/conftest.py` - the hermetic-environment guard.

The guard exists because a skill test reached `gh`, passed on an authenticated
developer machine, and failed in CI for three consecutive pushes (retro
2026-12-07). These tests pin the guarantee that matters: a `gh` call from the
code path skills actually use (PowerShell) cannot reach the network, and no
credential survives into a test.
"""

from __future__ import annotations

import os
import subprocess


def test_tokens_are_absent_from_the_environment() -> None:
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN"):
        assert name not in os.environ, (
            f"{name} leaked into the test environment - a script would authenticate "
            "here and fail in CI"
        )


def test_powershell_gh_refuses_instead_of_calling_the_network() -> None:
    # Every skill script shells out through PowerShell, and PowerShell honours
    # PATHEXT, so the gh.cmd shim intercepts there. A raw POSIX-style exec from
    # Python bypasses a .cmd on Windows - that path still cannot authenticate,
    # because the fixture removed the tokens, so nothing reaches the API either
    # way.
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-Command", "gh api repos/arisng/github-copilot-fc/issue-types"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    combined = (result.stdout + result.stderr).lower()
    assert result.returncode != 0, "gh answered - the shim is not on PATH"
    assert "hermetic" in combined, (
        "the shim did not intercept: the real gh ran, so its answer depends on "
        f"this machine's credentials (got: {combined.strip()[:160]})"
    )
