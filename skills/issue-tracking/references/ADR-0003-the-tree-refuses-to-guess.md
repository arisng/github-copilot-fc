# The tree refuses to guess at hierarchy

Two situations invite a plausible-looking tree built on an assumption, and we reject both. First, nested themes: a **Theme** may not be a sub-issue of another **Theme**, so hierarchy is exactly one level and mid-level grouping stays with epics. Second, an incomplete fetch: when a **Child issue**'s parent was excluded by the lookback window, the query, or the cap, the sync fails and names the missing parent instead of emitting the child under a default section. A tree that quietly relocates a workstream is worse than no tree, because every gate downstream validates the tree and none of them validates the assumption.

## Status

accepted

## Considered Options

- **Emit an `unattached` section with a warning**: honest, but it produces a snapshot the structural check then rejects, so the failure arrives one step later with a worse message.
- **Fall back to the repository's default section**: what the label model did, and the exact behaviour that hid unresolved themes.
- **Allow nested themes and take the outer one as the section**: ambiguity the grammar cannot express, since a row carries one `theme` field.

## Consequences

- Validation grows two rules that must live in the same single implementation the other theme rules use: nesting depth, and parent-presence against the fetched set.
- A consumer whose lookback window excludes old themes gets a red sync rather than a quiet one-row drift; the message must suggest widening the window or naming the parent in the query.

## Amendment (2027-01-02 — query-scoped snapshots)

A snapshot scoped to one milestone covers work that predates the Theme model: most of its issues are legacy roots or children of untyped groupings, so refusing every one of them makes a milestone-bound tree impossible. The refusal is therefore narrowed:

- **Unthemed issues are collected, not refused.** A non-theme row whose ancestor chain reaches no Theme lands in the explicit synthetic section `## THEME|no-theme|<priority>|<status>|Issues without a theme` (emitted last, one sync warning names the count). This is not the rejected `unattached` default section: the section's id and title state that the issue has no theme, and no row is relocated into a real theme. The section id is not an issue number, so the drift guard skips its header while still comparing its rows.
- **Parent closure resolves excluded ancestors.** A parent the query, lookback, or cap excluded is fetched by issue number for theme resolution. A closure ancestor is context only — a theme ancestor supplies the section header; it is never emitted as a row of its own.

Everything else still fails the run: a nested theme, a theme with no child in the fetched set, an open/closed parent/child type conflict, a parent chain with a cycle, and a parent that closure could not fetch.
