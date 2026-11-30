"""Tests for the drift check (--check-drift on the validator).

The defect this guards: an installed gate carries no version string and no
self-check, so a repo can run a copy months behind the source and never say
so. The check compares two regions:

  1. validate_frontmatter.py  - pure bytes against the installed standard.
  2. check_skill_version_bump.py - engine only, with SKILLS_DIR_CANDIDATES
     neutralised, because that single tuple legitimately carries the repo's
     skill-folder depth.

Run with: python3 -m pytest skills -q
"""

import importlib.util
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
VALIDATOR = SKILL_DIR / "scripts" / "validate_frontmatter.py"
BUMP = SKILL_DIR / "scripts" / "check_skill_version_bump.py"


def _load(path: Path, name: str):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


V = _load(VALIDATOR, "validator_asset")


def _make_repo(tmp_path: Path, skills_at: str) -> Path:
    repo = tmp_path / "repo"
    (repo / skills_at / "demo-skill").mkdir(parents=True)
    (repo / "schemas").mkdir()
    canonical = Path(__file__).resolve().parents[3] / "schemas" / "skill.schema.json"
    shutil.copy(canonical, repo / "schemas" / "skill.schema.json")
    scripts = repo / "scripts"
    scripts.mkdir()
    shutil.copy(VALIDATOR, scripts / "validate_skill_frontmatter.py")
    shutil.copy(BUMP, scripts / "check_skill_version_bump.py")
    return repo


def _run(repo: Path) -> tuple[int, str]:
    result = subprocess.run(
        [sys.executable, str(repo / "scripts" / "validate_skill_frontmatter.py"),
         "--root", str(repo), "--check-drift"],
        capture_output=True, text=True, encoding="utf-8",
    )
    return result.returncode, result.stdout + result.stderr


def _install(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Point ~ at a temp home holding the installed standard's scripts/."""
    home = tmp_path / "home"
    installed = home / ".agents" / "skills" / "skill-lint-setup" / "scripts"
    installed.mkdir(parents=True)
    shutil.copy(VALIDATOR, installed / "validate_frontmatter.py")
    shutil.copy(BUMP, installed / "check_skill_version_bump.py")
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    return installed


def test_matching_copy_is_green(tmp_path, monkeypatch) -> None:
    _install(tmp_path, monkeypatch)
    repo = _make_repo(tmp_path, ".github/skills")
    code, out = _run(repo)
    assert code == 0, out
    assert "check_drift: green" in out


def test_trimmed_skills_tuple_is_not_drift(tmp_path, monkeypatch) -> None:
    """Trimming SKILLS_DIR_CANDIDATES to the repo's layout is supported."""
    _install(tmp_path, monkeypatch)
    repo = _make_repo(tmp_path, ".github/skills")
    bump = repo / "scripts" / "check_skill_version_bump.py"
    text = bump.read_text(encoding="utf-8")
    trimmed = text.replace(
        'SKILLS_DIR_CANDIDATES: tuple[tuple[str, ...], ...] = (\n'
        '    ("skills",),\n'
        '    (".github", "skills"),\n'
        ')',
        'SKILLS_DIR_CANDIDATES: tuple[tuple[str, ...], ...] = (\n'
        '    (".github", "skills"),\n'
        ')',
    )
    assert trimmed != text, "fixture did not locate the candidate tuple"
    bump.write_text(trimmed, encoding="utf-8")
    code, out = _run(repo)
    assert code == 0, out


def test_engine_change_is_drift(tmp_path, monkeypatch) -> None:
    """A real behavioural edit to the bump gate is reported."""
    _install(tmp_path, monkeypatch)
    repo = _make_repo(tmp_path, ".github/skills")
    bump = repo / "scripts" / "check_skill_version_bump.py"
    text = bump.read_text(encoding="utf-8")
    assert "def _suggest(" in text
    bump.write_text(
        text.replace("def _suggest(", "def _suggest_locally_edited("), encoding="utf-8"
    )
    code, out = _run(repo)
    assert code == 3, out
    assert "engine differs" in out


def test_stale_validator_is_drift(tmp_path, monkeypatch) -> None:
    _install(tmp_path, monkeypatch)
    repo = _make_repo(tmp_path, ".github/skills")
    validator = repo / "scripts" / "validate_skill_frontmatter.py"
    validator.write_text(
        validator.read_text(encoding="utf-8") + "\n# local edit\n", encoding="utf-8"
    )
    code, out = _run(repo)
    assert code == 3, out
    assert "differs from" in out


def test_missing_install_is_config_error(tmp_path, monkeypatch) -> None:
    home = tmp_path / "empty-home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    repo = _make_repo(tmp_path, ".github/skills")
    code, out = _run(repo)
    assert code == 2, out
    assert "npx skills add" in out


def test_normalized_engine_neutralizes_candidate_tuple() -> None:
    """The neutraliser must drop the tuple body and keep everything else."""
    one = V._normalized_engine(BUMP)
    assert any(line == "<SKILLS_DIR_CANDIDATES>" for line in one)
    assert not any('(".github", "skills")' in line for line in one)
    assert any("def _suggest(" in line for line in one)


def test_discover_skills_dir_prefers_folder_with_skills(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    (repo / "skills").mkdir(parents=True)
    (repo / ".github" / "skills" / "s1").mkdir(parents=True)
    (repo / ".github" / "skills" / "s1" / "SKILL.md").write_text("---\n", encoding="utf-8")
    found = V.discover_skills_dir(repo)
    assert found == (repo / ".github" / "skills")


def test_discover_skills_dir_none_when_absent(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    repo.mkdir()
    assert V.discover_skills_dir(repo) is None


def test_drift_exit_code_is_distinct_from_validation_failure(
    tmp_path, monkeypatch
) -> None:
    """Drift must be exit 3, not 1.

    Drift and a frontmatter violation are different failures needing different
    fixes, so a caller scripting the gate must be able to tell them apart. The
    docstring promised 3 while the code returned 1 once; this pins the contract.
    """
    _install(tmp_path, monkeypatch)
    repo = _make_repo(tmp_path, ".github/skills")
    validator = repo / "scripts" / "validate_skill_frontmatter.py"
    validator.write_text(
        validator.read_text(encoding="utf-8") + "\n# local edit\n", encoding="utf-8"
    )
    code, out = _run(repo)
    assert code == 3, out
    assert code != 1
    assert "drifted" in out


def test_drift_exit_code_3_is_documented() -> None:
    """The docstring is the contract callers read; keep it truthful."""
    text = VALIDATOR.read_text(encoding="utf-8")
    assert "3 drift reported by --check-drift" in text