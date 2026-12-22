# Acceptance criteria are gated by status, not by history

> **Amended by [ADR-0005](ADR-0005-the-native-issue-model-is-the-shared-contract.md):**
> the status vocabulary widened to the GitHub-native set (plus the `blocked`
> extension) and `checklistStatuses` now defaults to every live status. The
> decision below is unchanged — settled statuses are exempt, live ones are
> gated, unknown statuses fail closed — only the enumeration of those buckets
> moved.

A written acceptance criterion is what makes an issue actionable: it names the observable outcome a reviewer ticks or cites. So the template gate enforces one (`checklistSections`) instead of asking for it in prose. But *which* issues owe one is a status question, not a record question. Only work that is still live can be accepted later — `open`, `in-progress`, `blocked`. A `done` issue already has its outcome; a `dropped` issue never will. Gating every record made the rule retroactive, so a store filed before the gate existed had to invent criteria for work that was finished, or disable the rule wholesale and lose it for new work too. We rejected both: the first produces fiction dressed as evidence, the second trades a guarantee for a green build.

## Status

accepted

## Considered Options

- **Gate every record regardless of status** (the behaviour shipped in 2.5.0): one rule, no configuration, and a store that predates the gate cannot commit until every historic issue is edited. It was rejected because the only realistic escapes were a full backfill invented after the fact, or a per-type override that opts out permanently — including for new work.
- **Gate only `open`**: the smallest backfill, but the requirement evaporates the moment a developer starts work, which is exactly when the outcome is most usefully still negotiable. A status change would silently buy an exemption for the rest of the issue's life.
- **Scope by filing date** (`checklistStatusesSince: YYYY-MM-DD`): preserves "new issues are held to it" without touching history, but it is a second clock the gate must trust, and a reopened or rewritten issue filed before the cutoff is never re-checked. Status is authored, reviewable, and already required by the core frontmatter contract; a date is neither.
- **Per-record opt-out** (`checklist: exempt`): the escape is invisible in aggregate, so a store can drift to mostly-exempt with nothing naming the drift. A status is at least one enumerated field a reviewer reads in the diff.

## Consequences

- The rule is two halves that must move together: the section must exist **and** carry a written item, both skipped for an exempt status. Skipping only the item check would leave every legacy `done`/`dropped` file failing on the missing heading, so the exemption would never fire.
- `theme` stays exempt independently: it groups work and states intent, so it has no acceptance criteria at any status.
- A missing or unknown `status` is enforced, not exempt. The fail-closed choice matters because the status enum is already a required field — an absent status is an invalid record that must not also become a licence to omit the criterion.
- The scope is data, not code: `checklistStatuses` in the manifest replaces the default (`open`, `in-progress`, `blocked`) wholesale, so a repo can add `done` for an audit-style store or drop a state. The writer emits it only when it departs from the default, carries it across `-Force` rewrites, and refuses an unknown status name — a typo must not silently narrow the rule, and an empty list is refused because "enforce nothing" is exactly the outcome this ADR exists to prevent.
- Reopening settled work re-arms the rule on the next gate run, so `done` is a genuine end state rather than a parking place for issues that never got criteria.
- Validation and regeneration share one conformance call, so `-Check` and the tree writer cannot disagree: a store that would fail validation never has a tree written for it.
