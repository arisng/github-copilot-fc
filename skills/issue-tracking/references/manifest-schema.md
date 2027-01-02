# `.issues/issue-tracker.json` — manifest schema (owned by the issue-tracking skill)

One manifest per repo, at **`.issues/issue-tracker.json`** (repo root). It is the
tracker contract: SKILL.md step 0 reads it to route triage, and
`scripts/issue-tree.ps1` reads `issuesDir` / `treeFile` / `archiveDir` from it.
It lives beside the store it describes; a legacy `.github/issue-tracker.json` is
refused by every script with the move command — the migration is one `git mv`,
step by step in [migration.md](migration.md).

**Ownership:** this skill owns the schema. Other tooling may *read* the manifest;
only this skill's scripts define or extend its fields. The manifest is created on
first use of this skill in a repo (SKILL.md step 0) — interactive mode asks the user
to fill it, autopilot mode infers it, and `scripts/issue-tracker-init.ps1 -Apply`
writes it after validating against this document. The companion renderer
`scripts/render-issue-tree.ps1` turns the tree file into the human-facing
`<treeFile base>.html` (default `.issues/tree.html`).

## Shape

```json
{
  "schemaVersion": 3,
  "tracker": "local-markdown",
  "issueTypes": ["task", "bug", "feature", "theme"],
  "issuesDir": ".issues",
  "archiveDir": ".issues/archived",
  "treeFile": ".issues/tree.md",
  "treeScript": "~/.agents/skills/issue-tracking/scripts/issue-tree.ps1",
  "lintTask": "lint:issues",
  "lifecycle": {
    "qaVerification": {
      "default": "not-required",
      "byIssueType": {
        "Feature": "required",
        "Bug": "required",
        "Task": "not-required",
        "Theme": "inherit"
      }
    }
  },
  "gitRemoteHost": "azure-devops",
  "gitRemoteUrl": "https://dev.azure.com/org/project/_git/repo"
}
```

The `lifecycle` block is optional: a manifest that omits it keeps the documented default
(every issue type resolves to `not-required`), which reproduces the closure behaviour that
predates the QA acceptance contract. The block shown is the shape a repository adopts when it
wants QA-required closure by issue type.

## Fields

