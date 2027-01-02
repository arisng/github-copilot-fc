---
name: issue-tracking
description: >
  Repo-agnostic issue tracking with a theme tree where a theme IS an issue - a
  workstream grouping native sub-issues that carries its own intent and
  discussion. Bootstraps .issues/issue-tracker.json (this skill owns its schema),
  triages with evidence checks, links issues into themes, refreshes the tree
  view, and allocates ids collision-free. Themes use
  the `theme` issue type (provisioned by -Apply), never a label; membership is
  the native sub-issue relation, and a nested theme, a childless theme, an
  orphan, or a parent outside the fetch window each fail the run instead of
  emitting a plausible-looking tree. Gates every issue against a per-type
  template and closes themes whose children are done. Use when asked to triage,
  groom, prioritize, or audit issues, file or link an issue, refresh or render
  the tree, verify claims against git history, enforce templates (markdown
  store files or GitHub Issue Forms), or set up a tracker manifest. Routes
  GitHub issues to triage-backlog; Azure DevOps via az boards.
metadata:
  version: 3.14.0
  author: arisng
---

# Issue Tracking + Theme Tree

Repeatable run over the repo's issue store. Each run ends with every active issue
evidence-checked, every non-theme issue linked to a theme, and the tree gate green, so
the next run starts clean. Parsing, sorting, id arithmetic and validation belong to
the script; the LLM only does evidence judgment and decisions. The primary
human-facing surface is the rendered `.issues/tree.html` — a deterministic,
self-contained page (search, filters, deep links) that opens over `file://`.
With `tracker: github` + `treeSource: github` the same run works over a synced
snapshot: triage routes to `triage-backlog`, and steps 1, 4 and 5 operate on
the committed `treeFile` instead of a local store.

## 0. Resolve the tracker (mandatory first step)

The manifest **`.issues/issue-tracker.json`** (repo root) is the tracker contract,
and this skill owns its schema — field reference:
[references/manifest-schema.md](references/manifest-schema.md). The shared field
model both stores comply with is [references/issue-field-contract.md](references/issue-field-contract.md);
a pre-3.0 repo migrates the legacy `.github/issue-tracker.json` per
[references/migration.md](references/migration.md) (every script refuses that
path with the `git mv` command). The four-stage data
flow (store → sync → gate → render), and which script owns each stage, is
[references/pipeline.md](references/pipeline.md) — read it before opening a script
to find out what runs. Never probe `gh`/`az`
or trust a tracker before it speaks — a repo's git remote and its issue store often
disagree (here: Azure DevOps remote, local file issues), and guessing wrong is how
`gh`-based triage hard-failed before the manifest existed. Parsing the configured
remote URL is allowed (bootstrap inference only); calling `gh`/`az` is not.
Commands below use `<skill-folder>` = the folder holding this SKILL.md.

**Manifest exists** → read it and route by `tracker`:

| `tracker` value | Store | Route |
|---|---|---|
| `local-markdown` | files under `issuesDir` (default `.issues`) | workflow below |
| `github` | GitHub Issues in `repo` | label-based triage — the user-level `triage-backlog` skill; **plus** the local tree view (steps 1, 4, 5 below) when `treeSource: github` |
| `azure-devops` | Azure Boards in `org`/`project` | `az boards` work items |
| anything else | — | stop and ask; extend this skill before running |

The skill ships its own vocabulary and decision record, so a reader never has to
leave the skill folder: [references/GLOSSARY.md](references/GLOSSARY.md) defines
the terms, and [references/ADR-0001-a-theme-is-an-issue.md](references/ADR-0001-a-theme-is-an-issue.md),
[ADR-0002](references/ADR-0002-a-theme-section-is-its-issue-number.md),
[ADR-0003](references/ADR-0003-the-tree-refuses-to-guess.md) and
[ADR-0004](references/ADR-0004-acceptance-criteria-are-gated-by-status.md) and
[ADR-0005](references/ADR-0005-the-native-issue-model-is-the-shared-contract.md)
record why a theme is an issue, why a section id is an issue number, why the
tree refuses to guess at hierarchy, why acceptance criteria follow status
rather than history, and why GitHub's native issue model is the shared contract.

