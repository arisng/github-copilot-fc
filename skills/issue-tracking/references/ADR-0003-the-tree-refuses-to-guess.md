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
