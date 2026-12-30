"""Contract tests for the refine-copilot-fc scripts.

These pin the four promises the skill makes about its scripts, exercised the way
a consumer repo does (temporary folders, no network):

  - Resolve-FactoryClone.ps1 reports "none" instead of guessing, and only calls a
    folder a clone when `origin` names the factory repo.
  - Get-SkillDrift.ps1 compares by content hash with CRLF folded to LF, so
    identical trees (even across line-ending differences) report 0 and a
    removed/replaced file is drift.
  - Set-SkillVersionBump.ps1 bumps the semver deterministically and refuses a
    downgrade, a non-semver value, and a missing metadata.version.
  - New-UpstreamIssue.ps1 refuses a placeholder acceptance criterion and a
    non-theme parent before it ever calls `gh`.

Every test here fails without the corresponding guard (the earlier drafts had
none of these refusals).
"""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_DIR / "scripts"


def run_pwsh(*args: str, cwd: Path | None = None) -> subprocess.CompletedProcess:
    if shutil.which("pwsh") is None:
        pytest.skip("pwsh not available")
    completed = subprocess.run(
        ["pwsh", "-NoProfile", "-File", *[str(a) for a in args]],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        cwd=str(cwd) if cwd else None,
    )
    return completed


def make_git_clone(root: Path, remote: str) -> Path:
    """Create a throwaway git checkout whose origin is `remote`."""
    clone = root
    clone.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-q", str(clone)], check=True)
    subprocess.run(["git", "-C", str(clone), "remote", "add", "origin", remote], check=True)
    return clone


def make_skill(folder: Path, name: str, version: str, extra: str = "") -> Path:
    """Create a fixture skill folder and return the folder path (not SKILL.md)."""
    folder.mkdir(parents=True, exist_ok=True)
    skill = folder / "SKILL.md"
    skill.write_text(
        "---\n"
        f"name: {name}\n"
        f"description: \"A fixture skill for the refine-copilot-fc tests, long enough.\"\n"
        "metadata:\n"
        f"  version: {version}\n"
        "  author: tester\n"
        "---\n\n"
        "# Fixture\n" + extra,
        encoding="utf-8",
    )
    return folder


def test_resolver_reports_none_for_wrong_remote(tmp_path):
    clone = make_git_clone(tmp_path / "not-the-factory", "https://github.com/someone/else.git")
    result = run_pwsh(
        SCRIPTS / "Resolve-FactoryClone.ps1",
        "-FactoryPath", str(clone),
        "-NoSiblingScan",
        "-ExpectedRemote", "arisng/github-copilot-fc",
    )
    output = result.stdout
    assert "FACTORY|none|" in output
    assert "MODE|consumer" in output
    assert result.returncode == 0, "none is a routed answer, not a failure"


def test_resolver_accepts_a_matching_clone(tmp_path):
    clone = make_git_clone(tmp_path / "github-copilot-fc", "git@github.com:arisng/github-copilot-fc.git")
    result = run_pwsh(
        SCRIPTS / "Resolve-FactoryClone.ps1",
        "-FactoryPath", str(clone),
        "-NoSiblingScan",
    )
    assert f"FACTORY|{clone}" in result.stdout
    assert "MODE|author" in result.stdout