| key | required | default | meaning |
|---|---|---|---|
| `schemaVersion` | no (always written) | `2` | schema generation the manifest was written under; bump on a breaking change. `2` since the theme-as-issue model ([ADR 0001](ADR-0001-a-theme-is-an-issue.md)); `3` when the manifest carries the optional `lifecycle` block below. Readers must ignore unknown keys and must not reject a lower version — a `1` manifest still routes and syncs, and the next `-Apply` upgrades it |
| `tracker` | **yes** | — | `local-markdown` \| `github` \| `azure-devops` — routes the skill workflow |
| `treeSource` | `github`: no (always written unless `-NoTree`) | `github` for `tracker: github`; **omitted** for `local-markdown` | tree data source: `github` (synced snapshot in `treeFile`) \| `local-markdown` (store files) — see Tracker routes |
| `issuesDir` | `local-markdown`: no | `.issues` | store dir, relative to repo root |
| `archiveDir` | no | `<issuesDir>/archived` | archived issues dir |
| `treeFile` | no | `local-markdown`: `<issuesDir>/tree.md`; `github`: none | generated tree file; accepted for `github` too (committed snapshot path — written only when supplied) |
| `treeScript` | no | bundled `issue-tree.ps1` path when the skill copy lives in-repo | script that validates the store and regenerates the tree |
| `lintTask` | no | — | repo task running the gate (e.g. `lint:issues`) |
| `issueTypes` | no | `["task","bug","feature","theme"]` | replaces the shipped `type` taxonomy wholesale — the classification vocabulary (GitHub's native issue type field, not a label). Must include `theme` — a theme IS an issue ([ADR 0001](ADR-0001-a-theme-is-an-issue.md)). Lowercase kebab-case, unique, max 25 (GitHub's ceiling). **Both GitHub-shaped trackers** (`local-markdown`, `github`); rejected for `azure-devops` |
| `lifecycle` | no | absent = every issue type `not-required` | issue lifecycle defaults read by the QA acceptance contract: an object with a `qaVerification` object holding `default` (`required` \| `not-required`, default `not-required`) and `byIssueType` (map of issue type name → `required` \| `not-required` \| `inherit`). `required` makes an issue of that type QA-required when its body carries no `QA verification:` line; `not-required` does not; `inherit` (for a `Theme`) defers to its children. Any issue type omitted from `byIssueType` takes `default`. Absent block means every type resolves to `not-required` — the closure behaviour before the QA acceptance contract — so consuming repositories opt in by adding the block |
| `issueTemplatesDir` | no | `.github/ISSUE_TEMPLATE` | `local-markdown` only: consumer dir holding custom issue templates (industry-conventional GitHub template location) |
| `issueTemplateOverrides` | no | — | `local-markdown` only: map of issue type → template filename inside `issueTemplatesDir`; registers consumer templates that override the skill defaults per type ([issue-templates.md](issue-templates.md)) |
| `checklistStatuses` | no | every live status: `["draft","backlog","todo","in-progress","in-review","blocked","open"]` | `local-markdown` only: issue statuses whose records must carry a written acceptance-criteria item. Settled statuses (`done`, `not-planned`, `duplicate`, `dropped`) are exempt by default; a repo may widen or narrow the set. Unknown status names fail the gate ([issue-templates.md](issue-templates.md), [issue-field-contract.md](issue-field-contract.md)) |
| `treeMaxIssues` | `github`: no (always written) | `300` | cap applied after sorting |
| `treeLookbackDays` | `github`: no (always written) | `365` | `createdAt` lookback in days, evaluated against the stored `asOf` — never the wall clock. The composed anchor (`asOf` minus the days) must land on or after **1971-01-01**: GitHub's issue search silently returns 0 rows for a pre-epoch `created:>=` anchor, so both the writer and the sync refuse a lookback that reaches past it |
| `treeIncludeClosed` | `github`: no (always written) | `true` | closed issues ship in the data; hiding them is a view toggle (JSON boolean) |
| `treeMinPriority` | `github`: no | — | opt-in priority floor (tree grammar values `P0`–`P3`) |
| `treeFreshnessHours` | `github`: no | absent = no freshness warning | advisory threshold in hours: the sync warns when the snapshot it replaces is older |
| `issueQuery` | `github`: no | absent = knob-built defaults | single-line GitHub search query deciding membership (which issues are candidates) — composed with the fixed knobs sync-side, never delegated to gh. When `githubQueryPresets` is present it is the `default` preset's query (backward compatible: an old manifest keeps syncing the same view) |
| `githubQueryPresets` | `github`: no | absent = one implicit preset named `default` built from `issueQuery` | named membership presets for the local tree view: an array of `{ "name": "<slug>", "query": "<search>", "default": true? }`. Each preset syncs to its own snapshot file (`tree.<name>.md` beside `treeFile`) and `tree.html` embeds them all behind a switcher. Names are lowercase kebab-case, unique, at most 32 chars; every `query` runs through the same reject list as `issueQuery`; at most one entry may set `default` (the sync target when no `-Preset` is passed). When `issueQuery` is also present it must equal the default preset's query. A preset whose query carries an un-negated `milestone:"<title>"` qualifier is **milestone-bound**: its snapshot is that milestone's tree, the page's milestone dropdown lists every milestone-bound preset (latest first) and switches trees, and such presets are not drawn as preset chips |
| `activeMilestone` | `github`: no | — | the repository's single active milestone: the milestone every new issue is filed into, enforced by the filing guard ([filing-contract.md](filing-contract.md)). A literal name or a date-token template — `{yyyy}`, `{yyMM}`, `{yy}`, `{MM}`, `{M}` resolve against the filing date, so a monthly-named active milestone (`"Milestone {yyMM}"` resolves to `Milestone 2612` in December 2026) rolls automatically. Written only when supplied, or carried over by a `-Force` rewrite; absent, the guard still requires a milestone but cannot validate its value |
| `repo` | `github`: **yes** | — | `owner/name` of the GitHub repository |
| `org` | `azure-devops`: **yes** | — | Azure DevOps organization |
| `project` | `azure-devops`: **yes** | — | Azure DevOps project |
| `gitRemoteHost` | no | inferred from `origin` | evidence captured at bootstrap: `github` \| `azure-devops` \| … |
| `gitRemoteUrl` | no | inferred from `origin` | sanitized remote URL — userinfo (`user@`, tokens) is **stripped, never stored** |

## Validation rules (`issue-tracker-init.ps1 -Apply`)

- `tracker` must be one of the three enum values.
- Per-tracker required fields must be present (`repo` for `github`; `org` + `project`
  for `azure-devops`); `repo` must look like `owner/name`.
