"""Issue-template enforcement and the manifest template registry.

The skill now gates every store file against a per-type issue template
(references/issue-templates.md): skill defaults in assets/issue-templates,
replaced per type by consumer templates registered in
.issues/issue-tracker.json (issueTemplatesDir + issueTemplateOverrides).

These tests exercise the contract the way a consumer repo does: copy the skill
into a temp dir, run the scripts from a throwaway repo, assert exit codes,
messages, and the written manifest. Every test here fails without the
enforcement/registry change (the gate used to accept any frontmatter shape).
"""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]

THEME_FILE = """---
id: "0001"
title: "Sample theme"
status: open
priority: P1
type: theme
created: 2026-01-01
---

## Summary

Theme body.

## Notes

Fixture notes.
"""

TASK_FILE = """---
id: "0002"
title: "Sample task"
status: open
priority: P2
type: task
theme: 0001
created: 2026-01-02
---

## Summary

Task body.

## Acceptance Criteria

- [ ] The task's observable outcome holds

## Notes

Fixture notes.
"""

LOCAL_MANIFEST = {
    "schemaVersion": 1,
    "tracker": "local-markdown",
    "issuesDir": ".issues",
    "treeFile": ".issues/tree.md",
}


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
    """A consumer-style install: the skill copied beside a repo with a store."""
    skill = tmp_path / "skill"
    shutil.copytree(SKILL_DIR, skill)
    repo = tmp_path / "repo"
    (repo / ".issues").mkdir(parents=True)
    (repo / ".github").mkdir()
    (repo / ".issues" / "issue-tracker.json").write_text(
        json.dumps(LOCAL_MANIFEST), encoding="utf-8"
    )
    (repo / ".issues" / "0001-sample-theme.md").write_text(THEME_FILE, encoding="utf-8")
    (repo / ".issues" / "0002-sample-task.md").write_text(TASK_FILE, encoding="utf-8")

    ns = SimpleNamespace(repo=repo, skill=skill, templates=repo / ".github" / "ISSUE_TEMPLATE")

    def run(script: str, *args: str) -> subprocess.CompletedProcess:
        return run_script(pwsh_exe, skill / "scripts" / script, args, repo)

    def manifest(**extra) -> None:
        data = dict(LOCAL_MANIFEST)
        data.update(extra)
        (repo / ".issues" / "issue-tracker.json").write_text(json.dumps(data), encoding="utf-8")

    def write_template(name: str, text: str) -> Path:
        ns.templates.mkdir(parents=True, exist_ok=True)
        path = ns.templates / name
        path.write_text(text, encoding="utf-8")
        return path

    ns.run = run
    ns.manifest = manifest
    ns.write_template = write_template
    return ns


CONSUMER_TASK = """---
name: Custom task
about: Consumer-shaped task template
title: "[Task] "
labels: []
assignees: []
type: task
status: open
priority: P1
requiredFields: severity
optionalFields: component
---

## Impact

## Notes
"""


def test_default_templates_are_valid(env: SimpleNamespace) -> None:
    out = env.run("issue-template.ps1", "-Validate")
    assert out.returncode == 0, out.stdout + out.stderr
    # The shipped taxonomy adds `theme` to GitHub's default vocabulary: a theme
    # is an issue (references/ADR-0001), so it carries a default template too.
    assert "issue-template: OK (4 templates, 0 override(s))" in out.stdout


