# The shared issue contract — GitHub-native first

One field model, two stores. **GitHub's native issue is the contract**: every
field a GitHub issue carries is the canonical definition, and each store either
realizes that field or explicitly defers it. The local markdown store
(`local-markdown`) evolves to comply with the contract; it never invents a field
GitHub has no place for, and it never drops one the contract declares. The
`github` tracker realizes the same contract natively and approximates what its
fetch surface (`gh issue list --json`) exposes — noted per field below.

Decision record: [ADR-0005](ADR-0005-the-native-issue-model-is-the-shared-contract.md).
Field-by-field store rules: [issue-templates.md](issue-templates.md) (local
files), [manifest-schema.md](manifest-schema.md) (tracker routing).
Migration from a pre-3.0 repo: [migration.md](migration.md).

## Fields

| Contract field | GitHub realization | Local frontmatter | Status |
|---|---|---|---|
| id | issue `number` | `id` — 4 digits, equals the `NNNN-` filename prefix | shared |
| title | `title` | `title` | shared |
| type | native issue **type** (single-select, not a label) | `type:` — one value from the manifest's `issueTypes` vocabulary | shared |
| status | planning **status** + closed **state reason** | `status:` — see [Status](#status) | shared |
| labels | labels | `labels:` — comma list, no grouping meaning | shared |
| priority | `priority:P0..P3` label convention (no native field) | `priority:` — `P0`–`P3`, a native field here | shared |
| milestone | milestone | `milestone:` — the milestone title as a scalar | shared (3.0) |
| relationships | sub-issues (`parent`), typed links (`blockedBy`/`blocking`, related, duplicate) | `theme:`/`parent:` tree links + `relationships:` typed entries | shared (3.0) |
| development | linked pull requests (development panel / timeline) | `development:` — PR refs | shared (3.0) |
| custom fields | project fields, issue-form inputs | template `requiredFields` / `optionalFields` frontmatter keys | shared |
| created | `createdAt` | `created:` — `YYYY-MM-DD` | shared |
| assignee | assignees | **deferred** — not modeled locally yet (template `assignees` is filing metadata, not an issue field) | GitHub-side |
| projects | project items | **deferred** — not modeled locally yet | GitHub-side |
| updated | `updatedAt` | **deferred** — no local timestamp is written today | GitHub-side |

**Deferred** means the contract declares the field, GitHub carries it, and the
local store knowingly does not yet — not that it is out of contract. Adding a
deferred field later is a minor evolution of this document plus its gate rules;
nothing else changes.

**Reading the GitHub fields from `gh`.** The native type is the `issueType`
field, not `type`: `gh issue view <n> --json number,title,state,issueType,labels,milestone`
(and the REST issue object carries it as `.type.name`). The live label set is
`gh label list --limit 200 --json name` — labels are repository data, so there is
no label file to cite.

## Status

The canonical status set is **GitHub's native planning status**, plus one
sanctioned local extension:

| Status | Kind | Meaning | Owes acceptance criteria | Completion |
|---|---|---|---|---|
| `draft` | live | filed but not ready for planning | yes | remaining work |
| `backlog` | live | parked below the active queue | yes | remaining work |
| `todo` | live | planned, not started | yes | remaining work |
| `in-progress` | live | underway | yes | remaining work |
| `in-review` | live | awaiting review | yes | remaining work |
| `blocked` | live | **local extension** — GitHub realizes it as a `blocked` label | yes | remaining work |
| `done` | settled | completed | no | **completes** the work |
| `not-planned` | settled | closed without completing (GitHub: `state_reason: not_planned`) | no | leaves the denominator |
| `duplicate` | settled | closed as a duplicate (GitHub: `state_reason: duplicate`) | no | leaves the denominator |

**Legacy aliases (accepted, not canonical).** Pre-3.0 stores carry `open` and
`dropped`. Both remain valid values forever (an alias never forces a rewrite):
`open` behaves as `todo`, `dropped` as `not-planned`. New records and new
snapshots should use the canonical spellings; a store may canonicalize file by
file during ordinary triage.

**Buckets** (one definition, shared by the gate and the HTML view):

- **live** = every non-settled status: `draft`, `backlog`, `todo`,
  `in-progress`, `in-review`, `blocked`, `open` — owes acceptance criteria and
  counts as remaining work in the theme-completion rule.
- **settled** = `done`, `not-planned`, `duplicate`, `dropped` — exempt from
  acceptance criteria; a theme at 100% must carry one of these.
- **excluded from the completion denominator** = `not-planned`, `duplicate`,
  `dropped` — closed without completing, so they are neither done nor
  remaining. Completion is `done / (children − excluded)`; an all-excluded
  theme is vacuously 100%.

**Where each side enforces it.** GitHub enforces its native status field
server-side. The local gate (`issue-tree.ps1`) validates the enum, applies the
acceptance-criteria scope (`checklistStatuses`, defaulting to the live set) and
the theme-completion rule against these buckets; `assets/tree-template.html`
computes the same completion formula so the printed percentage and the gate
verdict cannot disagree. The `github` tracker's sync resolves status with a
three-step precedence: the `status:<value>` **label** (open issues only — a
deliberate pin that outranks everything), then the **native `Issue.status`**
read through a supplemental paginated GraphQL search over the same membership
(`gh issue list --json` cannot carry it; the display name and stable category
key are normalized to the canonical token, `completed` → `done`), then the
**`state`/`stateReason` approximation** (`COMPLETED`→`done`,
`NOT_PLANNED`→`not-planned`, `DUPLICATE`→`duplicate`, open → `todo`). A native
token that disagrees with the issue's state is discarded with a warning;
unmapped statuses fall back with one coverage warning; a failed status fetch
degrades to the approximation with a warning — never to a false green.

## Field shapes (local store)

All three fields are **core fields**: permitted on every issue without a
template declaring them, validated by `issue-tree.ps1`, and rejected as
redeclarations in a template's `requiredFields`/`optionalFields`.

```yaml
milestone: v3.0                     # scalar: the milestone title (free text)
development: https://github.com/o/r/pull/12, o/r#34
                                    # comma list; each entry a URL or owner/repo#N
relationships: relates-to:0003, blocked-by:0004, duplicates:0005
                                    # comma list of <relation>:<NNNN>
```

- **`milestone`** — one milestone title. Absent = no milestone (GitHub's
  unmilestoned state).
- **`development`** — linked pull requests. Each entry is an `http(s)://` URL
  or an `owner/repo#N` ref; anything else fails the gate by name.
- **`relationships`** — typed links to other issues **in the same store**.
  Relations: `relates-to`, `blocked-by`, `duplicates`. Each target must be a
  4-digit id that exists, and may not be the issue itself — a typed link the
  gate cannot see is a link that silently rots, so malformed entries, unknown
  relations and dangling targets all fail with the file named.

The tree relations `theme:` and `parent:` are unchanged: they express
*hierarchy* (which workstream an issue belongs to), while `relationships`
expresses *lateral* links between issues. GitHub realizes hierarchy as native
sub-issues and lateral links as typed issue links; a file store has no
timeline, so the lateral relation lives in frontmatter.

## Parent and child types differ

A child issue must not have the same `type` as its parent. The rule is
type-agnostic: it covers every type in the taxonomy, the defaults
(`task`, `bug`, `feature`, `theme`) and the extensions a manifest enables
(`epic`, `chore`, any registered type) alike - a theme holds no theme, an epic
no epic, a feature no feature, a bug no bug, a task no task, an epic no epic.

An **untyped side is not a conflict**. When either the parent or the child
carries no type - the GitHub normal case, since most issues have no native
issue type - the pair passes. Only two non-blank, equal types (case-insensitive
after trim) fail.

Both stores gate it: `issue-tree.ps1` checks every adjacent pair in the
`parent:` walk of the local store, and `sync-github-tree.ps1` checks every
native sub-issue pair before it writes the tree. The ordering *below* theme
(`epic ⊃ task`, `epic ⊃ bug`, and so on) stays a modelling convention - the
containment order is not enforced - but type equality is, in both stores.

## What the gate enforces (local)

For every `NNNN-*.md`, beyond the pre-existing core/template rules:

1. `status` ∈ the canonical set ∪ legacy aliases (unknown values fail).
2. `milestone`, when present, is a non-empty scalar (the parser only stores
   scalars, so a structured value never reaches the record).
3. `development`, when present, parses as URL-or-`owner/repo#N` refs.
4. `relationships`, when present, parses as typed entries whose targets exist
   in the store and are not self-referential.
5. A child repeats no parent's `type` along its `parent:` chain (an untyped
   side is exempt - see [Parent and child types differ](#parent-and-child-types-differ)).
6. Acceptance criteria follow the **live** bucket; theme completion follows the
   **settled**/**excluded** buckets — both via the single definitions above.
