# A theme section is identified by its issue number

A **Theme** is an issue, so its identity is the number the tracker gave it: `## THEME|0412|P2|open|Title`. We could have kept the derived `T-<slug>` form the label model produced, but a slug identity splits one workstream into two the moment a label changes, silently merges distinct ones when slugs collide, and reorders every section when any label is edited — the faults that made the old model untrustworthy. The number has one owner, never changes, and cannot collide.

## Status

accepted

## Consequences

- The number belongs to the tracker; this skill owns only its presentation. It renders zero-padded to **four** digits for alignment, and that width is a minimum, not a ceiling: issue `10000` renders as `10000` and is correct.
- Because the displayed width no longer carries meaning, section ordering **sorts numerically when the id is all digits** (string order otherwise). Sorting the padded text would put `10000` before `9999`.
- Local markdown already allocates its own four-character file prefixes, so both trackers emit the same grammar and the same ordering rule with different id authors.
- Removing the slug derivation deletes the realm/namespace prefix with it: a second grouping axis disguised as an id decoration has no way back in.