def test_conforming_store_passes_the_gate(env: SimpleNamespace) -> None:
    gen = env.run("issue-tree.ps1")
    assert gen.returncode == 0, gen.stdout + gen.stderr
    assert "wrote .issues/tree.md" in gen.stdout
    chk = env.run("issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


@pytest.mark.parametrize(
    ("body", "prefix", "needle"),
    [
        (
            TASK_FILE.replace("## Notes\n\nFixture notes.\n", ""),
            "TEMPLATE",
            "missing required section 'Notes' (template 'task')",
        ),
        (
            TASK_FILE.replace("created: 2026-01-02", "created: 2026-01-02\nseverity: high"),
            "TEMPLATE",
            "unknown frontmatter field 'severity' (template 'task' does not declare it)",
        ),
        (
            TASK_FILE.replace("created: 2026-01-02", "created: 02/01/2026"),
            "THEME",
            "created '02/01/2026' is not a YYYY-MM-DD date",
        ),
        (
            TASK_FILE.replace("created: 2026-01-02", "created: 2026-01-02\nnotes: x").replace(
                "## Notes\n\nFixture notes.", "## Notes\n\nFixture notes.\n\n### Sub"
            ),
            "TEMPLATE",
            "unknown frontmatter field 'notes'",
        ),
    ],
    ids=["missing-section", "unknown-field", "bad-created", "undeclared-field"],
)
def test_gate_rejects_nonconforming_issues(
    env: SimpleNamespace, body: str, prefix: str, needle: str
) -> None:
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    for args in ((), ("-Check",)):
        out = env.run("issue-tree.ps1", *args)
        assert out.returncode == 1, out.stdout + out.stderr
        assert f"{prefix}   .issues/0002-sample-task.md: {needle}" in out.stdout, out.stdout
    assert not (env.repo / ".issues" / "tree.md").exists(), "a refused store must not write"


def test_default_templates_require_acceptance_criteria(env: SimpleNamespace) -> None:
    # AC enforcement is part of the shipped contract: every non-theme type
    # demands a written checklist item, and the theme (a grouping, not work)
    # does not.
    for type_name in ("task", "bug", "feature"):
        shown = env.run("issue-template.ps1", "-Show", type_name)
        assert shown.returncode == 0, shown.stdout + shown.stderr
        assert "checklistSections: Acceptance Criteria" in shown.stdout
        assert "## Acceptance Criteria" in shown.stdout
    theme = env.run("issue-template.ps1", "-Show", "theme")
    assert theme.returncode == 0, theme.stdout + theme.stderr
    assert "## Acceptance Criteria" not in theme.stdout


@pytest.mark.parametrize(
    ("body", "needle"),
    [
        # Heading present, no items: an unstated criterion is not an accepted one.
        (
            TASK_FILE.replace("- [ ] The task's observable outcome holds\n", ""),
            "section 'Acceptance Criteria' needs at least one written checklist item",
        ),
        # An item whose text is only a template placeholder names no outcome.
        (
            TASK_FILE.replace(
                "- [ ] The task's observable outcome holds", "- [ ] <observable outcome>"
            ),
            "section 'Acceptance Criteria' needs at least one written checklist item",
        ),
        (
            TASK_FILE.replace(
                "- [ ] The task's observable outcome holds", "- [ ] TBD"
            ),
            "section 'Acceptance Criteria' needs at least one written checklist item",
        ),
        # Fenced examples are not real criteria.
        (
            TASK_FILE.replace(
                "- [ ] The task's observable outcome holds",
                "```\n- [ ] The task's observable outcome holds\n```",
            ),
            "section 'Acceptance Criteria' needs at least one written checklist item",
        ),
    ],
    ids=["empty-section", "placeholder", "tbd", "fenced-item"],
)
def test_acceptance_criteria_need_a_written_item(
    env: SimpleNamespace, body: str, needle: str
) -> None:
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    for args in ((), ("-Check",)):
        out = env.run("issue-tree.ps1", *args)
        assert out.returncode == 1, out.stdout + out.stderr
        assert f"TEMPLATE   .issues/0002-sample-task.md: {needle}" in out.stdout, out.stdout


def test_checked_off_item_still_counts_as_written(env: SimpleNamespace) -> None:
    # A completed criterion is still a criterion: '-' + [x] is accepted, and the
    # gate must not re-interpret "checked" as "absent".
    body = TASK_FILE.replace(
        "- [ ] The task's observable outcome holds", "- [x] The task's observable outcome holds"
    )
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    gen = env.run("issue-tree.ps1")
    assert gen.returncode == 0, gen.stdout + gen.stderr


LEGACY_TASK = """---
id: "0002"
title: "Legacy task"
status: open
priority: P2
type: task
theme: 0001
created: 2026-01-02
---

## Summary

Filed before templates existed.

## Notes

Triage findings.
"""


def _settle(env: SimpleNamespace, status: str) -> None:
    """Write LEGACY_TASK at `status`, keeping the theme's own status consistent.

    A store with one child reaches 100% completion, so the theme must be
    settled too - otherwise the theme rule fails and masks the AC assertion.
    """
    body = LEGACY_TASK.replace("status: open", f"status: {status}", 1)
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    theme_path = env.repo / ".issues" / "0001-sample-theme.md"
    theme = theme_path.read_text(encoding="utf-8")
    # Any settled child (done or dropped) leaves the theme at 100%, so the
    # theme must be 'done' either way or its own rule fails.
    theme_path.write_text(theme.replace("status: open", "status: done", 1), encoding="utf-8")


@pytest.mark.parametrize("status", ["in-progress", "blocked", "open"])
def test_criteria_are_gated_while_the_issue_is_live(env: SimpleNamespace, status: str) -> None:
    # A live issue (open, in-progress, blocked) still owes an observable
    # outcome: moving work forward is not a reason to stop stating "done".
    body = LEGACY_TASK.replace("status: open", f"status: {status}")
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert (
        "TEMPLATE   .issues/0002-sample-task.md: missing required section 'Acceptance Criteria'"
        in out.stdout
    )


@pytest.mark.parametrize("status", ["done", "dropped"])
def test_settled_issues_are_exempt_from_the_criteria_gate(
    env: SimpleNamespace, status: str
) -> None:
    # The upgrade must not force a backfill of finished or abandoned work:
    # inventing a criterion after the outcome is settled produces fiction.
    _settle(env, status)
    gen = env.run("issue-tree.ps1")
    assert gen.returncode == 0, gen.stdout + gen.stderr
    chk = env.run("issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


def test_exempt_status_is_not_held_to_the_checklist_section(env: SimpleNamespace) -> None:
    # A settled issue that carried a stale heading with no items stays valid:
    # the exemption covers both halves of the rule, not only the heading.
    _settle(env, "done")
    path = env.repo / ".issues" / "0002-sample-task.md"
    path.write_text(
        path.read_text(encoding="utf-8").replace(
            "## Notes", "## Acceptance Criteria\n\n- [ ] TBD\n\n## Notes"
        ),
        encoding="utf-8",
    )
    gen = env.run("issue-tree.ps1")
    assert gen.returncode == 0, gen.stdout + gen.stderr
    chk = env.run("issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


def test_missing_status_still_fails_closed(env: SimpleNamespace) -> None:
    body = LEGACY_TASK.replace("status: open\n", "")
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "missing required frontmatter field 'status'" in out.stdout


def test_manifest_can_widen_or_narrow_the_criteria_scope(env: SimpleNamespace) -> None:
    # checklistStatuses replaces the default scope wholesale; a stricter repo
    # can require criteria on settled work, and a looser one can drop a state.
    body = LEGACY_TASK.replace("status: open", "status: done")
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    env.manifest(checklistStatuses=["open", "done"])
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "missing required section 'Acceptance Criteria'" in out.stdout


@pytest.mark.parametrize(
    ("value", "needle"),
    [
        (["nope"], "is not a known status"),
        (["open", "open"], "lists 'open' twice"),
        ([], "must list at least one status"),
    ],
    ids=["unknown", "duplicate", "empty"],
)
def test_bad_checklist_statuses_fail_the_gate(
    env: SimpleNamespace, value: list, needle: str
) -> None:
    env.manifest(checklistStatuses=value)
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout
    assert "TEMPLATE   checklistStatuses" in out.stdout, out.stdout


def test_consumer_override_opts_its_own_sections_into_the_checklist_rule(
    env: SimpleNamespace,
) -> None:
    # checklistSections is per-template: a consumer template that names a
    # different section is held to that one, and a template naming no section
    # keeps the heading-only behaviour.
    consumer = CONSUMER_TASK.replace(
        "optionalFields: component",
        "optionalFields: component\nchecklistSections: Impact",
    )
    env.write_template("custom-task.md", consumer)
    env.manifest(
        issueTemplatesDir=".github/ISSUE_TEMPLATE",
        issueTemplateOverrides={"task": "custom-task.md"},
    )
    assert env.run("issue-template.ps1", "-Validate").returncode == 0
    no_items = TASK_FILE.replace(
        "created: 2026-01-02", "created: 2026-01-02\nseverity: high"
    ).replace("## Summary", "## Impact").replace(
        "- [ ] The task's observable outcome holds", ""
    )
    (env.repo / ".issues" / "0002-sample-task.md").write_text(no_items, encoding="utf-8")
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "section 'Impact' needs at least one written checklist item" in out.stdout


def test_checklist_section_must_name_a_real_section(env: SimpleNamespace) -> None:
    env.write_template(
        "custom-task.md",
        CONSUMER_TASK.replace(
            "optionalFields: component",
            "optionalFields: component\nchecklistSections: Nonexistent",
        ),
    )
    env.manifest(
        issueTemplatesDir=".github/ISSUE_TEMPLATE",
        issueTemplateOverrides={"task": "custom-task.md"},
    )
    out = env.run("issue-template.ps1", "-Validate")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "checklistSections names 'Nonexistent' but the template body declares no such section" in out.stdout


def test_registered_override_replaces_the_default_for_its_type(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    env.manifest(
        issueTemplatesDir=".github/ISSUE_TEMPLATE",
        issueTemplateOverrides={"task": "custom-task.md"},
    )

    # The default shape is now wrong for type task (severity is required).
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "missing required frontmatter field 'severity' (template 'task')" in out.stdout
    assert "missing required section 'Impact' (template 'task')" in out.stdout

    # The consumer shape passes, and theme keeps the skill default.
    conforming = TASK_FILE.replace(
        "created: 2026-01-02", "created: 2026-01-02\nseverity: high"
    ).replace("## Summary", "## Impact")
    (env.repo / ".issues" / "0002-sample-task.md").write_text(conforming, encoding="utf-8")
    gen = env.run("issue-tree.ps1")
    assert gen.returncode == 0, gen.stdout + gen.stderr
    chk = env.run("issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


def test_list_and_show_expose_the_resolved_registry(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    env.manifest(
        issueTemplatesDir=".github/ISSUE_TEMPLATE",
        issueTemplateOverrides={"task": "custom-task.md"},
    )
    listing = env.run("issue-template.ps1", "-List")
    assert listing.returncode == 0, listing.stdout + listing.stderr
    assert "TEMPLATE|task|override|.github/ISSUE_TEMPLATE/custom-task.md|Custom task" in listing.stdout
    # bug keeps the skill default; the shipped set is the default taxonomy.
    assert "TEMPLATE|bug|default|skill assets/issue-templates/bug.md|Bug" in listing.stdout
    assert "TEMPLATE|feature|default|skill assets/issue-templates/feature.md|Feature" in listing.stdout
    # `theme` is a normal default type now (a theme IS an issue, ADR 0001), so
    # it ships a default template at the top level, not under extensions/.
    assert (
        "TEMPLATE|theme|default|skill assets/issue-templates/theme.md|Theme" in listing.stdout
    )

    shown = env.run("issue-template.ps1", "-Show", "task")
    assert shown.returncode == 0, shown.stdout + shown.stderr
    assert "name: Custom task" in shown.stdout and "## Impact" in shown.stdout

    unknown = env.run("issue-template.ps1", "-Show", "nope")
    assert unknown.returncode == 1, unknown.stdout + unknown.stderr
    assert "unknown issue type 'nope'" in unknown.stdout


def test_unregistered_template_file_is_ignored(env: SimpleNamespace) -> None:
    # A native GitHub.com template in the dir must not become the task shape.
    env.write_template("github-native.md", CONSUMER_TASK)
    env.manifest(issueTemplatesDir=".github/ISSUE_TEMPLATE")
    out = env.run("issue-tree.ps1")
    assert out.returncode == 0, out.stdout + out.stderr
    chk = env.run("issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


@pytest.mark.parametrize(
    ("overrides", "needle"),
    [
        ({"bug": "absent.md"}, "registered template not found"),
        ({"widget": "custom-task.md"}, "registers unknown type 'widget'"),
        ({"task": "nested/custom-task.md"}, "is not a plain .md filename"),
        ({"bug": "custom-task.md"}, "template declares type 'task' but is registered for 'bug'"),
    ],
    ids=["missing-file", "unknown-type", "path-separator", "type-mismatch"],
)
def test_broken_registration_fails_the_gate(
    env: SimpleNamespace, overrides: dict, needle: str
) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    env.manifest(issueTemplatesDir=".github/ISSUE_TEMPLATE", issueTemplateOverrides=overrides)
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout


@pytest.mark.parametrize(
    ("template", "needle"),
    [
        (CONSUMER_TASK.replace("name: Custom task\n", ""), "'name' is required"),
        (CONSUMER_TASK.replace("about: Consumer-shaped task template\n", ""), "'about' is required"),
        (CONSUMER_TASK.replace("type: task", "type: widget"), "template type 'widget' is not one of"),
        (CONSUMER_TASK.replace("type: task", "type: task\nbogus: 1"), "unknown template frontmatter field 'bogus'"),
        (CONSUMER_TASK.replace("requiredFields: severity", "requiredFields: title"), "part of the core issue contract"),
        (CONSUMER_TASK.replace("requiredFields: severity", "requiredFields: theme"), "reserved link field"),
        (CONSUMER_TASK.replace("requiredFields: severity", "requiredFields: severity, severity"), "declared twice"),
        (CONSUMER_TASK.split("## Impact")[0], "at least one required section"),
        ("---\nname: X\n", "missing or malformed YAML frontmatter"),
    ],
    ids=[
        "no-name",
        "no-about",
        "bad-type",
        "unknown-key",
        "core-redeclare",
        "link-redeclare",
        "duplicate-declare",
        "no-sections",
        "no-frontmatter",
    ],
)
def test_template_self_validation(
    env: SimpleNamespace, template: str, needle: str
) -> None:
    env.write_template("custom-task.md", template)
    env.manifest(
        issueTemplatesDir=".github/ISSUE_TEMPLATE",
        issueTemplateOverrides={"task": "custom-task.md"},
    )
    out = env.run("issue-template.ps1", "-Validate")
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout


def test_template_cli_resolves_github_issue_forms(env: SimpleNamespace) -> None:
    env.manifest(tracker="github", treeSource="github", repo="owner/name")
    env.write_template(
        "task.yml",
        'name: Task\ntitle: "[Task] plain English description"\nbody:\n'
        '  - type: dropdown\n    id: subtype\n    attributes:\n      label: Task subtype\n'
        '      options: [refactor, follow-up]\n    validations:\n      required: true\n'
        '  - type: textarea\n    id: ac\n    attributes:\n      label: Acceptance criteria\n'
        '    validations:\n      required: true\n',
    )
    listed = env.run("issue-template.ps1", "-List")
    assert listed.returncode == 0, listed.stdout + listed.stderr
    assert "FORM|task|[Task]|Task subtype; Acceptance criteria" in listed.stdout
    validated = env.run("issue-template.ps1", "-Validate")
    assert validated.returncode == 0, validated.stdout + validated.stderr
    shown = env.run("issue-template.ps1", "-Show", "task")
    assert shown.returncode == 0, shown.stdout + shown.stderr
    assert "## Task subtype" in shown.stdout and "## Acceptance criteria" in shown.stdout

    good = env.run(
        "issue-template.ps1", "-Check", "-Title", "[Task] do the thing",
        "-Body", "## Task subtype\n\nfollow-up\n\n## Acceptance criteria\n\n- [ ] thing holds\n",
    )
    assert good.returncode == 0, good.stdout + good.stderr
    bad = env.run(
        "issue-template.ps1", "-Check", "-Title", "[Task] do the thing",
        "-Body", "## Acceptance criteria\n\n- [ ] TBD\n",
    )
    assert bad.returncode == 1
    assert "title must start with" in bad.stdout or "missing required section '## Task subtype'" in bad.stdout
    assert "missing required section '## Task subtype'" in bad.stdout
    assert "needs at least one written checklist item" in bad.stdout
    no_prefix = env.run(
        "issue-template.ps1", "-Check", "-Title", "no prefix",
        "-Body", "## Task subtype\n\nfollow-up\n\n## Acceptance criteria\n\n- [ ] holds\n",
    )
    assert no_prefix.returncode == 1
    assert "title must start with" in no_prefix.stdout


def test_comments_quotes_and_fences_do_not_break_parsing(env: SimpleNamespace) -> None:
    # Quoted title with ' #', inline comment on another field, and a fenced
    # '## Notes' example that must NOT satisfy the section requirement.
    body = """---
id: "0002"   # allocated
title: "Fix widget #42"
status: open
priority: P2
type: task
theme: 0001
created: 2026-01-02
---

## Summary

Task body.

```
## Notes
```

Still no real Notes section.
"""
    (env.repo / ".issues" / "0002-sample-task.md").write_text(body, encoding="utf-8")
    out = env.run("issue-tree.ps1", "-Check")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "missing required section 'Notes' (template 'task')" in out.stdout


# --- Manifest writer: registration, carry-over, and validation ---------------

INIT = "issue-tracker-init.ps1"


def test_writer_emits_checklist_statuses_only_when_they_depart_from_default(
    env: SimpleNamespace,
) -> None:
    manifest_path = env.repo / ".issues" / "issue-tracker.json"
    # A default scope is omitted, keeping a default repo's manifest minimal.
    first = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force")
    assert first.returncode == 0, first.stdout + first.stderr
    assert "checklistStatuses" not in json.loads(manifest_path.read_text(encoding="utf-8"))

    # A narrower scope is written, and a later -Force rewrite carries it over
    # instead of silently restoring the default.
    narrow = env.run(
        INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
        "-ChecklistStatuses", "open,in-progress",
    )
    assert narrow.returncode == 0, narrow.stdout + narrow.stderr
    assert json.loads(manifest_path.read_text(encoding="utf-8"))["checklistStatuses"] == [
        "open",
        "in-progress",
    ]
    again = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force")
    assert again.returncode == 0, again.stdout + again.stderr
    assert json.loads(manifest_path.read_text(encoding="utf-8"))["checklistStatuses"] == [
        "open",
        "in-progress",
    ]


def test_writer_rejects_an_unknown_checklist_status(env: SimpleNamespace) -> None:
    out = env.run(
        INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
        "-ChecklistStatuses", "nope",
    )
    assert out.returncode == 1, out.stdout + out.stderr
    assert "checklistStatuses entry 'nope' is not a known status" in out.stdout


def test_writer_registers_override_and_carries_it_over(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    first = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
                    "-IssueTemplateOverride", "task=custom-task.md")
    assert first.returncode == 0, first.stdout + first.stderr
    m = json.loads((env.repo / ".issues" / "issue-tracker.json").read_text(encoding="utf-8"))
    assert m["issueTemplatesDir"] == ".github/ISSUE_TEMPLATE"
    assert m["issueTemplateOverrides"] == {"task": "custom-task.md"}

    # A second -Force rewrite with no template flags must not drop it.
    second = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force")
    assert second.returncode == 0, second.stdout + second.stderr
    after = json.loads((env.repo / ".issues" / "issue-tracker.json").read_text(encoding="utf-8"))
    assert after["issueTemplateOverrides"] == {"task": "custom-task.md"}
    assert after["issueTemplatesDir"] == ".github/ISSUE_TEMPLATE"


def test_writer_merges_new_entries_into_the_carried_registry(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    env.write_template(
        "bug-report.md",
        CONSUMER_TASK.replace("type: task", "type: bug").replace("name: Custom task", "name: Bug"),
    )
    env.manifest(issueTemplatesDir="custom/templates",
                 issueTemplateOverrides={"task": "custom-task.md"})
    (env.repo / "custom" / "templates").mkdir(parents=True, exist_ok=True)
    for name in ("custom-task.md", "bug-report.md"):
        shutil.copy(env.templates / name, env.repo / "custom" / "templates" / name)

    out = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
                  "-IssueTemplateOverride", "bug=bug-report.md")
    assert out.returncode == 0, out.stdout + out.stderr
    m = json.loads((env.repo / ".issues" / "issue-tracker.json").read_text(encoding="utf-8"))
    assert m["issueTemplatesDir"] == "custom/templates"  # carried dir kept
    assert m["issueTemplateOverrides"] == {
        "bug": "bug-report.md",
        "task": "custom-task.md",
    }


@pytest.mark.parametrize(
    ("args", "needle"),
    [
        (("-IssueTemplateOverride", "bug=absent.md"), "registered template not found"),
        (("-IssueTemplateOverride", "widget=custom-task.md"), "is not one of"),
        (("-IssueTemplateOverride", "bug=nested/x.md"), "must be a plain .md filename"),
        (("-IssueTemplateOverride", "bug"), "must look like <type>=<file.md>"),
    ],
    ids=["missing-file", "unknown-type", "path-separator", "malformed"],
)
def test_writer_rejects_bad_registrations(
    env: SimpleNamespace, args: tuple, needle: str
) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    out = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force", *args)
    assert out.returncode == 1, out.stdout + out.stderr
    assert needle in out.stdout, out.stdout


def test_writer_rejects_type_mismatch(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    out = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
                  "-IssueTemplateOverride", "bug=custom-task.md")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "template declares type 'task' but is registered for 'bug'" in out.stdout


def test_writer_rejects_registry_for_github(env: SimpleNamespace) -> None:
    env.write_template("custom-task.md", CONSUMER_TASK)
    out = env.run(INIT, "-Apply", "-Tracker", "github", "-Repo", "owner/name",
                  "-Force", "-IssueTemplateOverride", "task=custom-task.md")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "issueTemplateOverrides only applies to tracker local-markdown" in out.stdout


def test_writer_rejects_rooted_templates_dir(env: SimpleNamespace) -> None:
    out = env.run(INIT, "-Apply", "-Tracker", "local-markdown", "-Force",
                  "-IssueTemplatesDir", "../outside")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "issueTemplatesDir '../outside' must be repo-relative" in out.stdout

def test_store_shape_gate_names_files_the_tree_cannot_see(env: SimpleNamespace) -> None:
    """A file the enumeration skips is invisible to the tree, not merely untidy.

    issue-tree.ps1 only reads NNNN-slug.md; before this gate a stray note sat in
    the store while tree.md, the HTML view and the theme gate all reported OK.
    ADR-0003: refuse rather than emit a plausible-looking tree.
    """
    (env.repo / ".issues" / "my-random-note.md").write_text("# a note\n", encoding="utf-8")
    for args in ((), ("-Check",)):
        out = env.run("issue-tree.ps1", *args)
        assert out.returncode == 1, out.stdout + out.stderr
        assert "THEME   .issues/my-random-note.md: not NNNN-slug.md" in out.stdout, out.stdout
    assert not (env.repo / ".issues" / "tree.md").exists(), "a refused store must not write"


def test_store_shape_gate_accepts_the_store_readme(env: SimpleNamespace) -> None:
    """README.md is store documentation, not an issue: it must not trip the gate."""
    (env.repo / ".issues" / "README.md").write_text("# store\n", encoding="utf-8")
    out = env.run("issue-tree.ps1")
    assert out.returncode == 0, out.stdout + out.stderr


def test_store_shape_gate_is_scoped_to_a_manifest_declared_store(
    tmp_path: Path, pwsh_exe: str
) -> None:
    """Without a tracker manifest there is no naming contract to enforce.

    The skill is installed into repos that keep pre-manifest note piles in
    .issues/ (the factory itself does); gating those would break a consumer the
    rule is meant to help.
    """
    skill = tmp_path / "skill"
    shutil.copytree(SKILL_DIR, skill)
    repo = tmp_path / "repo"
    (repo / ".issues").mkdir(parents=True)
    (repo / ".issues" / "251210_legacy-note.md").write_text("# note\n", encoding="utf-8")
    out = run_script(pwsh_exe, skill / "scripts" / "issue-tree.ps1", (), repo)
    assert "not NNNN-slug.md" not in out.stdout, out.stdout


def test_fix_stages_the_tree_artifact(env: SimpleNamespace) -> None:
    """-Fix is the pre-commit auto-refresh mode: regenerate, then stage itself."""
    subprocess.run(["git", "init", "-q"], cwd=env.repo, check=True, capture_output=True)
    subprocess.run(
        ["git", "add", "--", ".issues", ".github"],
        cwd=env.repo, check=True, capture_output=True,
    )
    subprocess.run(
        ["git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"],
        cwd=env.repo, check=True, capture_output=True,
    )
    out = env.run("issue-tree.ps1", "-Fix")
    assert out.returncode == 0, out.stdout + out.stderr
    assert "staged .issues/tree.md" in out.stdout, out.stdout


def test_fix_rejects_combination_with_check(env: SimpleNamespace) -> None:
    out = env.run("issue-tree.ps1", "-Fix", "-Check")
    assert out.returncode == 1
    assert "pass it alone" in out.stdout


def test_inventory_changed_returns_only_touched_rows(env: SimpleNamespace) -> None:
    """-Inventory -Changed is the one-run scope view for a session mid-edit."""
    subprocess.run(["git", "init", "-q"], cwd=env.repo, check=True, capture_output=True)
    subprocess.run(
        ["git", "add", "--", ".issues", ".github"],
        cwd=env.repo, check=True, capture_output=True,
    )
    subprocess.run(
        ["git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"],
        cwd=env.repo, check=True, capture_output=True,
    )
    with (env.repo / ".issues" / "0002-sample-task.md").open("a", encoding="utf-8") as handle:
        handle.write("\n<!-- touched -->\n")
    out = env.run("issue-tree.ps1", "-Inventory", "-Changed")
    assert out.returncode == 0, out.stdout + out.stderr
    assert "0002-sample-task.md" in out.stdout
    assert "0001-sample-theme.md" not in out.stdout
    assert "CHANGED|1" in out.stdout
