# Pipeline — which script owns which stage

The skill is four stages over one manifest. Read this before opening a script:
it names the stage each file owns, so a question about *what runs* is answered
here instead of by scanning 800-line scripts.

```text
                         .issues/issue-tracker.json   (the contract: tracker, issueTypes, dirs, limits)
                                     |
        +----------------------------+----------------------------+
        |                            |                            |
  [1] STORE                   [2] SYNC (network)            [3] GATE
  .issues/NNNN-*.md           GitHub Issues -> treeFile     validate + regenerate
  (local-markdown only)       (github + treeSource: github) (both modes)
        |                            |                            |
        +----------------------------+----------------------------+
                                     |
                          .issues/tree.md   (generated; the machine grammar)
                                     |
                              [4] RENDER (.issues/tree.html)
                                     |
              [5] DRIFT GUARD (network; pre-push, github tree source)
                    committed tree vs live GitHub issue states
```

## Stage 1 — store (local-markdown)

Files at `issuesDir` (default `.issues/`), one `NNNN-slug.md` per issue with YAML
frontmatter + body sections. This is the only stage with author-editable issue
files; `archiveDir` holds retired ones.

| Script | Role |
|---|---|
| `issue-new-id.ps1` | allocates the next id under a machine-shared lease (parallel-safe across clones) |
| `issue-id-lib.ps1` | the lease store and id arithmetic shared by the allocator and the gate |
| `issue-template.ps1` | `-List` / `-Show <type>` / `-Validate` over the resolved template set |
| `issue-template-lib.ps1` | **the single source of truth** for the enums, the taxonomy (`Get-IssueTypeTaxonomy`), theme detection (`Test-IssueThemeType`), and template resolution |

## Stage 2 — sync (github only)

Network stage. Refuses unless `tracker: github` **and** `treeSource: github`.
Composes the membership query of each selected preset (`githubQueryPresets`,
or `issueQuery` as the single default preset) with the limit knobs, fetches via
`gh`, and rewrites one snapshot per preset (`treeFile`, or `tree.<name>.md`
beside it when several presets are registered). `-Preset <name>` selects
presets (repeatable, comma-joined accepted), `-Preset all` means every preset,
and a plain run syncs the default preset only. One run shares one `asOf` anchor.

| Script | Role |
|---|---|
| `sync-github-tree.ps1` | fetch + map + write the tree file (the only network script) |
| `query-composition-lib.ps1` | the query reject list and knob composition — one implementation for the writer and the sync |

`-FromJson <file>` is the offline fixture mode the tests use; `-Check` is
deliberately offline-deferred (it points at stages 3 and 4 instead of pretending
to validate the remote).

### Where to look inside the two large scripts

Use this index before grepping a 900+ line script; the section comments in the
source carry the same numbers (grep `# --- <n>.`).

| Question / symptom | Script | Section |
|---|---|---|
| lookback window, `created:>=` anchor, pre-epoch guard | `sync-github-tree.ps1` | 2-3 (guard sits after the asOf anchor) |
| composed query, skipped knobs | `sync-github-tree.ps1` | 4 |
| `@me` unresolved, fixture mode | `sync-github-tree.ps1` | 5 |
| fetched/limit, gh list call | `sync-github-tree.ps1` | 6 |
| exact count, `total=` exact or floor | `sync-github-tree.ps1` | 7 |
| a row's status looks wrong, status coverage warning | `sync-github-tree.ps1` | 7b (native status fetch), 8 (precedence) |
| theme nesting/containment FAIL, section ids | `sync-github-tree.ps1` | 9, 12 |
| priority floor, row order, cap, truncation | `sync-github-tree.ps1` | 11, 13 |
| SUMMARY totals, the written tree file | `sync-github-tree.ps1` | 13-14 |
| manifest fields, presets, limits, repo | `sync-github-tree.ps1` | 1, 1b, 2 |
| issue type / theme type provisioning | `issue-tracker-init.ps1` | Issue-type provisioning (top) |
| `-Probe` evidence rows | `issue-tracker-init.ps1` | -Probe |
| `-Apply` validation errors, written manifest | `issue-tracker-init.ps1` | -Apply |
| template registry, `issueTemplateOverrides` | `issue-tracker-init.ps1` | Template registry |

## Stage 3 — gate

No network. `-Check` is the repo lint; a plain run regenerates the tree
(local-markdown) or no-ops with a pointer (github — the sync owns that file).

| Script | Role |
|---|---|
| `issue-tree.ps1` | validate the store, then regenerate / check / inventory the tree file |
| `template-version-lib.ps1` | the template fingerprint used by stage 4's drift gate |
| `bump-tree-template-version.ps1` | only run after editing `assets/tree-template.html` |

## Stage 4 — render

Turns `tree.md` into the self-contained `tree.html` (search, filter chips, deep
links, light/dark). Deterministic: same tree + same template → byte-identical
output.

| Script | Role |
|---|---|
| `render-issue-tree.ps1` | parse the tree grammar, hydrate `assets/tree-template.html`, `-Check` drift |

### Template versioning — drift detection and patch

The template's identity lives in `assets/tree-template.version.json` (`version` +
`sha256` of `assets/tree-template.html`); the render injects the version into the page
(head `tree-template-version` meta + footer), so every generated `.issues/tree.html`
states which template built it.

