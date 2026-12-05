# Consumer mode — file the upstream issue

Read this when step 0 of [SKILL.md](../SKILL.md) found no usable clone, or the
user asked to report the defect rather than fix it. The output is exactly one
issue on `arisng/github-copilot-fc`; nothing is cloned, edited, or pushed.

The issue is not free-form prose. The upstream repo tracks work with the
`issue-tracking` skill in `tracker: github` mode, so an issue that ignores those
conventions lands in a state the maintainer has to repair by hand before it can
be triaged. Four things must be right.

## 1. Choose the issue type (not a label)

GitHub's issue type is a first-class single-select field; grouping and status are
separate axes. The upstream taxonomy is `task`, `bug`, `feature`, `theme` — pick
one and pass it with `gh issue create --type`.

| The finding | Type |
|---|---|
| A skill is broken: wrong command, stale path, a step that fails | `bug` |
| A skill is incomplete or should cover a new case | `feature` |
| A mechanical chore with no behavior change | `task` |
| A group of related findings under one workstream | `theme` |

Never express the type with a label. `bug`/`enhancement` labels exist on the repo
but the tracker reads `issueType`, and a label-only issue arrives with a null
type — the sync warns and the tree shows nothing.

## 2. Attach it to a theme (native sub-issue)

Every non-theme issue must resolve to exactly one theme, or the upstream tree
refuses to guess (ADR 0003) and the issue is invisible in the tree view. A theme
is an issue with the `theme` type whose children are native sub-issues — never a
`theme:` label (that is a hard error upstream).

```powershell
# Is there already a theme for this area?
gh issue list --repo arisng/github-copilot-fc --state open --json number,title,issueType,labels
```

- A fitting theme exists → file the issue with `--parent <theme-number>`.
- None exists, and this is the first finding in that area → file a `theme` issue
  first (title names the workstream, body states its intent), then file the finding
  with `--parent <new-theme-number>`.
- A theme needs an open child; do not open an empty theme for one finding you
  intend to drop.

`New-UpstreamIssue.ps1` reads the same data and tells you whether `-Theme <n>`
is required, but it will not invent a theme silently.

## 3. Priority and status are labels

The upstream tree sorts by these label families; an unlabeled issue sorts last as
`none`.

| Label | Meaning | When |
|---|---|---|
| `priority:P0` | urgent — blocks a workflow | the skill fails in the common path |
| `priority:P1` | next | a documented step is wrong |
| `priority:P2` | default | missing coverage, misleading wording |
| `priority:P3` | backlog | polish, a doc nit |

`New-UpstreamIssue.ps1` ensures the label exists (`gh label create` when missing)
before creating, because `gh issue create --label` fails on an unknown label.
Status stays `open` at file time; `status:*` overrides belong to triage, not to
the reporter.

## 4. Write the body so it can be accepted

The upstream template for each non-theme type requires three sections — Summary,
Acceptance Criteria, Notes — and an issue only counts as actionable when "done"
is observable. A placeholder (`TBD`, `<outcome>`) is refused; the factory gate
that triages these issues fails the whole run on one.

```markdown
## Summary

<skill> v<version>: <observed> vs <expected>. <one line of impact>.

## Acceptance Criteria

- [ ] <an observable condition that fails today and passes once fixed>

## Notes

Evidence:
- command: `<exact command>`
- observed: `<exact output>`
- expected: `<what the skill should have done>`
- factory location: `skills/<name>/SKILL.md` step <n> (installed <version>, source <commit>)
- drift: `SUMMARY|<n>|<reason>` from Get-SkillDrift.ps1
```

Write each acceptance criterion as the *consumer's* observation turning green — a
command that stops failing, a link that resolves, a step that completes — not the
edit being made. "Add a branch to step 4" is not acceptance criteria; "step 4
completes on a repo with no remote" is.

`New-UpstreamIssue.ps1` composes exactly this body, validates the acceptance
criterion is written, and prints the `gh` command on `-DryRun` so you can read
it before it posts.

## Filing, then verifying

```powershell
pwsh <skill-folder>/scripts/New-UpstreamIssue.ps1 -Skill <name> -Type bug `
    -Title "<one line>" -Summary "<observed vs expected>" `
    -Acceptance "step 4 completes on a repo with no remote" `
    -Command "pwsh ~/.agents/skills/<name>/scripts/foo.ps1" `
    -Observed "..." -Expected "..." -Theme <theme-number> -DryRun
```

Drop `-DryRun` to file. Then prove the shape landed:

```powershell
gh issue view <n> --repo arisng/github-copilot-fc --json number,title,issueType,labels,parent
```

The issue must show the chosen `issueType`, the `priority:*` label, and the theme
as its parent. Hand the URL to the user.

## Guardrails

1. **Search before filing.** `New-UpstreamIssue.ps1` dedupes on the title and on
   the `<skill>` prefix; a duplicate is a triage cost, not a report.
2. **One defect per issue.** Two symptoms in one body cannot be accepted or
   dropped independently.
3. **No private detail.** The upstream repo is public: strip consumer repo names,
   internal hosts, credentials, and file contents. Name the behavior, not the
   confidential path.
4. **A stale install is not an upstream bug.** When drift shows the installed
   copy lags the factory, tell the user to `npx skills update <name> -g -y`
   first, and only file if the defect survives that.
5. **Do not open a theme per finding.** A theme is a workstream; add the finding
   to an existing one when the area already has a theme.