- `issueTypes` is the classification vocabulary and describes the issue model,
  not the file store: it applies to `local-markdown` and `github` and is rejected
  for `azure-devops` (no issue-type field exists there). Names are lowercased,
  trimmed, must be kebab-case (`a-z`, `0-9`, `-`, ≤ 32 chars), must be unique,
  and may not exceed **25** entries — GitHub's per-owner issue-type ceiling. A
  comma-separated single argument (how `pwsh -File` hands an array over) is
  accepted and split. `-Force` carries a configured list over; the key is
  written only when the list departs from the shipped defaults, so a
  default-taxonomy repo keeps a minimal manifest.
- Store fields (`issuesDir`/`archiveDir`/`issueTemplatesDir`) apply to
  `local-markdown` only; `treeFile`
  applies to `local-markdown` and `github` (still rejected for `azure-devops`).
  Paths must be repo-relative — no rooted paths, no `..`.
- The GitHub tree fields (`treeSource`, `treeMaxIssues`, `treeLookbackDays`,
  `treeIncludeClosed`, `treeMinPriority`, `treeFreshnessHours`, `issueQuery`,
  `githubQueryPresets`, plus the `-NoTree` opt-out) apply to `github` only —
  rejected for `local-markdown` and `azure-devops`.
- `githubQueryPresets` is an array of objects, each with a `name` (lowercase
  kebab-case, unique, ≤ 32 chars), a `query` validated by the same
  `Test-GithubIssueQuery` reject list as `issueQuery`, and an optional boolean
  `default`. At most one preset may be the default; a duplicate name, an unknown
  key, a non-boolean `default`, or an `issueQuery` that disagrees with the default
  preset's query fails the write. Supplied as repeatable
  `-GithubQueryPreset name=query[:default]` (or `name=query` plus
  `-DefaultQueryPreset <name>`); a `-Force` rewrite carries the persisted list
  over, merging new entries by name.
- `treeSource` must be `local-markdown` or `github`; `-NoTree` (omit the key) and an
  explicit `-TreeSource` are mutually exclusive.
- `activeMilestone` (github only — `-ActiveMilestone` is rejected for
  `local-markdown` and `azure-devops`) must be a non-blank single line; every
  `{token}` must be one of the supported date tokens (`{yyyy}`, `{yyMM}`, `{yy}`,
  `{MM}`, `{M}`) — an unknown token fails rather than expanding literally. A
  `-Force` rewrite carries the persisted value over when the flag is omitted.
  The filing guard resolves and enforces it ([filing-contract.md](filing-contract.md)).
- `treeMaxIssues`, `treeLookbackDays` and `treeFreshnessHours` must be positive
  integers when supplied. `treeMaxIssues` (300), `treeLookbackDays` (365) and
  `treeIncludeClosed` (true) are always written for `github` — their schema
  defaults when the flags are absent; `treeMinPriority`, `treeFreshnessHours` and
  `issueQuery` are written only when supplied.
- `treeLookbackDays` additionally must not compose a `created:>=` anchor before
  **1971-01-01**. GitHub's issue search silently returns 0 rows for a pre-epoch
  anchor — an empty tree that looks valid — so both enforcement points refuse
  with the safe maximum in the message: `issue-tracker-init.ps1 -Apply` at write
  time, and `sync-github-tree.ps1` offline before any `gh` call. The threshold is
  the single constant `$GithubSearchSafeAnchorEpoch` in
  `scripts/query-composition-lib.ps1` (its comment records the empirical probe
  that justifies it: the search boundary is exactly the Unix epoch, and
  1971-01-01 keeps a one-year margin over it).
- `issueTypes` must include `theme`: a theme IS an issue (ADR 0001), so a
  taxonomy that omits it cannot express the model. The writer refuses such a
  list rather than injecting the value, because a manifest must state what the
  repo actually configured. `issueTemplateOverrides` remains local-markdown
  only.
- `lifecycle`, when present, is an object carrying `qaVerification`: `default` is
  `required` or `not-required` (absent → `not-required`), and every
  `byIssueType` value is `required`, `not-required` or `inherit` (absent map →
  no per-type override). An absent `lifecycle` block is valid and resolves
  every issue type to `not-required`, the closure behaviour before the QA
  acceptance contract. The readers that enforce the block (the issue-body audit,
  the criteria closure gate, and the issue-chain completion script) fail closed
  on an unknown value rather than guessing.
