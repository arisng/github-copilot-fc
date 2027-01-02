# Issue templates — enforced file shapes (issue-tracking skill)

Both stores have enforced templates: `local-markdown` files conform to a
**markdown issue template** (the frontmatter it may and must carry, and the
body sections it must keep), and `github` issues conform to the repo's
**GitHub Issue Forms** (`.github/ISSUE_TEMPLATE/*.yml`). Templates follow the
**industry convention for GitHub issue templates** — a markdown file with YAML
frontmatter (`name`, `about`, `title`, `labels`, `assignees`) plus a markdown
body — extended with the keys this skill needs to stamp and enforce issue
files. The gate (`issue-tree.ps1`, local mode) validates every file against its
template and fails closed; `issue-template.ps1` and `issue-filing-guard.ps1`
enforce the GitHub Issue Forms side.

## Issue types and containment (theme vs epic)

**Two orthogonal axes, deliberately kept apart** — this mirrors GitHub, where
issue *type* is a first-class single-select field that is **not** a label, and
grouping is expressed by the native sub-issue relation (locally: the
`theme:`/`parent:` links):

| axis | carried by | meaning |
|---|---|---|
| **classification** | `type:` frontmatter | *what kind of work this is* — one value from the configured taxonomy |
| **grouping** | `type: theme` marks the root; `theme:`/`parent:` links carry membership | *which workstream it belongs to* |

### The `type` taxonomy

The default taxonomy is **GitHub's own default issue-type vocabulary**:
`task`, `bug`, `feature`. A consumer repo replaces it wholesale by listing its
own types in the manifest:

```json
{ "issueTypes": ["task", "bug", "feature", "root-cause", "spike"] }
```

