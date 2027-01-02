"""Offline tests for skills/issue-tracking/scripts/sync-github-tree.ps1.

Network strategy (the chosen one of the two the spec allows): the sync takes
a ``-FromJson <file>`` fixture parameter, so every test runs the full script
flow - manifest guard, query composition, mapping, promotion, cap, emission,
FILTER line - with zero gh calls. The fixture mirrors the exact shape
``gh issue list --json ...`` prints and adds two stand-ins for the two other
network calls:

    {
      "issues":      [ <gh issue list --json row>, ... ],
      "exactCount":  <int>,     # optional; what the GraphQL issueCount call
                                # would return (only consulted when
                                # issueQuery is set); absent -> floor path
      "viewerLogin": "<login>"  # optional; required when the query carries
                                # @me/@team (gh api graphql viewer lookup)
    }

The fixture is sliced to treeMaxIssues+1 exactly like gh --limit, so cap+1
truncation probes behave identically offline. Output is asserted by piping
the written tree through issue-tree.ps1 -Check (github mode) and, where the
banner matters, render-issue-tree.ps1 + the embedded HTML JSON.

Origin: FLEET TASK F5 (2026-11-21), per github-tree-adaptation-sketch.md
sections 1.4 / 1.5 / 1.6 and critique sections F/G. Pattern reused from
test_github_guard_and_hardening.py: copy the skill into tmp_path, shell out
to pwsh -File from a throwaway repo.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest

SKILL_DIR = Path(__file__).resolve().parents[1]
REPO = "acme/widgets"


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
def skill(tmp_path: Path) -> Path:
    """A consumer-style install: the skill copied into the temp dir."""
    dst = tmp_path / "skill"
    shutil.copytree(SKILL_DIR, dst)
    return dst


def manifest(**overrides) -> dict:
    base = {
        "schemaVersion": 1,
        "tracker": "github",
        "treeSource": "github",
        "repo": REPO,
        "treeFile": ".issues/tree.md",
        "treeMaxIssues": 300,
        "treeLookbackDays": 365,
        "treeIncludeClosed": True,
    }
    base.update(overrides)
    return base


def make_repo(tmp_path: Path, m: dict, name: str = "repo") -> Path:
    repo = tmp_path / name
    (repo / ".issues").mkdir(parents=True)
    (repo / ".issues" / "issue-tracker.json").write_text(json.dumps(m), encoding="utf-8")
    return repo


def gh_issue(
    number: int,
    title: str = "Issue",
    state: str = "OPEN",
    state_reason: str | None = None,
    labels: tuple[str, ...] = (),
    milestone: tuple[int, str] | None = None,
    parent: int | None = None,
    sub_issues: list | None = None,
    sub_summary_total: int = 0,
    issue_type: str | None = None,
    status: dict | None = None,
) -> dict:
    """One row in gh issue list --json shape (verified against gh 2.102.0).

    `issue_type="Theme"` makes the issue a theme root: a theme IS an issue
    (references/ADR-0001), carried by the native issue type rather than a label.
    `status` is the native Issue.status (PlanningStatus) object the supplemental
    GraphQL search returns - shape: native_status() below; absent = the sync
    falls back to its state/label approximation, exactly like the network path
    when a status is unmappable.
    """
    return {
        "number": number,
        "title": title,
        "state": state,
        "stateReason": state_reason,
        "labels": [
            {"id": "L_x", "name": n, "description": None, "color": "cccccc"} for n in labels
        ],
        "milestone": (
            None
            if milestone is None
            else {"title": milestone[1], "number": milestone[0], "state": "open"}
        ),
        "parent": None if parent is None else {"number": parent, "title": "parent"},
        "subIssues": {"nodes": [], "totalCount": 0}
        if sub_issues is None
        else {"nodes": sub_issues, "totalCount": len(sub_issues)},
        "subIssuesSummary": {
            "completed": 0,
            "percentCompleted": 0,
            "total": sub_summary_total,
        },
        "createdAt": "2026-11-01T00:00:00Z",
        "updatedAt": "2026-11-01T00:00:00Z",
        "closedAt": "2026-11-02T00:00:00Z" if state == "CLOSED" else None,
        "issueType": None if issue_type is None else {"name": issue_type},
        "status": status,
    }


def native_status(
    name: str, key: str, state: str = "OPEN", state_reason: str | None = None
) -> dict:
    """The native Issue.status (PlanningStatus) shape from GraphQL."""
    return {
        "name": name,
        "category": {
            "key": key,
            "name": name,
            "state": state,
            "stateReason": state_reason,
        },
    }


def write_fixture(repo: Path, issues: list, exact_count=None, viewer=None) -> Path:
    payload: dict = {"issues": issues}
    if exact_count is not None:
        payload["exactCount"] = exact_count
    if viewer is not None:
        payload["viewerLogin"] = viewer
    path = repo / "fixture.json"
    path.write_text(json.dumps(payload), encoding="utf-8")
    return path


def run(pwsh: str, skill: Path, repo: Path, script: str, *args: str) -> subprocess.CompletedProcess:
    return run_script(pwsh, skill / "scripts" / script, args, repo)


def sync(
    pwsh: str,
    skill: Path,
    repo: Path,
    issues: list,
    exact_count=None,
    viewer=None,
) -> subprocess.CompletedProcess:
    fixture = write_fixture(repo, issues, exact_count=exact_count, viewer=viewer)
    return run(pwsh, skill, repo, "sync-github-tree.ps1", "-FromJson", str(fixture))


def read_tree(repo: Path) -> str:
    return (repo / ".issues" / "tree.md").read_text(encoding="utf-8")


def parse_tree(text: str) -> dict:
    """Tiny grammar reader: filter/summary/next + sections with rows."""
    out: dict = {"filter": None, "summary": {}, "next": None, "sections": []}
    current = None
    for line in text.split("\n"):
        if line.startswith("FILTER|"):
            out["filter"] = line[len("FILTER|") :]
        elif line.startswith("SUMMARY|"):
            for seg in line.split("|")[1:]:
                k, v = seg.split("=")
                out["summary"][k] = int(v)
        elif line.startswith("NEXT|"):
            out["next"] = line.split("|", 5)[1:]
        elif line.startswith("## THEME|"):
            f = line.split("|", 4)
            current = {"id": f[1], "priority": f[2], "status": f[3], "title": f[4], "rows": []}
            out["sections"].append(current)
        elif re.match(r"^ *- ", line):
            m = re.match(r"^( *)- (.*)$", line)
            assert m and current is not None, f"row outside a section: {line!r}"
            fields = m.group(2).split("|", 5)
            assert len(fields) == 6, f"malformed row: {line!r}"
            current["rows"].append(
                {
                    "depth": len(m.group(1)) // 3,
                    "id": fields[0],
                    "theme": fields[1],
                    "parent": fields[2],
                    "priority": fields[3],
                    "status": fields[4],
                    "title": fields[5],
                }
            )
    return out


def section(tree: dict, section_id: str) -> dict:
    for s in tree["sections"]:
        if s["id"] == section_id:
            return s
    raise AssertionError(f"section {section_id!r} missing in {tree['sections']}")


# --------------------------------------------------------------------------
# 1. Happy path: fixture -> tree.md -> issue-tree -Check -> render
# --------------------------------------------------------------------------

HAPPY_ISSUES = [
    # A theme IS an issue (references/ADR-0001): the theme record is the section
    # header, and membership is the native sub-issue relation.
    gh_issue(100, "Core", issue_type="Theme"),
    gh_issue(101, "Alpha main", labels=("priority:P0",), parent=100),
    gh_issue(102, "Alpha child", parent=101),
    gh_issue(103, "Beta milestone", milestone=(2, "v2.0"), parent=100),
    gh_issue(105, "Closed done", state="CLOSED", state_reason="COMPLETED", parent=101),
    gh_issue(106, "Closed dropped", state="CLOSED", state_reason="NOT_PLANNED", parent=100),
]


def test_happy_path_structure_gates_and_next(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, HAPPY_ISSUES)
    assert out.returncode == 0, out.stdout + out.stderr

    text = read_tree(repo)
    tree = parse_tree(text)

    # FILTER rides first (before summaries), single line, knob-composed.
    first = text.split("\n")[0]
    assert re.match(r"^FILTER\|is:issue AND created:>=\d{4}-\d{2}-\d{2}$", first)
    # SUMMARY key set and order, digits only, floor total = fetched.
    # `themes` counts emerged sections; the theme RECORD is the header, so the
    # six fetched issues become 1 theme + 5 rows.
    summary_line = text.split("\n")[1]
    assert summary_line.startswith(
        "SUMMARY|themes=1|issues=5|total=6|asOfEpoch="
    )
    assert re.search(
        r"\|asOfEpoch=\d{10}\|P0=1\|P1=0\|P2=0\|P3=0\|blocked=0\|cap=300\|lookback=365$",
        summary_line,
    )
    assert tree["summary"]["themes"] == 1 and tree["summary"]["issues"] == 5
    # §1.6 banner inputs: cap always; lookback only when the knob applied
    # (no temporal qualifier in this manifest's query).
    assert tree["summary"]["cap"] == 300
    assert tree["summary"]["lookback"] == 365

    # Section ids are issue numbers (references/ADR-0002): only themes emerge, so
    # milestone and repository buckets no longer exist as sections.
    assert [s["id"] for s in tree["sections"]] == ["0100"]

    # The theme record is the header; its own title/status supply the header.
    core = section(tree, "0100")
    assert core["title"] == "Core"

    # Nested child stays under its parent; closed rows sit after open rows.
    assert [(r["id"], r["depth"]) for r in core["rows"]] == [
        ("0101", 0),
        ("0102", 1),
        ("0105", 1),
        ("0103", 0),
        ("0106", 0),
    ]
    assert core["rows"][1]["parent"] == "0101"
    assert core["rows"][0]["parent"] == "0100" and core["rows"][0]["priority"] == "P0"
    # Unlabeled rows carry the literal "none" priority field.
    assert core["rows"][3]["priority"] == "none"
    assert core["rows"][4]["status"] == "not-planned"

    # NEXT = highest-priority actionable shown row.
    assert tree["next"] == ["0101", "0100", "P0", "todo", "Alpha main"]

    # Pipe both offline gates (github mode, per sketch 1.3).
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    assert "structurally consistent" in chk.stdout
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr
    assert "wrote .issues/tree.html" in rnd.stdout
    assert "fetched=6 shown=5 truncated=false total=6 (floor)" in out.stdout


# --------------------------------------------------------------------------
# 2. Open-under-closed promotion (critique F.4.1). Cross-theme promotion is
#    gone: theme resolution now FAILS a chain that crosses themes (ADR 0003).
# --------------------------------------------------------------------------

def test_promotion_open_under_closed(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [
        gh_issue(200, "Alpha", issue_type="Theme"),
        gh_issue(201, "Closed parent", state="CLOSED", state_reason="COMPLETED",
                 parent=200),
        gh_issue(202, "Open child", parent=201),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "issue #0202 is open under closed parent #0201" in out.stdout

    tree = parse_tree(read_tree(repo))
    assert [s["id"] for s in tree["sections"]] == ["0200"]
    # The open child becomes a root row of its section (parent kept as a hint)
    # so it sits in the open region, ahead of the closed parent.
    alpha = section(tree, "0200")
    assert [(r["id"], r["depth"]) for r in alpha["rows"]] == [("0202", 0), ("0201", 0)]
    assert alpha["rows"][0]["parent"] == "0201"

    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr


# --------------------------------------------------------------------------
# 3. cap+1 truncation flag (post-filter rule, F.1.3)
# --------------------------------------------------------------------------

def test_cap_plus_one_truncation_flag(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # A theme plus five members: the theme is the section header, the members
    # are the rows the cap counts.
    five = [gh_issue(100, "Core", issue_type="Theme")] + [
        gh_issue(n, f"Issue {n}", parent=100) for n in range(10, 15)
    ]

    # Cap binds: fetch = cap+1 = 4 (theme + 3 members), shown = cap = 3 rows.
    repo = make_repo(tmp_path, manifest(treeMaxIssues=3), name="capped")
    out = sync(pwsh_exe, skill, repo, five)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert tree["summary"]["issues"] == 3
    assert tree["summary"]["total"] == 4  # floor = fetched count
    assert "fetched=4 shown=3 truncated=true total=4 (floor)" in out.stdout
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr

    # Cap does not bind: no truncation flag, total = full fetch, and the six
    # fetched issues are 1 theme header + 5 rows.
    repo2 = make_repo(tmp_path, manifest(treeMaxIssues=10), name="uncapped")
    out2 = sync(pwsh_exe, skill, repo2, five)
    assert out2.returncode == 0, out2.stdout + out2.stderr
    tree2 = parse_tree(read_tree(repo2))
    assert tree2["summary"]["issues"] == 5 and tree2["summary"]["total"] == 6
    assert "fetched=6 shown=5 truncated=false" in out2.stdout


# --------------------------------------------------------------------------
# 4. stateReason status mapping table + NEXT absent when nothing actionable
# --------------------------------------------------------------------------

def test_status_mapping_table_and_next_absent(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [
        gh_issue(300, "Status theme", issue_type="Theme"),
        gh_issue(301, "plain open", parent=300),
        gh_issue(302, "labelled progress", labels=("status:in-progress",), parent=300),
        gh_issue(303, "completed", state="CLOSED", state_reason="COMPLETED", parent=300),
        gh_issue(304, "not planned", state="CLOSED", state_reason="NOT_PLANNED", parent=300),
        # closed + completed: the status: label override applies to OPEN only.
        gh_issue(305, "closed but labelled", state="CLOSED", state_reason="COMPLETED",
                 labels=("status:dropped",), parent=300),
        gh_issue(306, "bogus label", labels=("status:bogus",), parent=300),
        gh_issue(307, "closed no reason", state="CLOSED", state_reason=None, parent=300),
        gh_issue(308, "duplicate", state="CLOSED", state_reason="DUPLICATE", parent=300),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert (
        "status label 'status:bogus' is not one of "
        "draft/backlog/todo/in-progress/in-review/blocked/done/not-planned/duplicate/open/dropped"
    ) in out.stdout

    tree = parse_tree(read_tree(repo))
    rows = {r["id"]: r for s in tree["sections"] for r in s["rows"]}
    assert rows["0301"]["status"] == "todo", "an open issue defaults to the canonical todo"
    assert rows["0302"]["status"] == "in-progress"
    assert rows["0303"]["status"] == "done"
    assert rows["0304"]["status"] == "not-planned"
    assert rows["0305"]["status"] == "done", "override must not apply to closed issues"
    assert rows["0306"]["status"] == "todo", "invalid label falls back to the default"
    assert rows["0307"]["status"] == "done", "null stateReason defaults to done"
    assert rows["0308"]["status"] == "duplicate"
    assert tree["next"] is not None  # actionable rows exist here

    # All-closed repo -> no NEXT line at all.
    repo2 = make_repo(
        tmp_path,
        manifest(),
        name="closed-only",
    )
    closed = [
        gh_issue(310, "Closed theme", issue_type="Theme"),
        gh_issue(311, "only done", state="CLOSED", state_reason="COMPLETED", parent=310),
        gh_issue(312, "only dropped", state="CLOSED", state_reason="NOT_PLANNED", parent=310),
    ]
    out2 = sync(pwsh_exe, skill, repo2, closed)
    assert out2.returncode == 0, out2.stdout + out2.stderr
    text2 = read_tree(repo2)
    assert not any(line.startswith("NEXT|") for line in text2.split("\n"))
    chk2 = run(pwsh_exe, skill, repo2, "issue-tree.ps1", "-Check")
    assert chk2.returncode == 0, chk2.stdout + chk2.stderr


# --------------------------------------------------------------------------
# 4b. Native Issue.status (the supplemental fetch's fixture surface)
# --------------------------------------------------------------------------

def test_native_status_is_read_and_normalized(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The canonical source wins over the state approximation: an OPEN issue
    # whose native status is "In Review" renders in-review (not the todo
    # default), a CLOSED one whose native status says Not Planned renders
    # not-planned even though the issue-level stateReason says COMPLETED,
    # and an issue with no native status keeps the documented fallback.
    issues = [
        gh_issue(600, "Status theme", issue_type="Theme"),
        gh_issue(
            601, "in review", parent=600,
            status=native_status("In Review", "in_review"),
        ),
        gh_issue(
            602, "native beats reason", state="CLOSED",
            state_reason="COMPLETED", parent=600,
            status=native_status(
                "Not Planned", "not_planned",
                state="CLOSED", state_reason="NOT_PLANNED",
            ),
        ),
        gh_issue(603, "no native", parent=600),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    rows = {r["id"]: r for s in tree["sections"] for r in s["rows"]}
    assert rows["0601"]["status"] == "in-review"
    assert rows["0602"]["status"] == "not-planned"
    assert rows["0603"]["status"] == "todo"
    # Fixture mode: absent native status is the documented offline default,
    # so the network-only coverage warning must stay silent here.
    assert "no mappable native status" not in out.stdout


def test_status_label_still_overrides_native_status(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The status: label is explicit intent on open issues and is checked
    # BEFORE the native status - a repo that pins a label keeps its value
    # even when GitHub's own status says otherwise.
    issues = [
        gh_issue(610, "Label theme", issue_type="Theme"),
        gh_issue(
            611, "labelled", labels=("status:in-progress",), parent=610,
            status=native_status("Backlog", "backlog"),
        ),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    rows = {r["id"]: r for s in tree["sections"] for r in s["rows"]}
    assert rows["0611"]["status"] == "in-progress"


def test_native_status_disagreeing_with_state_is_discarded(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # An OPEN issue whose native status reads Done: refuse to guess, warn by
    # name, and fall back to the state approximation (todo). Also exercises
    # the category-key alias (key 'completed' normalizes to the token done).
    issues = [
        gh_issue(620, "Odd theme", issue_type="Theme"),
        gh_issue(
            621, "odd", parent=620,
            status=native_status(
                "Done", "completed", state="CLOSED", state_reason="COMPLETED"
            ),
        ),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert (
        "issue #0621: native status 'done' disagrees with state OPEN"
        " - approximated from state"
    ) in out.stdout, out.stdout
    tree = parse_tree(read_tree(repo))
    rows = {r["id"]: r for s in tree["sections"] for r in s["rows"]}
    assert rows["0621"]["status"] == "todo"


# --------------------------------------------------------------------------
# 5. `theme:` labels are the retired grouping model: the sync refuses them by
#    name (not merely ignoring them), and only the native theme type roots a
#    section whose id is the theme issue's number.
# --------------------------------------------------------------------------

def test_theme_labels_are_refused_by_name(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # A theme-typed root with a correctly parented child, but every issue also
    # carries the retired label. Ignoring the labels would emit a plausible
    # tree; ADR-0001 says the label is an error that names the fix, so the
    # sync must refuse and say "issue type", not just "resolves to no theme".
    issues = [
        gh_issue(400, "A theme", issue_type="Theme", labels=("theme:payments",)),
        gh_issue(401, "child", labels=("theme:payments",), parent=400),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "issue #0400: label 'theme:payments' is the retired grouping model" in out.stdout, out.stdout
    assert "'theme' ISSUE TYPE" in out.stdout, out.stdout
    assert "issue #0401: label 'theme:payments'" in out.stdout, out.stdout
    # One line per issue: the label error names the fix, so the generic
    # "resolves to no theme" symptom must not repeat it.
    assert "resolves to no theme" not in out.stdout, out.stdout
    assert not (repo / ".issues" / "tree.md").exists(), "a refused sync writes nothing"


def test_unlabelled_unthemed_issue_lands_in_the_no_theme_section(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # An issue whose chain never reaches a Theme is not guessed into one: it
    # collects in the explicit 'no-theme' section (with a warning), so a
    # snapshot scoped to an older milestone - whose issues predate the Theme
    # model - still renders every issue it fetched. The retired-label path is
    # untouched: a theme label still fails the run by name (test above).
    issues = [
        gh_issue(430, "A theme", issue_type="Theme"),
        gh_issue(432, "child", parent=430),
        gh_issue(431, "orphan"),
    ]
    repo = make_repo(tmp_path, manifest(), name="orphan")
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert (
        "1 fetched issue(s) resolve to no theme - collected in the 'no-theme' section"
        in out.stdout
    ), out.stdout
    tree = parse_tree(read_tree(repo))
    assert [s["id"] for s in tree["sections"]] == ["0430", "no-theme"]
    assert section(tree, "no-theme")["title"] == "Issues without a theme"
    assert [r["id"] for r in section(tree, "no-theme")["rows"]] == ["0431"]
    assert [r["id"] for r in section(tree, "0430")["rows"]] == ["0432"]
    assert tree["summary"]["themes"] == 2 and tree["summary"]["issues"] == 2

    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr


def test_parent_closure_resolves_a_theme_outside_the_fetched_slice(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # A milestone-scoped query can exclude a child's parent theme (the theme
    # lives in another milestone). The sync resolves the ancestor by number: it
    # becomes the section header, its child is a row of THIS snapshot, and the
    # ancestor itself is never emitted as a row of its own.
    issues = [
        gh_issue(500, "Child in this milestone", parent=503, milestone=(3, "Milestone 2701")),
        gh_issue(501, "Theme in this milestone", issue_type="Theme", milestone=(3, "Milestone 2701")),
        gh_issue(502, "Another child", parent=501, milestone=(3, "Milestone 2701")),
        gh_issue(503, "Theme in another milestone", issue_type="Theme", milestone=(2, "Milestone 2612")),
    ]
    # treeMaxIssues 2 -> fetch limit 3: the 4th fixture issue (the parent theme)
    # is outside the search slice and can only arrive through parent closure.
    repo = make_repo(tmp_path, manifest(treeMaxIssues=2), name="closure")
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    text = read_tree(repo)
    tree = parse_tree(text)
    assert [s["id"] for s in tree["sections"]] == ["0501", "0503"]
    assert [r["id"] for r in section(tree, "0503")["rows"]] == ["0500"]
    assert [r["id"] for r in section(tree, "0501")["rows"]] == ["0502"]
    all_rows = [r["id"] for s in tree["sections"] for r in s["rows"]]
    assert "0503" not in all_rows, "the closure ancestor is a header, never a row"
    # The closure theme keeps its own milestone in the metadata map.
    ms_line = next(line for line in text.split("\n") if line.startswith("MILESTONES|"))
    milestones = json.loads(ms_line.split("|", 1)[1])
    assert milestones["0503"] == "Milestone 2612"
    assert milestones["0500"] == "Milestone 2701"

    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr


def test_bare_theme_label_is_refused_too(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The bare `theme` label is the same retired model as `theme:<slug>`.
    issues = [
        gh_issue(410, "A theme", issue_type="Theme", labels=("theme",)),
        gh_issue(411, "child", parent=410),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "issue #0410: label 'theme' is the retired grouping model" in out.stdout, out.stdout


def test_unlabelled_theme_renders_under_its_issue_number(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # With no retired label anywhere the sync succeeds, and the section id is
    # the theme issue's padded number, not a slug.
    issues = [gh_issue(420, "A theme", issue_type="Theme"), gh_issue(421, "child", parent=420)]
    repo = make_repo(tmp_path, manifest(), name="clean")
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert [s["id"] for s in tree["sections"]] == ["0420"]
    assert [r["id"] for r in section(tree, "0420")["rows"]] == ["0421"]
    assert tree["summary"]["themes"] == 1 and tree["summary"]["issues"] == 1

    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 6. FILTER line -> dataJson.filter -> HTML (renderer extension E)
# --------------------------------------------------------------------------

def test_filter_line_roundtrip_into_html(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # Contains quotes, spaces and a </script> attempt: escaping must be the
    # renderer's ConvertTo-JsString path, never raw interpolation.
    query = 'is:issue label:"tech debt" </script>'
    issues = [gh_issue(500, "Filter theme", issue_type="Theme"), gh_issue(501, "Filtered issue", parent=500)]
    repo = make_repo(tmp_path, manifest(issueQuery=query))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    # Type class present in the user query -> knob suppressed and logged.
    assert "skipped knobs: is:issue" in out.stdout

    text = read_tree(repo)
    tree = parse_tree(text)
    expected = re.compile(r'^is:issue label:"tech debt" </script> AND created:>=\d{4}-\d{2}-\d{2}$')
    assert tree["filter"] is not None and expected.match(tree["filter"]), tree["filter"]
    assert text.split("\n")[0].startswith("FILTER|")

    # The FILTER line is not data for issue-tree's parser (still green) ...
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr

    # ... but the renderer picks it up into dataJson.filter, escaped.
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr
    html = (repo / ".issues" / "tree.html").read_text(encoding="utf-8")
    m = re.search(
        r'<script id="issue-tree-data" type="application/json">(.*?)</script>', html, re.S
    )
    assert m, "embedded data script tag missing"
    payload = m.group(1)
    data = json.loads(payload)
    assert data["filter"] == tree["filter"]
    # No raw '<' in the payload: ConvertTo-JsString neutralized </script>.
    assert "</script" not in payload
    assert "<" not in payload.replace("\\u003c", "").replace("\\u003e", "")
    assert r"</script>" in html, "the real closing tags of the template remain"


# --------------------------------------------------------------------------
# 7. @me -> login marker (disclosure in FILTER only) + resolution failure
# --------------------------------------------------------------------------

def test_me_marker_resolution_and_failure(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(600, "My theme", issue_type="Theme"), gh_issue(601, "Assigned to me", parent=600)]
    repo = make_repo(tmp_path, manifest(issueQuery="assignee:@me"))
    out = sync(pwsh_exe, skill, repo, issues, viewer="arisng")
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert tree["filter"].startswith("assignee:@me AND is:issue AND created:>=")
    assert tree["filter"].endswith(" @me→arisng"), tree["filter"]

    # Resolution failure fails loud and writes nothing.
    repo2 = make_repo(tmp_path, manifest(issueQuery="assignee:@me"), name="no-viewer")
    out2 = sync(pwsh_exe, skill, repo2, issues)  # fixture has no viewerLogin
    assert out2.returncode == 1, out2.stdout + out2.stderr
    assert "viewer login could not be resolved" in out2.stdout
    assert not (repo2 / ".issues" / "tree.md").exists()


# --------------------------------------------------------------------------
# 8. CRLF/control-char sanitization (audit C3 - silent truncation)
# --------------------------------------------------------------------------

def test_control_chars_sanitized(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [
        gh_issue(700, "Clean theme", issue_type="Theme"),
        gh_issue(701, "Line1\r\nLine2\x07End", parent=700),
        gh_issue(702, "label control", labels=("priority:P1\x02",), parent=700),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr

    text = read_tree(repo)
    assert "\r" not in text and "\x07" not in text and "\x02" not in text
    assert "Line1Line2End" in text, "control chars are stripped, not line-breaked"
    # The sanitized label is still recognized as priority:P1.
    assert "P1=1" in text.split("\n")[1]
    # Title stayed on ONE line: tree line count matches the grammar shape.
    tree = parse_tree(text)
    assert tree["summary"]["issues"] == 2

    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 9. subIssuesSummary shortfall + node shape warnings (F.0.2)
# --------------------------------------------------------------------------

def test_subissuessummary_shortfall_and_shape_warnings(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [
        gh_issue(800, "Epic theme", issue_type="Theme"),
        # Declares 3 sub-issues; only 2 node entries, 0 children fetched.
        gh_issue(801, "Epic", sub_issues=[{"number": 802}, {"number": 803}],
                 sub_summary_total=3, parent=800),
        gh_issue(804, "shape drift", sub_issues=[{"title": "no number here"}],
                 sub_summary_total=1, parent=800),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert (
        "issue #0801: subIssuesSummary.total=3 but only 0 child issue(s) in the fetched set"
        in out.stdout
    )
    assert "sub-issue node without a 'number' field (gh shape drift)" in out.stdout
    # Warnings never break the artifact.
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 10. parent:<NNNN> labels warn + native hierarchy still nests
# --------------------------------------------------------------------------

def test_parent_label_warns_native_hierarchy_works(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [
        gh_issue(900, "Label theme", issue_type="Theme"),
        gh_issue(901, "labelled parent", labels=("parent:0009",), parent=900),
        gh_issue(902, "native child", parent=901),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "label 'parent:0009' is unsupported (native gh sub-issues only) - ignored" in out.stdout

    tree = parse_tree(read_tree(repo))
    fallback = section(tree, "0900")
    # Label convention ignored (row is a root with '-'); native parent nests.
    assert [(r["id"], r["depth"], r["parent"]) for r in fallback["rows"]] == [
        ("0901", 0, "0900"),
        ("0902", 1, "0901"),
    ]
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 11. Compound guard refusals (sketch 1.2, message style of the siblings)
# --------------------------------------------------------------------------

def test_guard_refusals(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    cases = (
        (
            {"schemaVersion": 1, "tracker": "local-markdown", "issuesDir": ".issues"},
            "sync-github-tree: tracker 'local-markdown' is not github",
        ),
        (
            {"schemaVersion": 1, "tracker": "github", "treeSource": "local-markdown",
             "repo": REPO},
            "sync-github-tree: treeSource is 'local-markdown' - set treeSource: 'github'",
        ),
        (
            {"schemaVersion": 1, "tracker": "azure-devops", "org": "o", "project": "p"},
            "sync-github-tree: tracker 'azure-devops' is not github",
        ),
    )
    for i, (m, needle) in enumerate(cases):
        repo = make_repo(tmp_path, m, name=f"guard-{i}")
        out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1")
        assert out.returncode == 1, out.stdout + out.stderr
        assert needle in out.stdout, out.stdout
        assert not (repo / ".issues" / "tree.md").exists(), "refusal must write nothing"

    # Missing manifest fails closed with a pointer to the writer.
    repo = tmp_path / "no-manifest"
    repo.mkdir()
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1")
    assert out.returncode == 1
    assert "issue-tracker.json not found" in out.stdout


# --------------------------------------------------------------------------
# 12. Exact count (issueQuery only) + floor fallback with warning
# --------------------------------------------------------------------------

def test_exact_count_and_floor_fallback(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [
        gh_issue(1000, "Counting theme", issue_type="Theme"),
        gh_issue(1001, "One", parent=1000),
        gh_issue(1002, "Two", parent=1000),
    ]

    # exactCount stands in for the GraphQL call -> SUMMARY total is exact.
    repo = make_repo(tmp_path, manifest(issueQuery="label:x"), name="exact")
    out = sync(pwsh_exe, skill, repo, issues, exact_count=42)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert tree["summary"]["total"] == 42
    assert "total=42 (exact)" in out.stdout

    # Count unavailable -> fetched floor + flagged warning.
    repo2 = make_repo(tmp_path, manifest(issueQuery="label:x"), name="floor")
    out2 = sync(pwsh_exe, skill, repo2, issues)
    assert out2.returncode == 0, out2.stdout + out2.stderr
    tree2 = parse_tree(read_tree(repo2))
    assert tree2["summary"]["total"] == 3
    assert "exact count unavailable (fixture.exactCount absent) - using fetched floor" in out2.stdout
    assert "total=3 (floor)" in out2.stdout

    # Without issueQuery the count call is never consulted (documented
    # policy): exactCount in the fixture is ignored, floor wins.
    repo3 = make_repo(tmp_path, manifest(), name="no-query")
    out3 = sync(pwsh_exe, skill, repo3, issues, exact_count=99)
    assert out3.returncode == 0, out3.stdout + out3.stderr
    assert parse_tree(read_tree(repo3))["summary"]["total"] == 3


# --------------------------------------------------------------------------
# 13. Priority ordering: labeled first (rank), then unlabeled by number
# --------------------------------------------------------------------------

def test_priority_ordering_and_none_field(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [
        gh_issue(800, "Priority theme", issue_type="Theme"),
        gh_issue(801, "unlabeled", parent=800),
        gh_issue(802, "labeled p3", labels=("priority:P3",), parent=800),
        gh_issue(803, "labeled p0", labels=("priority:P0",), parent=800),
        gh_issue(804, "labeled p1", labels=("priority:P1",), parent=800),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    rows = tree["sections"][0]["rows"]
    # priority -> order -> number; unlabeled after every labeled row, by number.
    assert [r["id"] for r in rows] == ["0803", "0804", "0802", "0801"]
    assert rows[-1]["priority"] == "none"
    # P buckets count labeled rows only (the theme header carries none).
    assert tree["summary"]["P0"] == 1
    assert tree["summary"]["P1"] == 1
    assert tree["summary"]["P2"] == 0
    assert tree["summary"]["P3"] == 1


# --------------------------------------------------------------------------
# 14. treeMinPriority floor (post-fetch client filter)
# --------------------------------------------------------------------------

def test_min_priority_floor_filters_client_side(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [
        gh_issue(900, "Floor theme", issue_type="Theme"),
        gh_issue(911, "p0", labels=("priority:P0",), parent=900),
        gh_issue(912, "p1", labels=("priority:P1",), parent=900),
        gh_issue(913, "p2", labels=("priority:P2",), parent=900),
        gh_issue(914, "unlabeled", parent=900),
    ]
    repo = make_repo(tmp_path, manifest(treeMinPriority="P1"))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    # 3 rows fall below the floor: P2, unlabeled, and the unlabeled theme row.
    assert "treeMinPriority P1 dropped 3 fetched issue(s)" in out.stdout
    assert "fetched=5 shown=2 truncated=false" in out.stdout

    tree = parse_tree(read_tree(repo))
    assert tree["summary"]["issues"] == 2
    assert tree["summary"]["total"] == 5  # floor = fetched, before the filter
    rows = {r["id"] for s in tree["sections"] for r in s["rows"]}
    assert rows == {"0911", "0912"}
    # The theme's own record survives the floor as the section header.
    assert [s["id"] for s in tree["sections"]] == ["0900"]
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 15. -Repo override (regression: PS variables are case-insensitive, so a
#     local $repo once clobbered the -Repo param - caught by the live smoke)
# --------------------------------------------------------------------------

def test_repo_override_param(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    repo = make_repo(tmp_path, manifest())
    fixture = write_fixture(
        repo,
        [gh_issue(1230, "Override theme", issue_type="Theme"),
         gh_issue(1234, "Override issue", parent=1230)],
    )
    out = run(
        pwsh_exe,
        skill,
        repo,
        "sync-github-tree.ps1",
        "-FromJson",
        str(fixture),
        "-Repo",
        "other/repo",
    )
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    # The override owns the fetch target; the section is the theme's number,
    # never a repo bucket.
    assert [s["id"] for s in tree["sections"]] == ["1230"]
    assert tree["sections"][0]["rows"][0]["id"] == "1234"
    assert tree["filter"] is not None
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 16. Empty fetch still emits a renderable fallback section
# --------------------------------------------------------------------------

def test_empty_fetch_emits_fallback_section(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, [])
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert tree["summary"]["themes"] == 1
    assert tree["summary"]["issues"] == 0
    assert tree["summary"]["total"] == 0
    assert tree["next"] is None
    assert [s["id"] for s in tree["sections"]] == [f"{REPO} issues"]
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr


# --------------------------------------------------------------------------
# 17. SUMMARY cap/lookback keys (banner inputs): cap always; lookback only
#     when the knob applied - a temporal issueQuery suppresses the append
# --------------------------------------------------------------------------

def test_summary_cap_and_lookback_keys(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # No issueQuery -> the lookback knob applies and both keys ship.
    repo = make_repo(tmp_path, manifest())
    pair = [gh_issue(1300, "Cap theme", issue_type="Theme"), gh_issue(1301, "Plain", parent=1300)]
    out = sync(pwsh_exe, skill, repo, pair)
    assert out.returncode == 0, out.stdout + out.stderr
    tree = parse_tree(read_tree(repo))
    assert tree["summary"]["cap"] == 300
    assert tree["summary"]["lookback"] == 365

    # Temporal qualifier in issueQuery -> created: knob suppressed (the lib
    # records the skipped append) -> lookback key omitted, cap still ships.
    repo2 = make_repo(
        tmp_path, manifest(issueQuery="updated:<2026-01-01 label:x"), name="temporal"
    )
    windowed = [gh_issue(1310, "Windowed theme", issue_type="Theme"),
                gh_issue(1302, "Windowed", parent=1310)]
    out2 = sync(pwsh_exe, skill, repo2, windowed)
    assert out2.returncode == 0, out2.stdout + out2.stderr
    tree2 = parse_tree(read_tree(repo2))
    assert tree2["summary"]["cap"] == 300
    assert "lookback" not in tree2["summary"], "suppressed knob must not emit lookback"
    assert "created:>" not in tree2["filter"], tree2["filter"]

    # Both shapes stay digits-only grammar (single SUMMARY line, cap last).
    summary_lines = [
        ln for ln in read_tree(repo2).split("\n") if ln.startswith("SUMMARY|")
    ]
    assert len(summary_lines) == 1
    assert re.search(r"\|cap=300$", summary_lines[0]), summary_lines[0]
    chk = run(pwsh_exe, skill, repo2, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --------------------------------------------------------------------------
# 9. Theme status under github mode: derived by sync, never gated
# --------------------------------------------------------------------------
# github mode has no authored theme status to validate: a `## THEME` header's
# status is *derived* by the sync from all of the theme's member rows
# (actionable-wins: open if any member is live, done if any is done, else
# dropped). The local-markdown rule that a theme's status must match its
# completion therefore cannot apply here - there is no input to contradict -
# and issue-tree.ps1 must keep accepting a header that disagrees with the rows
# it happens to render. These tests pin both halves.

THEME_HEADER = re.compile(r"^## THEME\|([^|]+)\|([^|]+)\|([^|]+)\|")


def theme_status(text: str, section_id: str) -> str:
    for line in text.split("\n"):
        m = THEME_HEADER.match(line)
        if m and m.group(1) == section_id:
            return m.group(3)
    raise AssertionError(f"no THEME header for {section_id!r} in:\n{text}")


@pytest.mark.parametrize(
    ("members", "expected"),
    [
        # All done -> the theme is done (the state the local gate demands).
        ([("done", "COMPLETED"), ("done", "COMPLETED")], "done"),
        # One live member wins over any number of closed ones.
        ([("done", "COMPLETED"), ("open", None)], "open"),
        ([("open", None), ("in-progress", None)], "open"),
        # All not-planned -> not-planned, and that token alone.
        ([("dropped", "NOT_PLANNED"), ("dropped", "NOT_PLANNED")], "not-planned"),
        # done outranks the closed-without-completing tokens: the header only
        # says 'not-planned' when nothing in the theme was actually completed.
        ([("done", "COMPLETED"), ("dropped", "NOT_PLANNED")], "done"),
    ],
    ids=["all-done", "open-beats-done", "open-beats-in-progress", "all-not-planned", "done-beats-not-planned"],
)
def test_theme_status_is_derived_from_members(
    tmp_path: Path, pwsh_exe: str, skill: Path, members: list, expected: str
) -> None:
    # The theme issue itself is closed so the members decide the derived
    # header status (a theme's own live state would win over its members).
    theme_reason = "NOT_PLANNED" if expected in ("dropped", "not-planned") else "COMPLETED"
    issues = [
        gh_issue(
            900,
            "Derived theme",
            state="CLOSED",
            state_reason=theme_reason,
            issue_type="Theme",
        )
    ]
    for offset, (state, reason) in enumerate(members):
        issues.append(
            gh_issue(
                910 + offset,
                f"member {offset}",
                state="CLOSED" if reason else "OPEN",
                state_reason=reason,
                parent=900,
            )
        )
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert theme_status(read_tree(repo), "0900") == expected


def test_github_mode_accepts_header_status_contradicting_visible_rows(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # A committed tree whose header says 'open' while the cap only let done
    # rows through: the local rule would call that a contradiction, but here
    # the header derives from members the cap hid, so the gate must stay green.
    repo = make_repo(tmp_path, manifest())
    (repo / ".issues").mkdir(exist_ok=True)
    (repo / ".issues" / "tree.md").write_text(
        "SUMMARY|themes=1|issues=2|total=3|asOfEpoch=1763630400"
        "|P0=0|P1=0|P2=0|P3=0|blocked=0|cap=2|lookback=365\n"
        "\n"
        "## THEME|T-cap|none|open|Cap-hidden live member\n"
        "\n"
        "- 0901|T-cap|-|none|done|Visible done\n"
        "   - 0902|T-cap|0901|none|done|Visible done child\n",
        encoding="utf-8",
    )
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr
    assert "structurally consistent" in chk.stdout


def test_open_child_under_closed_parent_is_promoted_above_the_cap(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The cap can never hide live work: an open child of a closed root is
    # promoted into the section's open region, so the header's derived status
    # and the rendered rows always agree about what is still live.
    issues = [
        gh_issue(920, "Workstream", state="CLOSED", state_reason="COMPLETED", issue_type="Theme"),
        gh_issue(923, "closed root", state="CLOSED", state_reason="COMPLETED", parent=920),
        gh_issue(921, "open child", parent=923),
        gh_issue(922, "done sibling", state="CLOSED", state_reason="COMPLETED", parent=920),
    ]
    repo = make_repo(tmp_path, manifest(treeMaxIssues=2))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "promoted to its section" in out.stdout
    text = read_tree(repo)
    assert theme_status(text, "0920") == "open"
    tree = parse_tree(text)
    assert [r["id"] for r in tree["sections"][0]["rows"]][:1] == ["0921"]
    chk = run(pwsh_exe, skill, repo, "issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


# --- Native issue type: fetched as `issueType`, enforced against issueTypes ---

def test_sync_warns_when_native_type_is_outside_the_taxonomy(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # GitHub's `type` is classification (graphql `issueType`, REST `type`), NOT a
    # label. The row grammar has no type slot, so the sync enforces the manifest
    # vocabulary instead of rendering the value.
    repo = make_repo(
        tmp_path, manifest(issueTypes=["task", "bug", "feature", "theme"]), name="typed"
    )
    theme = gh_issue(1200, "Typed theme", issue_type="Theme")
    issue = gh_issue(1201, "Typed bug", parent=1200)
    issue["issueType"] = {"id": "IT_1", "name": "Bug", "description": None, "color": "RED"}
    spike = gh_issue(1202, "A spike", parent=1200)
    spike["issueType"] = {"id": "IT_2", "name": "Spike", "description": None, "color": "GRAY"}
    untyped = gh_issue(1203, "No type at all", parent=1200)

    out = sync(pwsh_exe, skill, repo, [theme, issue, spike, untyped])
    assert out.returncode == 0, out.stdout + out.stderr
    # Matching type (case-insensitively normalised) is silent; the unknown one warns.
    assert "issue #1201" not in out.stdout
    assert "issue #1203" not in out.stdout
    assert "issue #1202: issue type 'spike' is outside the configured issueTypes" in out.stdout
    assert "task, bug, feature, theme" in out.stdout


def test_sync_silent_when_no_type_is_set(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # A repo that never adopted issue types must sync without noise.
    repo = make_repo(tmp_path, manifest(), name="untyped")
    out = sync(pwsh_exe, skill, repo, [gh_issue(1300, "Untyped theme", issue_type="Theme"),
                                       gh_issue(1301, "Untyped", parent=1300)])
    assert out.returncode == 0, out.stdout + out.stderr
    assert "issue type" not in out.stdout


def test_sync_refuses_a_child_repeating_its_parents_type(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # The same rule as the local gate, on the native parent chain: a typed child
    # may not repeat its typed parent's type (references/issue-field-contract.md).
    # The refusal lands before any tree file is written.
    issues = [
        gh_issue(1400, "Typed theme", issue_type="Theme"),
        gh_issue(1401, "Task parent", issue_type="Task", parent=1400),
        gh_issue(1402, "Task child", issue_type="Task", parent=1401),
    ]
    repo = make_repo(tmp_path, manifest(issueTypes=["task", "bug", "feature", "theme"]))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "same type" in out.stdout, out.stdout
    assert "no tree written" in out.stdout, out.stdout
    assert not (repo / ".issues" / "tree.md").exists()

    # A different type (Bug under Task) is legal: the rule is equality, not depth.
    fixed = list(issues)
    fixed[-1] = gh_issue(1402, "Bug child", issue_type="Bug", parent=1401)
    repo2 = make_repo(tmp_path, manifest(issueTypes=["task", "bug", "feature", "theme"]), name="fixed")
    out2 = sync(pwsh_exe, skill, repo2, fixed)
    assert out2.returncode == 0, out2.stdout + out2.stderr
    assert (repo2 / ".issues" / "tree.md").exists()

# --- githubQueryPresets ------------------------------------------------------

MULTI_PRESET = {
    "githubQueryPresets": [
        {"name": "all", "query": "is:issue", "default": True},
        {"name": "open", "query": "is:issue state:open"},
    ]
}


def tree_path(repo: Path, preset: str) -> Path:
    return repo / ".issues" / f"tree.{preset}.md"


def test_plain_run_syncs_only_the_default_preset(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert tree_path(repo, "all").exists()
    assert not tree_path(repo, "open").exists()


def test_preset_all_syncs_every_preset_from_one_asof(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1", "-FromJson", str(write_fixture(repo, issues)), "-Preset", "all")
    assert out.returncode == 0, out.stdout + out.stderr
    as_of = set()
    for preset in ("all", "open"):
        text = tree_path(repo, preset).read_text(encoding="utf-8")
        as_of.add(re.search(r"asOfEpoch=(\d+)", text).group(1))
    # One run shares one asOf anchor, so every snapshot is the same moment.
    assert len(as_of) == 1, as_of


def test_unknown_preset_fails_with_the_known_names(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1", "-FromJson", str(write_fixture(repo, [])), "-Preset", "nope")
    assert out.returncode == 1
    assert "preset 'nope' is not one of: all, open (or all)" in out.stdout, out.stdout


def test_single_preset_keeps_the_classic_tree_file(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(githubQueryPresets=[{"name": "all", "query": "is:issue", "default": True}]))
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert (repo / ".issues" / "tree.md").exists()
    assert not tree_path(repo, "all").exists()


def test_render_embeds_every_preset_and_switches_default(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1", "-FromJson", str(write_fixture(repo, issues)), "-Preset", "all")
    assert out.returncode == 0, out.stdout + out.stderr
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr
    html = (repo / ".issues" / "tree.html").read_text(encoding="utf-8")
    data = json.loads(re.search(r'<script id="issue-tree-data" type="application/json">(.*?)</script>', html, re.S).group(1))
    assert [p["name"] for p in data["presets"]] == ["all", "open"]
    assert data["defaultPreset"] == "all"
    # Each preset carries its own snapshot, never a shared fetch.
    assert all("summary" in p and "themes" in p for p in data["presets"])
    chk = run(pwsh_exe, skill, repo, "render-issue-tree.ps1", "-Check")
    assert chk.returncode == 0, chk.stdout + chk.stderr


def test_render_fails_on_an_orphan_snapshot(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1", "-FromJson", str(write_fixture(repo, issues)), "-Preset", "all")
    assert out.returncode == 0, out.stdout + out.stderr
    (repo / ".issues" / "tree.retired.md").write_text("FILTER|is:issue`n", encoding="utf-8")
    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 1
    assert "orphan snapshot '.issues/tree.retired.md'" in rnd.stdout, rnd.stdout

def test_freshness_hours_warns_when_the_previous_snapshot_is_old(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    # treeFreshnessHours is advisory: an old committed snapshot is reported,
    # never blocked, and the sync still writes the fresh one.
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(treeFreshnessHours=1))
    (repo / ".issues").mkdir(exist_ok=True)
    (repo / ".issues" / "tree.md").write_text(
        "SUMMARY|themes=1|issues=1|total=1|asOfEpoch=1000000000"
        "|P0=0|P1=0|P2=0|P3=0|blocked=0|cap=300|lookback=365\n",
        encoding="utf-8",
    )
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "warning: previous snapshot .issues/tree.md was" in out.stdout
    assert "threshold 1h" in out.stdout


def test_freshness_hours_is_silent_for_a_fresh_snapshot(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(treeFreshnessHours=24))
    (repo / ".issues").mkdir(exist_ok=True)
    (repo / ".issues" / "tree.md").write_text(
        "SUMMARY|themes=1|issues=1|total=1|asOfEpoch=4102444800"
        "|P0=0|P1=0|P2=0|P3=0|blocked=0|cap=300|lookback=365\n",
        encoding="utf-8",
    )
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "previous snapshot" not in out.stdout


def test_each_preset_syncs_its_own_query(tmp_path: Path, pwsh_exe: str, skill: Path) -> None:
    # issueQuery is only the default preset's query: the second preset must
    # carry its own FILTER line, never the first one's view.
    issues = [gh_issue(700, "Theme", issue_type="Theme"), gh_issue(701, "Child", parent=700)]
    repo = make_repo(tmp_path, manifest(**MULTI_PRESET))
    out = run(pwsh_exe, skill, repo, "sync-github-tree.ps1", "-FromJson", str(write_fixture(repo, issues)), "-Preset", "all")
    assert out.returncode == 0, out.stdout + out.stderr
    all_filter = tree_path(repo, "all").read_text(encoding="utf-8").split("\n")[0]
    open_filter = tree_path(repo, "open").read_text(encoding="utf-8").split("\n")[0]
    assert "state:open" not in all_filter, all_filter
    assert "state:open" in open_filter, open_filter


def test_sync_emits_milestone_and_type_metadata_for_the_renderer(
    tmp_path: Path, pwsh_exe: str, skill: Path
) -> None:
    issues = [
        gh_issue(100, "Core", issue_type="Theme", milestone=(3, "Milestone 2701")),
        gh_issue(101, "Latest bug", issue_type="Bug", milestone=(3, "Milestone 2701"), parent=100),
        gh_issue(102, "Older task", issue_type="Task", milestone=(2, "Milestone 2612"), parent=100),
        gh_issue(103, "Unmilestoned chore", issue_type="Chore", parent=100),
    ]
    repo = make_repo(tmp_path, manifest())
    out = sync(pwsh_exe, skill, repo, issues)
    assert out.returncode == 0, out.stdout + out.stderr
    text = read_tree(repo)
    ms_lines = [line for line in text.splitlines() if line.startswith("MILESTONES|")]
    type_lines = [line for line in text.splitlines() if line.startswith("TYPES|")]
    assert len(ms_lines) == 1, text
    assert len(type_lines) == 1, text
    milestones = json.loads(ms_lines[0].split("|", 1)[1])
    types = json.loads(type_lines[0].split("|", 1)[1])
    assert milestones == {
        "0100": "Milestone 2701",
        "0101": "Milestone 2701",
        "0102": "Milestone 2612",
    }
    assert types == {"0100": "theme", "0101": "bug", "0102": "task", "0103": "chore"}

    # The metadata lines sit after SUMMARY, so the existing line contract holds.
    lines = text.splitlines()
    assert lines[0].startswith("FILTER|")
    assert lines[1].startswith("SUMMARY|")
    assert lines[2].startswith("MILESTONES|")
    assert lines[3].startswith("TYPES|")

    rnd = run(pwsh_exe, skill, repo, "render-issue-tree.ps1")
    assert rnd.returncode == 0, rnd.stdout + rnd.stderr
    html = (repo / ".issues" / "tree.html").read_text(encoding="utf-8")
    data = json.loads(re.search(r'<script id="issue-tree-data" type="application/json">(.*?)</script>', html, re.S).group(1))
    theme = data["themes"][0]
    assert theme["milestone"] == "Milestone 2701"
    rows = {row["id"]: row for row in theme["children"]}
    assert rows["0101"]["milestone"] == "Milestone 2701"
    assert rows["0101"]["type"] == "bug"
    assert rows["0102"]["milestone"] == "Milestone 2612"
    assert rows["0102"]["type"] == "task"
    assert "milestone" not in rows["0103"]
    assert rows["0103"]["type"] == "chore"
