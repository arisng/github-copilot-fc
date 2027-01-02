"""End-to-end tests for issue-tracker-init.ps1's GitHub tree fields.

The manifest writer must know every key the schema documents (sketch v6
section 1.1): -Apply -Force used to silently strip keys it did not emit
(proven in critique section A5), and it actively refused -TreeFile for
tracker github. These tests exercise the contract the way a consumer repo
does: copy the skill into a temp dir, run issue-tracker-init.ps1 from a
throwaway repo, assert exit codes, messages, and the written JSON.

issueQuery validation is delegated to scripts/query-composition-lib.ps1
(dot-sourced by the writer) - these tests pin the integration, not the
library's full reject list (covered by test_query_composition.py).

Origin: FLEET TASK F4 (2026-11-21), sketch v6 sections 1.1/1.2/7 and
critique section A5.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]

GITHUB_BASE = ("-Apply", "-Tracker", "github", "-Repo", "owner/name")
VALID_QUERY = "label:area/* milestone:v2 -label:spam sort:updated-desc"
FULL_ARGS = GITHUB_BASE + (
    "-TreeFile",
    ".issues/gh-tree.md",
    "-TreeMaxIssues",
    "500",
    "-TreeLookbackDays",
    "90",
    "-TreeIncludeClosed:$false",
    "-TreeMinPriority",
    "P2",
    "-TreeFreshnessHours",
    "12",
    "-IssueQuery",
    VALID_QUERY,
)
NEW_KEYS = {
    "treeSource",
    "treeFile",
    "treeMaxIssues",
    "treeLookbackDays",
    "treeIncludeClosed",
    "treeMinPriority",
    "treeFreshnessHours",
    "issueQuery",
}
# treeFile predates this change (local-markdown default) - only these are new.
GITHUB_ONLY_KEYS = NEW_KEYS - {"treeFile"}


@pytest.fixture(scope="session")
def pwsh_exe() -> str:
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("pwsh not on PATH (skill scripts are PowerShell)")
    return exe


def run_script(pwsh: str, script: Path, args: tuple, cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [pwsh, "-NoProfile", "-File", str(script), *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )


@pytest.fixture
def env(tmp_path: Path, pwsh_exe: str) -> SimpleNamespace:
    """A consumer-style install: the skill copied beside an empty repo."""
    skill = tmp_path / "skill"
    shutil.copytree(SKILL_DIR, skill)
    repo = tmp_path / "repo"
    repo.mkdir()

    def run(*args: str) -> subprocess.CompletedProcess:
        return run_script(pwsh_exe, skill / "scripts" / "issue-tracker-init.ps1", args, repo)

    ns = SimpleNamespace(run=run, repo=repo, manifest=repo / ".issues" / "issue-tracker.json")

    def read() -> dict:
        return json.loads(ns.manifest.read_text(encoding="utf-8"))

    ns.read = read
    return ns


def test_github_apply_writes_all_new_keys(env: SimpleNamespace) -> None:
    out = env.run(*FULL_ARGS)
    assert out.returncode == 0, out.stdout + out.stderr
    m = env.read()
    assert m["tracker"] == "github"
    assert m["repo"] == "owner/name"
    assert m["treeSource"] == "github"
    assert m["treeFile"] == ".issues/gh-tree.md"
    assert m["treeMaxIssues"] == 500
    assert m["treeLookbackDays"] == 90
    assert m["treeIncludeClosed"] is False  # JSON boolean, not "false"
    assert m["treeMinPriority"] == "P2"
    assert m["treeFreshnessHours"] == 12
    assert m["issueQuery"] == VALID_QUERY
    # Canonical order starts: identity, then tree config.
    assert list(m)[:4] == ["schemaVersion", "tracker", "treeSource", "treeFile"]


def test_writer_emits_schema_version_2(env: SimpleNamespace) -> None:
    # ADR-0001 (theme-as-issue) is a breaking schema change, so the writer must
    # emit the bumped generation - the claim and the code drifted once.
    out = env.run(*GITHUB_BASE)
    assert out.returncode == 0, out.stdout + out.stderr
    assert env.read()["schemaVersion"] == 2


def test_force_upgrades_a_v1_manifest_in_place(env: SimpleNamespace) -> None:
    # A pre-theme-as-issue manifest keeps routing (readers ignore/accept v1),
    # and the next -Apply rewrites it to the current generation instead of
    # preserving the stale number.
    env.manifest.parent.mkdir(parents=True)
    env.manifest.write_text(
        json.dumps({"schemaVersion": 1, "tracker": "github", "repo": "owner/name"}),
        encoding="utf-8",
    )
    out = env.run(*GITHUB_BASE, "-Force")
    assert out.returncode == 0, out.stdout + out.stderr
    assert env.read()["schemaVersion"] == 2


def test_force_rewrite_preserves_new_keys(env: SimpleNamespace) -> None:
    # The A5 regression: a -Force rewrite must not strip keys the writer now
    # knows - same arguments in, byte-identical manifest out.
    first = env.run(*FULL_ARGS)
    assert first.returncode == 0, first.stdout + first.stderr
    before = env.read()
    second = env.run(*FULL_ARGS, "-Force")
    assert second.returncode == 0, second.stdout + second.stderr
    after = env.read()
    assert after == before
    for key in NEW_KEYS:
        assert key in after, f"-Force stripped {key}"
    assert after["treeMaxIssues"] == 500
    assert after["issueQuery"] == VALID_QUERY


def test_minimal_force_rewrite_keeps_a5_keys(env: SimpleNamespace) -> None:
    # Critique A5's literal BEFORE manifest, rewritten with minimal arguments:
    # treeSource and the defaulted limits must survive (the writer emits them
    # even when the flags are absent).
    env.manifest.parent.mkdir(parents=True)
    env.manifest.write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "tracker": "github",
                "repo": "owner/name",
                "treeSource": "github",
                "treeMaxIssues": 300,
                "treeLookbackDays": 365,
            }
        ),
        encoding="utf-8",
    )
    out = env.run(*GITHUB_BASE, "-Force")
    assert out.returncode == 0, out.stdout + out.stderr
    m = env.read()
    assert m["treeSource"] == "github"
    assert m["treeMaxIssues"] == 300
    assert m["treeLookbackDays"] == 365
    assert m["treeIncludeClosed"] is True
    assert m["repo"] == "owner/name"


@pytest.mark.parametrize(
    ("query", "needle"),
    [
        ('label:"unbalanced', "unbalanced double quotes"),
        ("is:pr", "is:pr cannot be used"),
        ("repo:x/y", "repo: is not allowed"),
        ("", "issueQuery must not be empty"),
    ],
    ids=["unbalanced-quote", "is-pr", "repo", "empty"],
)
def test_invalid_issue_query_rejected(env: SimpleNamespace, query: str, needle: str) -> None:
    out = env.run(*GITHUB_BASE, "-IssueQuery", query)
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout
    assert not env.manifest.exists(), "a rejected query must not write a manifest"


def test_sort_qualifier_accepted(env: SimpleNamespace) -> None:
    # sort: is a supported qualifier (lib contract) - selection semantics.
    out = env.run(*GITHUB_BASE, "-IssueQuery", "sort:updated-desc")
    assert out.returncode == 0, out.stdout + out.stderr
    assert env.read()["issueQuery"] == "sort:updated-desc"


def test_azure_devops_rejects_tree_file_and_issue_query(env: SimpleNamespace) -> None:
    out = env.run(
        "-Apply",
        "-Tracker",
        "azure-devops",
        "-Org",
        "org",
        "-Project",
        "project",
        "-TreeFile",
        ".issues/t.md",
        "-IssueQuery",
        "label:bug",
    )
    assert out.returncode == 1, out.stdout + out.stderr
    assert "treeFile" in out.stdout and "only applies" in out.stdout, out.stdout
    assert "issueQuery" in out.stdout and "only applies" in out.stdout, out.stdout
    assert not env.manifest.exists()


def test_local_markdown_path_unchanged(env: SimpleNamespace) -> None:
    out = env.run("-Apply", "-Tracker", "local-markdown")
    assert out.returncode == 0, out.stdout + out.stderr
    assert "wrote .issues/issue-tracker.json (tracker=local-markdown, store=.issues)" in out.stdout
    m = env.read()
    assert m["tracker"] == "local-markdown"
    assert m["issuesDir"] == ".issues"
    assert m["archiveDir"] == ".issues/archived"
    assert m["treeFile"] == ".issues/tree.md"
    assert GITHUB_ONLY_KEYS.isdisjoint(m), "local-markdown gained github-only keys"


@pytest.mark.parametrize(
    ("flag", "value", "needle"),
    [
        ("-TreeSource", "gitlab", "treeSource"),
        ("-TreeMaxIssues", "0", "positive integer"),
        ("-TreeLookbackDays", "0", "positive integer"),
        ("-TreeFreshnessHours", "0", "positive integer"),
    ],
    ids=["tree-source-enum", "max-issues", "lookback", "freshness"],
)
def test_option_value_validation(
    env: SimpleNamespace, flag: str, value: str, needle: str
) -> None:
    out = env.run(*GITHUB_BASE, flag, value)
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout
    assert not env.manifest.exists()


# --- pre-epoch lookback guard (references/manifest-schema.md) ----------------

# A gh shim that ONLY records argv: if either guard below ever lets a run
# reach gh, the log proves it (the sync test asserts it stays empty).
GH_LOGGING_SHIM = r'''
import json, os, sys

log = os.environ.get("GH_SHIM_LOG")
if log:
    with open(log, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(sys.argv[1:]) + "\n")
sys.stdout.write("[]")
'''


def test_absurd_lookback_is_refused_at_apply(env: SimpleNamespace) -> None:
    # GitHub's issue search silently returns 0 rows for a created:>= anchor
    # before the Unix epoch - -Apply must refuse the flag with the safe value
    # instead of writing a manifest that syncs to an empty-but-valid tree.
    out = env.run(*GITHUB_BASE, "-TreeLookbackDays", "36500")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "-TreeLookbackDays" in out.stdout, out.stdout
    assert "1971-01-01" in out.stdout, out.stdout
    assert "-TreeLookbackDays <=" in out.stdout, out.stdout  # safe value named
    assert not env.manifest.exists()


def test_sync_refuses_pre_epoch_lookback_before_any_gh_call(
    tmp_path: Path, pwsh_exe: str
) -> None:
    # Offline fail-closed: the sync guard must fire BEFORE the first gh call,
    # so a manifest with an absurd treeLookbackDays exits 1 with the fix and
    # the gh shim log never gets a line (a silent network fetch here is
    # exactly the pre-epoch failure mode being guarded against).
    skill = tmp_path / "skill"
    shutil.copytree(SKILL_DIR, skill)

    shim_dir = tmp_path / "gh-shim"
    shim_dir.mkdir()
    shim_py = shim_dir / "gh_shim.py"
    shim_py.write_text(GH_LOGGING_SHIM, encoding="utf-8")
    exe = sys.executable.replace("%", "%%")
    # Windows resolves gh via PATHEXT -> gh.cmd; POSIX uses the sh script.
    (shim_dir / "gh.cmd").write_text(
        f'@echo off\r\n"{exe}" "{shim_py}" %*\r\n', encoding="utf-8"
    )
    sh = shim_dir / "gh"
    sh.write_text(f'#!/bin/sh\nexec "{exe}" "{shim_py}" "$@"\n', encoding="utf-8")
    os.chmod(sh, 0o755)
    log = tmp_path / "gh.log"

    repo = tmp_path / "repo"
    (repo / ".issues").mkdir(parents=True)
    (repo / ".issues" / "issue-tracker.json").write_text(
        json.dumps(
            {
                "schemaVersion": 2,
                "tracker": "github",
                "treeSource": "github",
                "repo": "owner/name",
                "treeFile": ".issues/tree.md",
                "treeMaxIssues": 300,
                "treeLookbackDays": 36500,
                "treeIncludeClosed": True,
            }
        ),
        encoding="utf-8",
    )
    env = dict(os.environ)
    env["PATH"] = str(shim_dir) + os.pathsep + env.get("PATH", "")
    env["GH_SHIM_LOG"] = str(log)
    out = subprocess.run(
        [pwsh_exe, "-NoProfile", "-File", str(skill / "scripts" / "sync-github-tree.ps1")],
        cwd=str(repo),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
        env=env,
    )
    assert out.returncode == 1, out.stdout + out.stderr
    assert "treeLookbackDays" in out.stdout, out.stdout
    assert ".issues/issue-tracker.json" in out.stdout, out.stdout
    assert "1971-01-01" in out.stdout, out.stdout
    assert not log.exists() or not log.read_text(encoding="utf-8").strip(), (
        "gh was called before the pre-epoch guard fired"
    )


def test_no_tree_omits_tree_source(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-NoTree")
    assert out.returncode == 0, out.stdout + out.stderr
    m = env.read()
    assert "treeSource" not in m
    # The rest of the github shape is unaffected by the opt-out.
    assert m["treeMaxIssues"] == 300
    assert m["treeLookbackDays"] == 365
    assert m["treeIncludeClosed"] is True


def test_no_tree_conflicts_with_explicit_tree_source(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-NoTree", "-TreeSource", "github")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "-NoTree" in out.stdout and "-TreeSource" in out.stdout, out.stdout
    assert not env.manifest.exists()



# --- githubQueryPresets -------------------------------------------------------

PRESET_ARGS = GITHUB_BASE + (
    "-IssueQuery", "is:issue",
    "-GithubQueryPreset", "all=is:issue,open=is:issue state:open",
    "-DefaultQueryPreset", "all",
)


def test_presets_written_with_default_and_query_coherence(env: SimpleNamespace) -> None:
    out = env.run(*PRESET_ARGS)
    assert out.returncode == 0, out.stdout + out.stderr
    m = env.read()
    assert m["githubQueryPresets"] == [
        {"name": "all", "query": "is:issue", "default": True},
        {"name": "open", "query": "is:issue state:open"},
    ]
    # issueQuery stays the default preset's query for backward compatibility.
    assert m["issueQuery"] == "is:issue"


def test_preset_default_is_required_to_match_issue_query(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-GithubQueryPreset", "all=is:issue", "-IssueQuery", "is:issue state:open", "-DryRun")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "must equal the default preset" in out.stdout, out.stdout
    assert not env.manifest.exists()


def test_preset_names_are_kebab_case_and_unique(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-GithubQueryPreset", "Not_Valid=is:issue")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "lowercase kebab-case" in out.stdout, out.stdout


def test_preset_queries_run_the_shared_reject_list(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-GithubQueryPreset", "bad=repo:other/repo")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "githubQueryPresets[bad]" in out.stdout, out.stdout


def test_force_rewrite_carries_presets_over_and_merges_by_name(env: SimpleNamespace) -> None:
    # One preset per invocation is the writer's CLI form (the array parameter cannot be
    # repeated); merging and carry-over happen across invocations via -Force.
    first = env.run(*PRESET_ARGS)
    assert first.returncode == 0, first.stdout + first.stderr
    second = env.run(*GITHUB_BASE, "-GithubQueryPreset", "blocked=is:issue label:status:blocked", "-Force")
    assert second.returncode == 0, second.stdout + second.stderr
    names = [p["name"] for p in env.read()["githubQueryPresets"]]
    assert names == ["all", "open", "blocked"], names


def test_default_query_preset_requires_presets(env: SimpleNamespace) -> None:
    out = env.run(*GITHUB_BASE, "-DefaultQueryPreset", "all")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "-DefaultQueryPreset requires -GithubQueryPreset" in out.stdout, out.stdout


def test_presets_rejected_for_local_markdown(env: SimpleNamespace) -> None:
    out = env.run("-Apply", "-Tracker", "local-markdown", "-GithubQueryPreset", "all=is:issue")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "GithubQueryPreset only applies to tracker github" in out.stdout, out.stdout

def test_force_rewrite_carries_lifecycle_over_and_bumps_schema_3(env: SimpleNamespace) -> None:
    # The optional QA-acceptance lifecycle block is hand-authored in the
    # manifest; a -Force rewrite must preserve it and record schemaVersion 3.
    env.manifest.parent.mkdir(parents=True)
    env.manifest.write_text(
        json.dumps(
            {
                "schemaVersion": 3,
                "tracker": "github",
                "repo": "owner/name",
                "lifecycle": {
                    "qaVerification": {
                        "default": "not-required",
                        "byIssueType": {"Feature": "required", "Bug": "required", "Theme": "inherit"},
                    }
                },
            }
        ),
        encoding="utf-8",
    )
    out = env.run(*GITHUB_BASE, "-Force")
    assert out.returncode == 0, out.stdout + out.stderr
    m = env.read()
    assert m["schemaVersion"] == 3, m
    assert m["lifecycle"] == {
        "qaVerification": {
            "default": "not-required",
            "byIssueType": {"Feature": "required", "Bug": "required", "Theme": "inherit"},
        }
    }, m


def test_lifecycle_invalid_value_fails_closed(env: SimpleNamespace) -> None:
    env.manifest.parent.mkdir(parents=True)
    env.manifest.write_text(
        json.dumps(
            {
                "schemaVersion": 3,
                "tracker": "github",
                "repo": "owner/name",
                "lifecycle": {"qaVerification": {"default": "not-required", "byIssueType": {"Bug": "sometimes"}}},
            }
        ),
        encoding="utf-8",
    )
    out = env.run(*GITHUB_BASE, "-Force")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "must be required, not-required, or inherit" in out.stdout, out.stdout
