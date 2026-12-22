# The native issue model is the shared contract

The skill grew two issue vocabularies: GitHub issues carry their native fields
(status, milestone, labels, type, relationships, development), while the local
markdown store carried a hand-rolled frontmatter contract (`open`/`in-progress`/
`blocked`/`done`/`dropped`, no milestone, no PR links, no lateral relations).
A repo that used both stores — GitHub for triage, local files for a gated store
— had to translate between them by hand, and every local-only invention (a
status GitHub has no slot for, a field GitHub already models differently) widened
the gap. Readers of `.issues/tree.html` could not tell whether a status meant
the same thing on either route.

So we made the mapping one-directional and explicit: **GitHub's native issue
field model is the canonical contract; each store realizes it or declares a
deferred field.** The local store evolves to comply — it gained `milestone`,
`development` and `relationships`, adopted GitHub's planning statuses as its
canonical enum, and kept exactly one sanctioned local extension (`blocked`,
which GitHub realizes as a label). The pre-3.0 values `open`/`dropped` survive
as aliases because a contract that bricks every existing store on upgrade is a
contract nobody adopts. The manifest moved to `.issues/issue-tracker.json` in
the same release: the contract file belongs beside the store it describes
(documented in [migration.md](migration.md), not as a separate decision).

## Status

accepted

## Considered Options

- **Keep two vocabularies with a documented mapping.** Cheapest, but the
  mapping lives in prose nobody re-reads, so the stores drift apart again —
  exactly the failure this skill's ADR history exists to prevent (ADR-0001
  retired the label model for the same reason: two descriptions of one tree).
- **Make the local vocabulary canonical and adapt GitHub.** Rejected: GitHub's
  field model is server-enforced and shared across every consumer repo; a local
  dialect would have to be projected onto it at sync time and would diverge from
  what stakeholders see on GitHub.
- **Adopt the native model, break existing stores (no aliases).** Cleaner enum,
  but every consumer's gate would go red on upgrade for a field rename —
  rejected in favour of aliases, which make the canonical spelling a
  per-file, triage-time choice rather than a migration cliff.
- **Adopt the native model with aliases (chosen).** One vocabulary, zero
  required rewrites, an explicit `blocked` extension for the one live state
  GitHub expresses as a label, and deferred fields (`assignee`, `projects`,
  `updated`) named honestly instead of silently missing.

## Consequences

- The canonical enum (`draft`, `backlog`, `todo`, `in-progress`, `in-review`,
  `blocked`, `done`, `not-planned`, `duplicate`) is defined once in
  `scripts/issue-template-lib.ps1` and consumed by the gate, the manifest
  writer, the sync and the HTML view — buckets (live / settled / excluded) are
  variables, not scattered string comparisons, so a future status is one list
  edit plus its row in the contract table.
- Legacy `open`/`dropped` remain valid indefinitely; error messages list them,
  docs mark them non-canonical. The cost is permanent dual spellings in old
  stores — accepted, because the alternative is an upgrade cliff.
- `checklistStatuses` defaults to the whole live set, so acceptance criteria
  are a status question with one answer (ADR-0004's rule, unchanged in
  substance, re-scoped to the wider enum). A repo that pinned the old default
  must widen it to keep the same coverage — named in migration.md.
- The github route reads the native status through a supplemental paginated
  GraphQL search (`gh issue list --json` cannot carry `Issue.status`), keyed by
  issue number over the same membership; `state`/`stateReason` stay the
  documented fallback when a status is unmapped or that fetch fails, and the
  `status:` label remains the explicit override for open issues.
- Deferred fields are part of the contract on day one, so adding `assignee`
  later is an additive gate + table change, not a new decision.