The three trackers are **not** symmetric: both `local-markdown` and `github`
have templates (markdown store templates vs GitHub Issue Forms), but only
`local-markdown` has local ids and the theme-closure gate; only `github` has a
tree pipeline (derived theme status); `azure-devops` is bootstrap-and-route only. The per-rule
availability table is [references/tracker-matrix.md](references/tracker-matrix.md)
— read it before assuming a script works for the tracker in front of you, and
[references/pipeline.md](references/pipeline.md) for which script owns each stage.

**Filing guards (github tracker, every run):**
[filing-contract.md](references/filing-contract.md) requires a native parent and the active milestone;
[issue-templates.md](references/issue-templates.md) requires `gh issue create` to mirror a shipped
Issue Form, keeps the issue body's checklist the single status surface (no PR-body criteria), and
keeps the body's markdown line structure (a PowerShell line-array round-trip collapses it via `$OFS`).
Prove every github guard is wired with `wire-guards.ps1 -Check` (it runs each guard's `wire-*.ps1 -Check`);
`MISSING`/`STALE` (e.g. after `npx skills update issue-tracking`) → `wire-guards.ps1 -Apply`.
`issue-tracker-init.ps1 -Apply` wires all three on first setup. A date-token active milestone GitHub does not carry yet is created by `ensure-active-milestone.ps1` ([filing-contract.md](references/filing-contract.md)).

**Manifest missing** → bootstrap it now (first use in any repo):

1. Probe: `pwsh <skill-folder>/scripts/issue-tracker-init.ps1 -Probe` — evidence rows
   `STORE|dir|count` (repo-root dirs holding `NNNN-*.md` files), `REMOTE|host|url`
   (sanitized — userinfo stripped), `PARSE|repo/org/project|value`.
2. **Interactive mode** (the harness offers an input tool): ask the user to fill the
   manifest — tracker plus its per-tracker fields, prefilled from the probe rows,
   defaulting to `local-markdown` + `.issues`.
3. **Autopilot mode** (no user to ask): infer by the precedence in
   [references/manifest-schema.md](references/manifest-schema.md) — a detected file
   store beats remote evidence; no evidence at all → `local-markdown` + `.issues`
   (create the store dir so the gate has something to validate).
4. Write it: `pwsh <skill-folder>/scripts/issue-tracker-init.ps1 -Apply -Tracker <t> ...`
   — the script validates against the schema and refuses to overwrite an existing
   manifest (`-Force` replaces). Report what was created or inferred.
   For `tracker: github` the writer emits `treeSource: github` (the local tree
   view over a synced snapshot) by default — pass `-NoTree` to opt out — and
   accepts `-TreeFile <path>` (committed snapshot path) plus `-IssueQuery '<search>'`
   (membership query, validated by the single reject list in
   `query-composition-lib.ps1`); the limit knobs (`-TreeMaxIssues`,
   `-TreeLookbackDays`, `-TreeIncludeClosed`, `-TreeMinPriority`,
   `-TreeFreshnessHours`) are optional; `-ActiveMilestone '<name or template>'` declares the repo's single active milestone (for example `Milestone {yyMM}`). See
   [references/manifest-schema.md](references/manifest-schema.md).
5. **Finish the drift-prevention wiring** (mandatory on first use): run
   `pwsh <skill-folder>/scripts/wire-drift-guard.ps1 -Apply` — installed
   automatically by `issue-tracker-init.ps1 -Apply` for `tracker: github` with
   `treeSource: github`. It places a managed, idempotent block in the repo's
   active pre-push hook that calls `check-github-tree-drift.ps1` (the online
   drift check); `-Check` verifies the wiring offline. A repo that uses this
   skill for the first time is not bootstrapped until that wiring is in place.

**Done:** manifest present, tracker route chosen, the github guards wired and verified (`wire-guards.ps1 -Check`), and (for `github` with
`treeSource: github`) the drift-prevention pre-push guard wired and verified.
For `azure-devops` (and any tracker other than `local-markdown` /
`github`-with-`treeSource: github`), the workflow below does not apply until
adapted — route per the table.

## 0.5 Templates — the file shape is gated, not advisory

Local files conform to an **issue template** for their `type`; github issues
conform to the repo's **GitHub Issue Forms** (`.github/ISSUE_TEMPLATE/*.yml`).
Full format and enforcement rules: [references/issue-templates.md](references/issue-templates.md).
Skill
defaults ship in `assets/issue-templates/<type>.md` — GitHub-conventional
markdown templates (`name`/`about`/`title`/`labels`/`assignees` frontmatter +
body) extended with the `type`/`status`/`priority` stamps, the field lists, and
one required section per body heading. A consumer repo overrides any type by
registering its own template in the manifest:

```json
{
  "issueTypes": ["task", "bug", "feature", "epic"],
  "issueTemplatesDir": ".github/ISSUE_TEMPLATE",
  "issueTemplateOverrides": { "bug": "bug-report.md" }
}
```

**Acceptance criteria are gated.** Every non-grouping default template
(`task`, `bug`, `feature`, plus the opt-in `chore`/`epic`) declares
`checklistSections: Acceptance Criteria`, so an issue filed from it must carry
`## Acceptance Criteria` **with at least one written checklist item** — the
heading alone, an empty box, a fenced example, or a bare placeholder
(`<outcome>`, `TBD`) fails the gate. The rule is scoped by status: every **live**
status (draft through blocked, legacy `open` included) is held to it; settled
records (`done`, `not-planned`, `duplicate`, `dropped`) are exempt, and a missing
status fails closed. Change the scope with `checklistStatuses` in the manifest.
`theme` is exempt: it groups work rather than accepting it. A consumer override
opts its own section in with `checklistSections`, or omits the key for
heading-only behaviour.
> Decision: [ADR 0004](references/ADR-0004-acceptance-criteria-are-gated-by-status.md)
> — why the requirement is scoped to live statuses and what it costs.

### A theme is an issue

> Decisions: [ADR 0001](references/ADR-0001-a-theme-is-an-issue.md),
> [ADR 0002](references/ADR-0002-a-theme-section-is-its-issue-number.md),
> [ADR 0003](references/ADR-0003-the-tree-refuses-to-guess.md). Vocabulary:
> [GLOSSARY.md](references/GLOSSARY.md).

A **theme** is a workstream: an issue that groups child issues, states its
intent in its own body, and accumulates stakeholder discussion. It is
identified by the `theme` **issue type** — never by a label. The shipped
taxonomy is `task`, `bug`, `feature`, `theme`; `issueTypes` replaces it
wholesale and must include `theme`.

Membership is the **native sub-issue relation**: a child issue is a sub-issue of
its theme, or of an issue whose chain reaches one. A `theme` or `theme:<slug>`
label is a **hard error** in `github` mode — the sync refuses it and names the
fix (set the `theme` issue type, link native sub-issues, drop the label);
`theme:`/`parent:` frontmatter links are the local-markdown equivalent.

Four situations fail the run rather than producing a plausible-looking tree
(ADR 0003): a nested theme, a theme with no children, an issue whose chain never
reaches a theme, and an issue whose parent was excluded by the lookback window,
the query, or the cap. A tree that quietly relocates a workstream is worse than
no tree.

Register (validated: the file must exist and declare the same `type`; a
`-Force` rewrite carries the persisted registry over and merges new entries):

```powershell
pwsh <skill-folder>/scripts/issue-tracker-init.ps1 -Apply -Force `
    -IssueTypes task,bug,feature,theme,epic `
    -IssueTemplateOverride bug=bug-report.md
```

On `tracker: github`, `-Apply` also verifies that the owner's account carries the
`Theme` issue type and creates (or re-enables) it when missing. Issue types are
owner-scoped in GitHub, so one call serves every repo that owner holds; the
mutation needs a token with the `admin:org` or `user` scope. Pass `-DryRun` to
report what it would do without touching the account.

| Need | local-markdown | github (Issue Forms) |
|---|---|---|
| see the effective registry | `issue-template.ps1 -List` | `issue-template.ps1 -List` |
| validate the set + registration | `issue-template.ps1 -Validate` | `issue-template.ps1 -Validate` |
| print a filing skeleton | `issue-template.ps1 -Show <type>` | `issue-template.ps1 -Show <form\|prefix>` |
| check a draft title/body | `issue-tree.ps1 -Check` | `issue-template.ps1 -Check -Title "..." -BodyFile <path>` |

Unregistered files in `issueTemplatesDir` are ignored by the local gate. Under
`tracker: github` the CLI reads `.github/ISSUE_TEMPLATE/*.yml` and derives each
form's required `## <label>` sections from its `validations.required: true`
fields (GitHub validates forms in the web UI only). `issueTypes` applies to
`local-markdown` and `github`; Azure Boards has no such field.

**Done:** every configured type resolves to a valid template (the gate in step 1
proves it; `-Validate` reports it standalone); in github mode, every shipped
Issue Form parses and has unique title prefixes.

## 1. Inventory — run the script, read its rows

The script is bundled next to this SKILL.md — `<skill-folder>/scripts/issue-tree.ps1`,
where `<skill-folder>` is the folder holding this SKILL.md (`~/.agents/skills/issue-tracking/`
installed; the manifest's `treeScript` names the same file). Always invoke it by that
path **from the repo root**: the issue store resolves from the current directory, never
relative to the script. The script itself reads the manifest for `issuesDir` /
`treeFile` / `archiveDir` (falling back to `.issues`), enforces the compound guard —
it runs for `local-markdown`, or for `github` **with** `treeSource: github`
(`azure-devops` and a `github` manifest without `treeSource` are refused; a missing
key behaves as `local-markdown`, so old manifests fail closed), and fails fast when a
local store directory does not exist.

**Local-markdown mode** (default path, unchanged):

```powershell
pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Inventory
```

- One row per issue — `id|type|status|priority|theme|parent|order|file|labels|title`
  — followed by `NEXT_ID|NNNN` (next free id across active + archived **and every
  worktree checkout of the clone**, skipping ids reserved by outstanding allocator
  leases — advisory; the allocator is the source of truth). Add `-Brief` to print
  only `SUMMARY|themes=N|issues=N` + `NEXT_ID|NNNN` when the ids/counts are all the
  run needs, or `-Changed` to print only rows for files with uncommitted changes
  under the store (staged, unstaged or untracked) plus a `CHANGED|N` line — the
  one-run scope view for a session mid-edit. Validation runs first: core/relations errors print as
  `THEME .issues/<file>: <reason>`, template conformance errors as
  `TEMPLATE .issues/<file>: <reason>`, and the run exits 1; fix them before doing
  anything else.
- The dump is the working set for the run — open an issue body only where step 2 needs
  its evidence. Never hand-parse frontmatter or hand-count ids.
- Conventions live in `.issues/README.md` when the repo ships one — status/priority/type
  enums, theme rules, the cited-probe rule for package claims (the script enforces the
  enums either way). File shape is enforced by the templates (step 0.5), not by prose.
- **Store shape is validated, not assumed.** The enumeration reads only
  `NNNN-slug.md`, so any other file at the store root is invisible to every gate —
  a `THEME` error names it: rename it with an id from `issue-new-id.ps1`, or move
  it to the archive. `README.md` and the generated tree file are the allowed root
  files; `archived/` accepts any shape. Scoped to a manifest-declared store —
  without `.issues/issue-tracker.json` there is no naming contract to enforce.

**Github mode** (`tracker: github` + `treeSource: github`) — the committed `treeFile`
is the source of truth; there is no local store to validate:

- **Refresh first (network):** `pwsh <skill-folder>/scripts/sync-github-tree.ps1`
  reads the manifest (`repo`, `treeFile`, limits, `issueQuery`,
  `githubQueryPresets`), composes each preset's membership query, fetches via
  `gh`, and rewrites the snapshot file(s) — see step 4's
  github-mode block for the full refresh order and what to read in its summary.
  A plain `issue-tree.ps1` run here is a **no-op with a pointer**
  (`github tree source: run sync-github-tree.ps1 to regenerate`, exit 0) — it
  never writes an empty tree.
- **Inventory** — `pwsh <skill-folder>/scripts/issue-tree.ps1 -Inventory` parses the
  committed `treeFile` with the same grammar and prints its data rows (no
  `NEXT_ID` — GitHub assigns issue numbers). `-Check` is structural
  self-consistency of `treeFile` only (parser + count cross-checks, offline).
  After a sync, regenerate the view: `pwsh <skill-folder>/scripts/render-issue-tree.ps1`.

**Done:** `-Inventory` exits 0 and its rows have been read.

## 2. Triage each issue — evidence first

- Verify claims against the repo before trusting the file: "fixed?" → `git log` for the
  cited paths; behavior claims → grep/read the code. An unfixed claim filed as done is
  the failure mode to catch.
- Filing a new issue or theme? **Allocate the id first** —
  `pwsh <skill-folder>/scripts/issue-new-id.ps1` prints `ID|NNNN` from an atomic
  machine-shared lease keyed by the remote URL (24 h TTL; `-List`/`-Release` manage
  leases). It also counts ids across every worktree checkout (`git worktree list`),
  so an id on an unmerged branch is never re-handed; a duplicate across worktrees
  warns and first-filed keeps the id. Write `NNNN-slug.md` immediately; never
  hand-pick an id (`NEXT_ID` from `-Inventory` is advisory). Isolated machines
  rely on the duplicate-id gate (resolution protocol in step 5).
- Adjust `status`/`priority` in place and append findings to `## Notes`; flag any
  third-party package claim that lacks the repo's cited-probe rule (`.issues/README.md`,
  when present) instead of repeating it.
- **Triage the acceptance criteria, not just the summary.** An issue whose
  `## Acceptance Criteria` items were never written, or were copied as a
  placeholder, is not actionable: rewrite each item as an observable outcome on
  the spot (a behavior, a passing test, a resolved link) and drop or split items
  that cannot be observed. `issue-tree.ps1 -Check` fails with the exact file and
  section until at least one written item exists on every **live** issue (the contract's
  live set), so this is a gate, not advice. Settled issues are exempt; reopening one re-arms the rule.
- Apply non-destructive edits directly; propose close/drop/archive and new-id decisions
  to the user first.

**Done:** each active issue has either an evidence-checked state or a Notes entry
recording what could not be checked.

## 3. Theme pass — the point of the run

- Every non-theme issue resolves to exactly one active theme: direct `theme: NNNN`, or
  a `parent:` chain ending at a theme. Step 4's `-Check` proves it — never by eye.

### Types: theme vs epic (which contains which)

A theme is an issue with `type: theme`, so the containment question is about
**structure**, not about two competing grouping mechanisms:

| | `theme` (a first-class type) | `epic` (opt-in extension type) |
|---|---|---|
| carried by | `type: theme` locally, the native `Theme` issue type on GitHub | `type: epic` — only valid when `epic` is in `issueTypes` |
| role | **root grouping** — the workstream every issue must belong to | **intermediate grouping** — a sub-bundle of one theme's work |
| relation | must not be a sub-issue of anything | must resolve to a theme (a `parent:` chain) |
| may have children | yes (issues, epics, tasks) | yes (tasks, bugs, chores, other epics) |
| containment enforced? | yes — a theme under a theme FAILS (one level, ADR 0003) | type equality yes (an epic under an epic FAILS); ordering no — convention |
| must have active children | required (a childless theme FAILS) | not required |
| status vs completion | **enforced** — 100% must be a settled status, `done` must be 100% | no rule (an epic is not a status boundary) |
| count | one or more | zero or more (optional depth) |

So **a theme is the superset**: it is the boundary of the tree, and every epic,
task, bug and chore lives under exactly one theme. An epic is a *narrower* container
than a theme — an optional mid-level grouping whose members are a subset of that
theme's work. "Theme ⊃ epic ⊃ task/bug/chore" is the containment order; two epics
may sit side by side in one theme; an epic never nests under another epic.

**Theme relation and type equality are gated.** `issue-tree.ps1` proves that a
theme is not nested and that every non-theme issue reaches one; it also refuses a
child whose `type` repeats its parent's (any taxonomy type, untyped side exempt),
as the GitHub sync does. The containment order below `theme` stays convention:
an epic parented by a task differs in type, so it passes. Cross-tracker availability:
[references/tracker-matrix.md](references/tracker-matrix.md).

- A new cluster of related work with no home → create a theme issue: id from
  `issue-new-id.ps1` (step 2's allocator — never hand-picked), `type: theme`,
  `priority` = its most urgent open child, then add its children as sub-issues
  (`parent:` locally). Reach for `epic` only when a theme's work needs an
  intermediate grouping — and only after adding `epic` to `issueTypes`; it does
  not replace the theme.
- **Close the theme when its work is done — the gate refuses a contradiction.**
  Completion is `done / (children − excluded)`, the same formula the HTML view
  prints, excluded = children closed without completing (`not-planned`,
  `duplicate`, `dropped`): a theme at 100% must carry a settled status, a theme
  marked `done` must be at 100%, and `issue-tree.ps1 -Check` fails with the
  theme file and the count either way. A partly-done theme stays live — only
  excluded children leave the denominator. `status` is authored, never
  derived: fixing it is a one-line edit, not a regenerated tree.
  **`local-markdown` only** — in
  github mode the sync *derives* the header from all member rows (so it cannot
  contradict itself) and `-Check` stays structural; do not port the rule.
- Chain order is the sort key: priority → `order` → id — computed by the script, so
  set `order` only when same-priority children need an explicit sequence.

**Done:** every non-theme issue carries a resolvable link (proved in step 4), and
every theme whose children are all settled is closed (local-markdown;
github mode derives the header instead).

## 4. Refresh the tree, the view, and go green

**Local-markdown mode:**

```powershell
pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1         # regenerate the tree file
pwsh ~/.agents/skills/issue-tracking/scripts/render-issue-tree.ps1  # hydrate the human view .issues/tree.html
pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Fix         # regenerate + stage (pre-commit auto-refresh)
pwsh ~/.agents/skills/issue-tracking/scripts/render-issue-tree.ps1 -Fix  # same for the HTML view
pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Check         # gate (wire into your repo's issue lint)
pwsh ~/.agents/skills/issue-tracking/scripts/render-issue-tree.ps1 -Check  # same gate, HTML half
```

**Github mode** (`treeSource: github`) — refresh order is **sync → check → render**
(the sync is the only step that touches the network; `issue-tree.ps1` plain run is
a no-op here, so never put it in a gate):

```powershell
pwsh <skill-folder>/scripts/sync-github-tree.ps1           # network: fetch + rewrite the snapshot(s)
pwsh <skill-folder>/scripts/issue-tree.ps1 -Check          # structural self-consistency of the snapshot(s) (offline)
pwsh <skill-folder>/scripts/render-issue-tree.ps1          # hydrate .issues/tree.html from the snapshot(s)
pwsh <skill-folder>/scripts/render-issue-tree.ps1 -Check   # byte-compare HTML <-> snapshot(s) + template fingerprint
```

- **Presets (`githubQueryPresets`) sync one snapshot each.** With several
  presets registered, `treeFile` becomes the base: preset `all` writes
  `tree.all.md`, preset `open` writes `tree.open.md`, and the page embeds them
  all behind a switcher. `-Preset <name>` (repeatable, comma-joined accepted)
  picks which to sync, `-Preset all` syncs every preset, and a plain run syncs
  only the default preset. One run shares one `asOf` anchor; after a partial
  re-sync each preset's banner shows its own as-of date. A snapshot whose preset left the manifest is an **orphan** (the renderer fails and names it). A preset whose query carries an un-negated `milestone:"<title>"` qualifier is milestone-bound: it is listed in the milestone dropdown, not as a chip (parent closure and the `no-theme` section: [pipeline.md](references/pipeline.md)).
- `lint:issues` in github mode = `issue-tree.ps1 -Check` + `render-issue-tree.ps1
  -Check` — **never a plain `issue-tree.ps1` run**: it no-ops by design (pointer
  exit 0) and would gate nothing. `-Repo owner/name` overrides the manifest's
  `repo`; `-FromJson <file>` is the offline fixture mode used by the tests.
- **The HTML view is not local-markdown-only.** github mode renders the same
  `.issues/tree.html` (same template, same interactivity, same drift gate) from
  the synced `treeFile` — only the pipeline differs, and the footer hint names
  `sync-github-tree.ps1` first. `render -Check` is also the stronger gate here:
  `issue-tree.ps1 -Check` is self-consistency only, so a hand-edited or reordered
  snapshot passes it and is caught by `render -Check`.
- **Read the sync summary before moving on** (one block per synced preset):
  `query:` (the composed membership query), `skipped knobs:` (fixed knobs
  suppressed because the preset's query already
  carries that qualifier class — logged, never silently dropped), and
  `fetched= shown= truncated= total=(exact|floor) asOf=`. `truncated=true` means
  the post-filter cap was hit (fetch probed cap+1 rows — more issues exist than
  shown); `total` is an exact GraphQL `ISSUE_ADVANCED` count only when
  the preset sets a query, otherwise an honest fetched floor. Every
  `sync-github-tree: warning:` line (sub-issue shortfall, fallback theme bucket,
  unresolved `@me`, count fallback, **issue type outside the configured
  `issueTypes`**, …) must be read and, if it affects the view, reported in step 5.
- **Issue `type` is enforced, not rendered.** The sync fetches GitHub's native
  `issueType` field, which is classification (a single-select, not a label) and
  has no slot in the tree row grammar. An issue whose type falls outside the
  manifest's `issueTypes` vocabulary produces a warning naming the fix — add the
  type to `issueTypes`, or retype the issue on GitHub. Unset types are silent.
- **`@me`/`@team` in a preset query** is resolved once per sync and recorded in the
  snapshot's `FILTER|` line as `@me→<login>` (echoed into the page banner via the
  `filter` dataJson field) — the snapshot discloses whose view it is; that is the
  one deliberate cross-machine non-reproducibility.
- **Offline freshness is advisory; live state drift is gated:** the `asOf` epoch
  is baked into `SUMMARY` and the lookback window anchors to it, so a committed
  snapshot is a frozen, offline-verifiable artifact — `render -Check` byte-compares
  unchanged in both modes and never touches the network. There is **no
  `-MaxAgeHours` switch**; `treeFreshnessHours`, when set, makes the sync print a
  warning when the snapshot it is about to replace is older than that many hours.
  By contrast, a remote issue state change (close, reopen, title edit) is real
  drift, gated by the pre-push drift guard below.

The HTML is rendered from `assets/tree-template.html` + the parsed tree — never
edited by hand; `-Check` fails when either moved without a re-render. Deterministic:
same inputs, byte-identical output. Milestone/type metadata: [references/pipeline.md](references/pipeline.md).

**Template versioning** (bump rule, drift detection, current version): see
[references/pipeline.md](references/pipeline.md) → Stage 4.

**Auto-refresh wiring (pre-commit):** when a commit stages store files, run
`issue-tree.ps1 -Fix` then `render-issue-tree.ps1 -Fix` — each regenerates
(validation-first: an invalid store is refused *before* anything is written) and
stages its own artifact, exiting 1 when staging fails so a stale tree can never
commit — then run both `-Check`s. The policy lives in the scripts, not the hooks
(retro 2026-12-01: WebApi's hook had it hand-rolled, WebClient's had it missing
and refused every issue commit; both now call `-Fix`). An issue mutation can then
never land with a stale tree or view, while corrupt data still fails the commit.

**Render membership follows the git index**, not the working directory: untracked
issue files are held out of the tree (with a notice naming them) and staged files
are in — so a committed `tree.md` can never reference a file the commit does not
carry (a 2026-11-28 commit shipped rows for seven untracked issues exactly that
way). Validation and `-Inventory` still see every working-dir file, so `NEXT_ID`
keeps reserving ids that exist only as untracked files; a store with **zero**
index entries (brand-new, or outside git) renders from disk as always.

**Drift-prevention contract for github mode (wired at bootstrap):** pre-commit
stays offline, so `wire-drift-guard.ps1 -Apply` (called automatically by
`issue-tracker-init.ps1 -Apply` on first use, re-runnable on existing repos)
installs a managed pre-push block calling `check-github-tree-drift.ps1`. That
online check compares `treeFile` rows with GitHub's live states and titles,
ignores PRs, fails closed on `gh` errors, and exits 1 on drift. Prove the wiring
offline with `wire-drift-guard.ps1 -Check`. After any close — including a PR's
`Closes #N` — run `sync-github-tree.ps1`, `render-issue-tree.ps1`, then commit
both artifacts before reporting done; details in
[references/pipeline.md](references/pipeline.md) → Stage 5.

**Done:** both `-Check`s exit 0 (plus `wire-drift-guard.ps1 -Check` and
`check-github-tree-drift.ps1` for `github` with `treeSource: github`). A stale
tree or view exits 1 here; a repo wired with the pattern above regenerates and
stages the artifacts itself, and still refuses an invalid store (store files
live under `.issues/` by default).

## 5. Report and land

- Report from the tree file (`.issues/tree.md` here) — it is generated from the store
  (or, in github mode, the synced snapshot), so quote its `SUMMARY`/`NEXT` lines and
  `## THEME` sections instead of recomputing
  counts or order; `git diff` on it shows what moved since the last run. The
  human-facing view of the same data is `.issues/tree.html` — open it (or hand its
  path to the user) when the conversation benefits from the interactive surface.
- Call out what was created/archived and every decision you need from the user.
- One atomic commit using the repo's commit-scope convention (e.g. `docs(issue)`);
  follow the repo's own staging rules (its AGENTS.md, when present).
- **Cross-machine duplicate surfaced?** (`lint-issues: duplicate id NNNN` at the
  gate — two isolated machines each allocated the same id and only now share a
  tree). Resolve on the side that has **not** pushed yet, before landing:
  1. Keep the id that already exists on the remote/merged side — it is the shared
     truth; never renumber what already landed.
  2. Re-allocate a fresh id locally: `pwsh <skill-folder>/scripts/issue-new-id.ps1`.
  3. Rename the local file to the new prefix, update its frontmatter `id:`, and
     retarget every reference to the old id (`theme:`, `parent:`, cross-issue
     mentions, filename pointers) — the gate names what still dangles.
  4. Re-run step 4's checks (ids, tree, view all green), commit, push.