- `issueQuery` is validated by `Test-GithubIssueQuery` from
  `scripts/query-composition-lib.ps1` — the writer dot-sources that library, so
  the reject list has exactly one implementation (no drift): empty or multi-line
  queries, unbalanced double quotes, `is:` values outside `open`/`closed`/`issue`
  (`is:pr` gets the early message), case-variant qualifier names (`IS:`),
  unparseable `created:`/`updated:`/`closed:` dates, `repo:`/`org:` (the
  manifest `repo` field owns the target) and `order:` (a typo for `sort:`) all
  reject with exit 1, each error printed with the `issue-tracker-init:` prefix.
  `sort:` is supported; `@me`/`@team` are not rejected (the sync resolves and
  records them).
- The writer only emits the keys above — unknown keys cannot be introduced without
  extending this schema first (re-running `-Apply -Force` rewrites the manifest in
  canonical form **without stripping the GitHub tree fields**: the writer emits
  every key it validates, so `treeSource` and the limits survive a rewrite;
  `treeFile`, `treeMinPriority`, `treeFreshnessHours`, `issueQuery` and
  `githubQueryPresets` come only
  from the current invocation — re-pass them to keep them).
- The script refuses to overwrite an existing manifest unless `-Force`.

## Tracker routes

| `tracker` | Store | Route |
|---|---|---|
| `local-markdown` | files under `issuesDir` | this skill's workflow |
| `github` | GitHub Issues in `repo` | label-based triage — user-level `triage-backlog` skill; local tree view when `treeSource: github` |
| `azure-devops` | Azure Boards in `org`/`project` | `az boards` work items |

**`type` vs labels on GitHub.** GitHub's issue `type` is a first-class
single-select field — **not** a label — exposed as `type` in REST and
`issueType` in GraphQL/`gh --json`. The defaults are `task`, `bug`, `feature`
and `theme`; owners may define up to 25 and rename, disable or delete them.
`issueTypes` mirrors that vocabulary and must include `theme`, because a theme
IS an issue ([ADR 0001](ADR-0001-a-theme-is-an-issue.md)) — the
theme's own record carries the workstream, its intent and its discussion.
Membership is the native sub-issue relation; labels carry no grouping meaning.
`-Apply` provisions the `Theme` type on the owner account when it is missing
(owner-scoped, needs the `admin:org` or `user` token scope).

Per-rule availability for these routes (which gates, scripts, and manifest keys
apply to each tracker) is tabulated in [tracker-matrix.md](tracker-matrix.md).

Support for the `github` and `azure-devops` routes is incremental: the manifest
fields above are validated today; label triage routes to the user-level
`triage-backlog` skill, while the github tree view is refreshed by this skill's
own `scripts/sync-github-tree.ps1` (network: composes each preset's query with
the limit knobs, fetches via `gh`, rewrites one snapshot per preset; its
summary prints the composed `query:`, `skipped knobs:` and a `warning:` per
caveat — read them).
Each synced snapshot carries a single-line `FILTER|<payload>` record (the
composed query, plus the resolved `@me→<login>` marker when the query used
`@me`/`@team`) ahead of `SUMMARY|`, which the renderer maps to the page's
`filter` dataJson field — grammar-optional, absent → empty. With
`githubQueryPresets` the renderer embeds every preset's snapshot in one
`tree.html` and the page switches between them client-side; each preset keeps
its own banner, so a partially re-synced set shows each preset's own as-of
date. Azure workflows still live outside this skill.
The local tree view (`issue-tree.ps1`, `render-issue-tree.ps1`) follows an explicit
compound guard — never `treeSource` alone: it runs for `local-markdown`, or for
`github` **with** `treeSource: github`. `azure-devops` and a `github` manifest
without `treeSource` are refused (a missing key behaves as `local-markdown`, so
old manifests fail closed instead of half-running). When in doubt or when the
manifest says anything else, stop and ask.

## Bootstrap inference (autopilot mode, precedence order)

1. A detected file store (a repo-root dir holding `NNNN-*.md` issue files) →
   `local-markdown` with that dir — **file evidence always beats remote evidence**
   (a git remote does not imply where issues live).
2. Else GitHub remote (`github.com`) → `github` + `repo` parsed from the URL +
   `treeSource: github` (the local tree view; the `-Apply` flag `-NoTree` omits
   the key). `treeSource` is written only for `tracker: github` —
   `local-markdown` manifests omit it.
3. Else Azure remote (`dev.azure.com` / `*.visualstudio.com`) → `azure-devops` +
   `org`/`project` parsed from the URL.
4. Else → `local-markdown` with `.issues`, and create the store dir.

`issue-tracker-init.ps1 -Probe` prints this evidence as machine rows; the skill's
step 0 turns it into a question (interactive mode) or an answer (autopilot mode).