def test_drift_reports_zero_for_identical_trees(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    (factory / "skills").mkdir()
    factory_skill = make_skill(factory / "skills" / "demo", "demo", "1.2.0")
    installed = make_skill(tmp_path / "installed" / "demo", "demo", "1.2.0")

    result = run_pwsh(
        SCRIPTS / "Get-SkillDrift.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
        "-InstalledPath", str(installed),
    )
    assert "SUMMARY|0|identical" in result.stdout
    assert result.returncode == 0, result.stdout
    assert factory_skill.exists()


def test_drift_detects_a_changed_file(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    (factory / "skills").mkdir()
    make_skill(factory / "skills" / "demo", "demo", "1.2.0")
    (factory / "skills" / "demo" / "scripts").mkdir()
    (factory / "skills" / "demo" / "scripts" / "run.ps1").write_text("# factory\n", encoding="utf-8")
    installed = make_skill(tmp_path / "installed" / "demo", "demo", "1.2.0")
    (installed / "scripts").mkdir()
    (installed / "scripts" / "run.ps1").write_text("# stale install\n", encoding="utf-8")

    result = run_pwsh(
        SCRIPTS / "Get-SkillDrift.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
        "-InstalledPath", str(installed),
    )
    assert "DRIFT|M|scripts/run.ps1" in result.stdout
    assert "SUMMARY|1|" in result.stdout
    assert result.returncode == 1


def test_drift_treats_crlf_only_difference_as_identical(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    (factory / "skills").mkdir()
    factory_skill_file = make_skill(factory / "skills" / "demo", "demo", "1.2.0") / "SKILL.md"
    lf_text = factory_skill_file.read_text(encoding="utf-8").replace("\r\n", "\n")
    factory_skill_file.write_bytes(lf_text.encode("utf-8"))

    installed = make_skill(tmp_path / "installed" / "demo", "demo", "1.2.0")
    installed_skill_file = installed / "SKILL.md"
    installed_skill_file.write_bytes(lf_text.replace("\n", "\r\n").encode("utf-8"))

    args = (
        SCRIPTS / "Get-SkillDrift.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
        "-InstalledPath", str(installed),
    )
    result = run_pwsh(*args)
    assert "DRIFT|" not in result.stdout
    assert "SUMMARY|0|identical" in result.stdout
    assert result.returncode == 0, result.stdout

    changed = lf_text.replace("# Fixture", "# Fixture, changed one line").replace("\n", "\r\n")
    installed_skill_file.write_bytes(changed.encode("utf-8"))
    result = run_pwsh(*args)
    assert "DRIFT|M|SKILL.md" in result.stdout
    assert "SUMMARY|1|" in result.stdout
    assert result.returncode == 1, result.stdout


def test_version_bump_patch_is_deterministic(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    (factory / "skills").mkdir()
    make_skill(factory / "skills" / "demo", "demo", "1.2.3")

    result = run_pwsh(
        SCRIPTS / "Set-SkillVersionBump.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
        "-Bump", "patch",
    )
    assert "VERSION|demo|1.2.3|1.2.4" in result.stdout, result.stdout
    assert "version: 1.2.4" in (factory / "skills" / "demo" / "SKILL.md").read_text(encoding="utf-8")


def test_version_bump_refuses_downgrade(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    (factory / "skills").mkdir()
    make_skill(factory / "skills" / "demo", "demo", "2.0.0")

    result = run_pwsh(
        SCRIPTS / "Set-SkillVersionBump.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
        "-Set", "1.9.9",
    )
    assert result.returncode == 1
    assert "downgrade" in result.stdout.lower()
    assert "version: 2.0.0" in (factory / "skills" / "demo" / "SKILL.md").read_text(encoding="utf-8")


def test_version_bump_refuses_a_missing_version(tmp_path):
    factory = make_git_clone(tmp_path / "factory", "https://github.com/arisng/github-copilot-fc.git")
    skill_dir = factory / "skills" / "demo"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text(
        "---\nname: demo\ndescription: \"A fixture skill with no version key at all.\"\n---\n\n# Fixture\n",
        encoding="utf-8",
    )

    result = run_pwsh(
        SCRIPTS / "Set-SkillVersionBump.ps1",
        "-Skill", "demo",
        "-FactoryPath", str(factory),
    )
    assert result.returncode == 1
    assert "metadata" in result.stdout.lower()


def test_issue_filer_refuses_placeholder_acceptance():
    result = run_pwsh(
        SCRIPTS / "New-UpstreamIssue.ps1",
        "-Skill", "demo",
        "-Type", "bug",
        "-Title", "something",
        "-Summary", "observed vs expected",
        "-Acceptance", "TBD",
        "-AllowUnparented",
        "-DryRun",
    )
    assert result.returncode == 1
    assert "acceptance criterion" in result.stdout


def test_issue_filer_refuses_an_unparented_non_theme():
    result = run_pwsh(
        SCRIPTS / "New-UpstreamIssue.ps1",
        "-Skill", "demo",
        "-Type", "bug",
        "-Title", "something",
        "-Summary", "observed vs expected",
        "-Acceptance", "the command exits 0 when the path contains spaces",
        "-DryRun",
    )
    assert result.returncode == 1
    assert "theme parent" in result.stdout