- **Every edit to `assets/tree-template.html` must bump the version** — run
  `pwsh <skill-folder>/scripts/bump-tree-template-version.ps1 -Version <new>` (it
  re-fingerprints the template and refuses downgrades). Until you do, every render and
  `-Check` fails with `changed without a version bump`, so an un-bumped template cannot
  ship. Current template is **v1.9.3** (the milestone select declares
  `color-scheme: light dark` and its options paint from `--panel`/`--text`, so
  the native option popup keeps contrast in dark mode instead of the UA's white
  surface with grey text; immersive per-type card palettes,
  scaled-up card typography, ordered 6-stage status rail, stacked parent deck
  navigation with remembered slide index and mobile `↑ Parent` control,
  milestone switcher: a milestone-bound preset (`milestone:"<title>"` in its
  query) is a tree bound to that milestone, the dropdown lists every
  milestone-bound preset on the page latest-first plus the active snapshot's
  row milestones and choosing one swaps the tree; presets that are not
  milestone-bound keep row filtering and their chip (reset on Clear, stale
  choices fall back to latest, row tags deduped under an active filter,
  Next card respects the filter) with optional
  `MILESTONES|`/`TYPES|` metadata lines, full-screen 3D spatial-tunnel slide
  mode, refined Aurora Glass motion system, live-tuning jig via `?jig=1`,
  reduced-motion fallbacks, shared status set, completion buckets, preset
  switcher, snapshot banner, hide-closed toggle, github-variant footer) —
  consumer drift
  detection covers those changes too: a page generated before the upgrade reports
  `version drift` and the patch is the same re-render.
- **Consumer repos detect drift at `-Check`**, before data staleness: the embedded
  version is compared against the installed template's recorded one —
  `version drift: generated with template vX, current template is vY` means a skill
  upgrade moved the template. Patch = re-run `render-issue-tree.ps1`, which re-embeds
  the new version (a pre-commit `-Fix` wiring does this automatically).

## Stage 5 — drift guard (github + treeSource: github)

Stages 3 and 4 are offline: they prove the view matches the snapshot, not that
the snapshot matches GitHub. A close on GitHub (`gh issue close` or a PR's
`Closes #N`) changes the source of truth outside the local checkout, so this
stage compares `treeFile` rows against GitHub's live issue states and titles.

| Script | Role |
|---|---|
| `wire-drift-guard.ps1` | `-Apply` installs the managed block into the active pre-push hook (called by `issue-tracker-init.ps1 -Apply` on first use); `-Check` proves the wiring offline |
| `check-github-tree-drift.ps1` | online check: theme + issue rows vs `gh api repos/<repo>/issues`, ignores PRs, fails closed (exit 2) on auth/network errors, exit 1 on drift; `-FromJson` is the offline fixture mode |

The hook stays out of pre-commit (offline by design) and instead blocks a push
carrying a stale tree; a close is followed by sync → render → commit of both
artifacts. There are no hosted CI workflows in this contract.

## The shared grammar

All three tree-aware parsers read the same lines. A change to the row format
touches every parser below, so change the grammar in one pass:

```text
FILTER|query                                 (optional; github snapshot echo)
SUMMARY|themes=N|issues=N|P0=N|P1=N|P2=N|P3=N|blocked=N
MILESTONES|{"id":"title",...}                (optional; github milestone map)
TYPES|{"id":"type",...}                      (optional; github native type map)
NEXT|id|theme|priority|status|title          (absent when nothing actionable)
## THEME|id|priority|status|title
- id|theme|parent|priority|status|title      (3 spaces per nesting level;
                                              title is last and may contain '|')
```

`MILESTONES|` and `TYPES|` are optional JSON-object metadata lines written by
`sync-github-tree.ps1` after `SUMMARY`; the renderer folds them onto matching
theme/row nodes so the HTML view can switch milestones, sort them naturally, and
color/type-badge cards. Older tree files without them remain valid.

Two sync rules keep a query-scoped snapshot (for example one milestone-bound
preset) complete without guessing:

- **Parent closure.** When the query excludes a child's native parent — a theme
  workstream can live in another milestone — the sync fetches the ancestor chain
  by issue number. A closure ancestor is context only: a theme ancestor supplies
  the section header, and a closure issue is never emitted as a row, so each tree
  stays bound to its own query. A parent that still cannot be fetched fails the
  run as before (ADR-0003).
- **Unthemed issues.** A non-theme row whose ancestor chain reaches no Theme is
  not guessed into a real theme and does not fail the run: it collects in the
  synthetic section `## THEME|no-theme|<priority>|<status>|Issues without a theme`,
  emitted last, with one warning naming the count. The section id is not an issue
  number, so the drift guard skips it (its rows are still compared).

- `issue-tree.ps1` writes it (local-markdown) and parses it in github mode.
- `render-issue-tree.ps1` parses it for the HTML view (one file per preset,
  embedded together when `githubQueryPresets` registers several).
- `sync-github-tree.ps1` writes it (github).
- `check-github-tree-drift.ps1` reads it for the live drift guard.

The `id|type|...` line of `issue-tree.ps1 -Inventory` is a **different**,
pipe-delimited dump for the caller — not this grammar.

## Which reference answers which question

| Question | File |
|---|---|
| which manifest key does what, and its validation | [manifest-schema.md](manifest-schema.md) |
| what shape an issue file must have | [issue-templates.md](issue-templates.md) |
| which rule applies to which tracker | [tracker-matrix.md](tracker-matrix.md) |
| which script owns which stage | this file |