Rules: lowercase kebab-case names, no duplicates, at most **25** per repo
(GitHub's per-owner ceiling). Every configured type must resolve to a template —
a shipped default or a registered override — so configuring a type the skill
ships nothing for is a gate error until you register one.

`epic`, `chore` and `theme` ship as **opt-in extension types** (templates under
`assets/issue-templates/extensions/`). They are resolvable only when listed in
`issueTypes`; they are not part of the default vocabulary because GitHub does not
ship them.

### Grouping is the `theme` issue type

A record is a **theme root** when its `type` IS the theme type:

```yaml
type: theme
```

Labels carry **no grouping meaning** — that is ADR-0001's whole point. A
`theme` or `theme:<slug>` label is the **retired** model, and a task labelled
`theme` is just a task with no theme: the gate refuses it as a `theme:` target
(`theme 'NNNN' is not a theme root`). `type: theme` is the one and only root
marker, locally exactly as the native `theme` issue type is on GitHub;
`labels:` stays an ordinary field for everything else (`area:core`,
`priority:high`, …).

The rest of the tree rules are unchanged:

- **`theme` is the root grouping and the superset.** Every non-root issue must
  resolve to exactly one theme, directly (`theme: NNNN`) or through a `parent:`
  chain. A `theme:` value may only point at a theme root. A theme root must not
  declare `theme:` or `parent:`, and must have at least one active child *and* a
  status that matches its completion.
- **`epic` is an intermediate grouping inside a theme** — an optional mid-level
  bundle of that theme's work. When `epic` is enabled, an epic must itself
  resolve to a theme, and an epic never nests under another epic (a child may
  not repeat its parent's type).

Containment order: **theme ⊃ epic ⊃ task/bug/chore**. Model one workstream as a
theme, not an epic; add an epic only when a theme's work needs an intermediate
grouping. Only the theme root is gated as a *depth* rule — a mis-nested epic
(parented by a task or chore) passes `-Check`, so the order below `theme` is a
convention to honour, not an enforced rule. **Type equality is gated**, though:
a child may not repeat its parent's `type` (any taxonomy type, untyped side
exempt), in the local gate and the GitHub sync alike
([issue-field-contract.md](issue-field-contract.md#parent-and-child-types-differ)).

### A theme closes with its work

The gate ties a theme's `status` to its completion, in both directions: a theme at
100% must carry a **settled** status (`done`, `not-planned`, `duplicate` or
`dropped`), and a theme marked `done` must be at 100%.
Completion is the HTML view's formula — `done / (children − excluded)`, where
excluded is every child closed without completing (`not-planned`, `duplicate`,
`dropped`), an all-excluded theme being vacuously complete — so the number next
to the theme in `tree.html` and the verdict from `issue-tree.ps1 -Check` can
never disagree. Every other child (live statuses, including `blocked`) is
remaining work. The rule is **enforced, not derived**: `status` stays the authored
value and an inconsistent state is an error, not silently rewritten. Epics are not
status boundaries, so no equivalent rule applies to them. Buckets and the full
status table: [issue-field-contract.md](issue-field-contract.md).

**This applies to `local-markdown` only.** Under `tracker: github` +
`treeSource: github` there is no authored theme status to check: the sync
*derives* each `## THEME` header from all of that theme's member rows
(open if any member is live, `done` if any was completed, a settled token only
when nothing was), and the cap can never hide live work because an open child of a
closed parent is promoted into the section's open region. So the contradiction
this rule forbids cannot be produced, and `issue-tree.ps1 -Check` correctly stays
a structural check that accepts a header disagreeing with the rows the cap
happened to render. Do not "fix" that by porting the rule: a github-mode header
may legitimately disagree with its visible rows. The full cross-tracker picture
is [tracker-matrix.md](tracker-matrix.md).

## Where templates live

| Set | Location | Owned by |
|---|---|---|
| Skill defaults (one per default type) | `assets/issue-templates/<type>.md` in this skill | this skill |
| Extension types (opt-in) | `assets/issue-templates/extensions/<type>.md` | this skill |
| Consumer overrides | `issueTemplatesDir` in the consumer repo (default `.github/ISSUE_TEMPLATE/`, GitHub's conventional location) | the consumer repo |

Resolution per configured issue type: a template registered in the manifest's
`issueTemplateOverrides` wins; otherwise the shipped default for that type is
used (from `assets/issue-templates/`, or `extensions/` for an extension type);
otherwise the gate fails and asks for a registration. Files in
`issueTemplatesDir` that are not registered are ignored by the local store gate
(they may be GitHub-native templates for github.com's own issue UI).

## GitHub Issue Forms (`tracker: github`)

GitHub Issue Forms are validated by the github.com web UI only; `gh issue create`
and the API bypass every `validations.required` rule. Under `tracker: github` the
skill reads `.github/ISSUE_TEMPLATE/*.yml` (`config.yml` excluded) and derives
from each form:

- **`TitlePrefix`** — the bracketed prefix of the form's `title:` (for example
  `[Task]`); every form's prefix must be unique.
- **`RequiredSections`** — the `attributes.label` of each field with
  `validations.required: true`, in form order, checked as `## <label>` headings
  (case-insensitive, ignoring fenced code blocks).

`issue-template.ps1` supports `-List`, `-Validate`, `-Show <form|prefix>` and
`-Check -Title <draft> [-Body <text> | -BodyFile <path>] [-Form <stem>]` for
this mode. `issue-filing-guard.ps1` enforces the same shape at the tool edge on
`gh issue create`: the `--title` must start with one of the form prefixes, and
when the body is knowable (a literal `--body` or a readable `--body-file`; a
here-string or variable body is skipped deliberately), it must carry every
required section. A `--type Theme` statement is exempt from the form mirroring
(no Issue Form exists for the Theme type), as it is from the parent
requirement. `-List` and `-Validate` report `FORM` errors instead of
`TEMPLATE` errors; a repo with no Issue Forms imposes no title/body constraint.

### The Acceptance Criteria Status Surface

`## Acceptance criteria` checkboxes in the **issue body** are the single record
of criterion status. Tick what is satisfied by editing the body
(`gh issue edit <n> --body-file`), never by a comment asserting it; ticking and
closing are separate decisions. Every acceptance-criteria heading in a draft
issue body must carry at least one written checklist item (`- [ ] ...` with real
content, not a placeholder such as `TBD` or `<outcome>`) — the same rule as the
local store's `checklistSections` gate.

A pull request body must **not** restate the acceptance criteria: a copied
checklist becomes a second record that drifts the moment either is edited. A
pull request body references the issue and states that the criteria are
recorded and ticked there. `pr-body-acceptance-criteria-guard.ps1`, installed by
`wire-pr-body-guard.ps1` (and by `issue-tracker-init.ps1 -Apply`), denies
`gh pr create` / `gh pr edit` whose body carries an acceptance-criteria
heading.

An issue body edit must also keep its line structure.
`issue-body-format-guard.ps1`, installed by `wire-body-format-guard.ps1` (and by
`issue-tracker-init.ps1 -Apply`), denies `gh issue create` / `gh issue edit`
whose body arrives collapsed onto one line — for example a PowerShell line array
passed bare to `[IO.File]::WriteAllText` or interpolated into `--body`, which
joins the lines with `$OFS` — and names the explicit `-join` fix.

All three github guards share one upgrade check: `wire-guards.ps1 -Check`
reports `MISSING`/`STALE` across them and `wire-guards.ps1 -Apply` refreshes
every wired copy and registration.

## Template format

```markdown
---
name: Bug report
about: File a defect to fix
title: "[Bug] "
labels: [bug]
assignees: []
type: bug
status: todo
priority: P2
requiredFields: severity
optionalFields: component
checklistSections: Acceptance Criteria
---

## Summary

Observed vs expected behavior.

## Acceptance Criteria

- [ ] The reported reproduction no longer occurs

## Notes

Triage findings, evidence checks, and decisions (append-only).
```

### Frontmatter keys

| key | required | meaning |
|---|---|---|
| `name` | **yes** | template display name (GitHub convention) |
| `about` | **yes** | one-line purpose; `description` is accepted as an alias (GitHub markdown templates use `about`, issue forms use `description`) |
| `type` | **yes** | the issue `type:` this template stamps — must be one of the **configured** types (`issueTypes`, default `task`/`bug`/`feature`, plus opt-in `epic`/`chore`/`theme`) |
| `title` | no | default title prefix for new issues (GitHub convention) |
| `labels` | no | template metadata carried for GitHub-convention compatibility (comma list or `[a, b]`); shown by `issue-template.ps1 -List`, not written into issues |
| `assignees` | no | same as `labels` — template metadata only |
| `status` | no | default `status:` stamped on new issues (must be a valid status) |
| `priority` | no | default `priority:` stamped on new issues (must be a valid priority) |
| `requiredFields` | no | comma list of **extra** issue frontmatter fields this template requires |
| `optionalFields` | no | comma list of **extra** issue frontmatter fields this template permits |
| `checklistSections` | no | comma list of body sections that must carry **at least one written checklist item** (`- [ ] ...`) in every issue filed from the template; each entry must name a section the template body declares |

Any other frontmatter key makes the template invalid (typo protection).
`requiredFields`/`optionalFields` entries must be field names
(`[A-Za-z_][A-Za-z0-9_]*`), must not repeat, and cannot redeclare the core
contract (`id`, `title`, `status`, `priority`, `type`, `created`, `labels`,
`milestone`, `development`, `relationships` — the shared-contract fields in
[issue-field-contract.md](issue-field-contract.md)) or
the link fields (`theme`, `parent`, `order`).

### Body = required sections

Every level-2 heading (`## Text`) in the template body is a **required
section**: each issue filed from the template must keep that heading (matched
trimmed, case-insensitive). Headings inside fenced code blocks do not count.
Extra headings in issues are allowed — prose is only checked for what the
template requires. A template must declare at least one section; the skill
defaults declare `## Summary`, `## Acceptance Criteria` and `## Notes`
(`## Notes` is where the triage loop appends findings — keep it in consumer
templates too).

### Acceptance criteria are gated, not requested

An issue is only actionable when "done" is observable, so the shipped
non-grouping templates (`task`, `bug`, `feature`, and the opt-in `chore`,
`epic`) name `## Acceptance Criteria` in `checklistSections`. A section listed
there must contain **at least one written checklist item** in every issue filed
from that template **whose status is still live** — every non-settled status
(`draft`, `backlog`, `todo`, `in-progress`, `in-review`, `blocked`, plus the
legacy alias `open`):

- a written item is a markdown task-list line whose text is more than a
  placeholder — `- [ ] Retry stops after 5 attempts` or `- [x] ...` both count;
- an empty box, a fenced example, a bare placeholder (`<outcome>`, `TBD`,
  `TODO`, `...`) does **not** count — an unstated criterion is not an accepted
  one;
- the heading alone is not enough: heading presence is checked by the section
  rule, item presence by this rule.

`theme` is deliberately exempt: it groups work and states intent, so it has no
AC section. A consumer override opts a different section in with
`checklistSections: <Section>` (or omits the key to keep heading-only
behaviour), and `-Validate` refuses a `checklistSections` entry that names no
section in the template body.

### Status scope (the default: live work only)

> Decision: [ADR 0004](ADR-0004-acceptance-criteria-are-gated-by-status.md).

The rule is scoped by the issue's own `status`, not by when it was filed:

| status | AC section required | written item required |
|---|---|---|
| `draft`, `backlog`, `todo`, `in-progress`, `in-review`, `blocked` | yes | yes |
| `open` (legacy alias of `todo`) | yes | yes |
| `done`, `not-planned`, `duplicate`, `dropped` | no | no |
| missing / unknown | yes (fail closed) | yes (fail closed) |

The two halves move together: an exempt status is excused from the heading
**and** the item rule, so a settled issue that still carries a stale
`## Acceptance Criteria` heading with only `TBD` boxes stays valid. Every other
template rule — unknown frontmatter fields, `requiredFields`, plain sections
such as `## Summary`/`## Notes` — still applies to every status.

A manifest may replace the scope with `checklistStatuses` (array of statuses,
default = every live status — `draft`, `backlog`, `todo`, `in-progress`,
`in-review`, `blocked`, `open`; see
[manifest-schema.md](manifest-schema.md)). An entry that is not a known status
fails the gate rather than silently narrowing or emptying the rule.

Adoption note: this replaces the earlier "every issue in the store" behaviour
with a **live-work** rule, so an existing store needs a real acceptance
criterion only on issues that are still live (including the legacy `open`);
settled work is not backfilled (retro-fitted criteria describe an
outcome that was never actually checked). Triage is the natural moment to add
the first one — the gate message names the file and the missing item, so the
next commit that stages the store can be blocked either by a triage pass or by
`checklistStatuses` narrowing the scope until that pass is done.

## What the gate enforces

For each `NNNN-*.md` in the store (`issue-tree.ps1`, any mode, before
anything else):

1. Core contract (template-independent): required fields `id`, `title`,
   `status`, `priority`, `type`, `created`; `id` matches the filename;
   status/priority enums; `type` is a configured taxonomy value (or the
   permanently-accepted legacy `theme`); `order` integer; `created` a
   `YYYY-MM-DD` date. Optional shared-contract fields are shape-checked when
   present: `milestone` scalar, `development` URL-or-`owner/repo#N` refs,
   `relationships` typed `<relation>:<NNNN>` entries whose targets exist and
   are not self-referential
   ([issue-field-contract.md](issue-field-contract.md)).
2. Taxonomy + template set integrity: the effective `issueTypes` list validates
   (kebab-case, unique, ≤ 25), every skill default and every registered override
   exists and validates (a broken registration fails the whole gate), and every
   configured type resolves to a template.
3. Template conformance: no unknown frontmatter field, every template
   `requiredFields` entry present, every required section present, and — for a
   record whose status is in the enforced scope (every live status —
   `draft`, `backlog`, `todo`, `in-progress`, `in-review`, `blocked`, `open`
   — by default) — every `checklistSections` section carrying at least
   one written checklist item. A
   legacy `type: theme` record has no template in a default-taxonomy repo, so it
   is held to the core contract only — unknown fields still fail, body sections
   do not.

Template errors print as `TEMPLATE` lines and exit 1 (`THEME` lines remain the
core/relations errors):

```text
TEMPLATE   .issues/0002-fix-widget.md: unknown frontmatter field 'severity' (template 'bug' does not declare it)
TEMPLATE   .issues/0002-fix-widget.md: missing required section 'Notes' (template 'bug')
TEMPLATE   .issues/0002-fix-widget.md: section 'Acceptance Criteria' needs at least one written checklist item ('- [ ] ...') (template 'bug')
```

## Registering consumer overrides (on demand)

The manifest (`.issues/issue-tracker.json`, schema:
[manifest-schema.md](manifest-schema.md)) carries the registry:

```json
{
  "issueTypes": ["task", "bug", "feature", "epic"],
  "issueTemplatesDir": ".github/ISSUE_TEMPLATE",
  "issueTemplateOverrides": {
    "bug": "bug-report.md",
    "task": "custom-task.md"
  }
}
```

Register with the manifest writer (from the repo root):

```powershell
pwsh <skill-folder>/scripts/issue-tracker-init.ps1 -Apply -Force `
    -IssueTypes task,bug,feature,epic `
    -IssueTemplateOverride bug=bug-report.md
```

Rules:

- `issueTypes` replaces the shipped taxonomy wholesale. Omit it to keep the
  defaults (`task`, `bug`, `feature`); `-Force` carries a configured list over.
- `issueTemplateOverrides` maps issue type → **plain `.md` filename** inside
  `issueTemplatesDir` (no path separators). The file must exist, and the
  template must declare that same `type` — registration validates both, at
  write time and at every gate run.
- `-Force` rewrites **carry the persisted registry over** and merge new
  `-IssueTemplateOverride type=file` entries into it (an entry replaces the
  file for its type). Removing an entry is a direct edit of the manifest — the
  CLI never silently drops registrations.
- `issueTemplatesDir` / `issueTemplateOverrides` apply to `tracker:
  local-markdown` only (the template contract describes the local file store).
  `issueTypes` describes the vocabulary, not the store, so it applies to
  `local-markdown` and `github`; Azure Boards has no issue-type field and
  rejects it.

Verify the effective set any time:

```powershell
pwsh <skill-folder>/scripts/issue-template.ps1 -Validate
pwsh <skill-folder>/scripts/issue-template.ps1 -List
```

## Filing an issue from a template

```powershell
pwsh <skill-folder>/scripts/issue-template.ps1 -Show <type>
```

prints the resolved template; copy it to `NNNN-slug.md`, fill `id`, `title`,
`created`, the link fields (`theme`/`parent`/`order`), adjust the stamps
(`status`/`priority` default from the template), and replace the placeholder
checklist item under `## Acceptance Criteria` with the real criteria. Never
hand-shape a file — the gate checks it against the same template.

## Adopting templates in an existing store

The defaults require `## Summary`, `## Acceptance Criteria` (with at least one
written checklist item while the issue is live) and `## Notes` in every issue
body, and reject undeclared frontmatter fields. To
adopt in a store filed before templates existed, add the missing headings to the
issues you are still working and drop undeclared fields; settled
(`done`, `not-planned`, `duplicate`, `dropped`) records need no backfill, and a
later status change to a live one re-arms the rule for that issue. Alternatively
register consumer
overrides whose body/field lists match the legacy shape (every template still
requires at least one section, and a legacy override that omits
`checklistSections` keeps heading-only behaviour).
