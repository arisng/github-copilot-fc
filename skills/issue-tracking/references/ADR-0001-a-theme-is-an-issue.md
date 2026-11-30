# A theme is an issue, never a label

Every tracker this skill supports models a workstream the same way: as an issue — the **Theme** — that groups child issues as native sub-issues, carries its intent in its body, and accumulates stakeholder discussion as comments. The alternative we rejected is the label model, where a theme is a `theme:<slug>` label and no theme issue exists at all. We rejected it because it was already broken in practice: grouping was derivable from labels in one script, from `type: theme` in another, and from nothing at all in the sync, so the same store could describe two different trees. A theme is concrete and must be reviewed, discussed, and closed like any other issue, so it must *be* an issue. `realm`/`themeRealms` prefixing is retired with the label model: a namespace that changes a section id is a second, silent grouping axis, and grouping has exactly one axis.

## Status

accepted

## Considered Options

- **Label model** (`theme:<slug>`, no theme issue): zero migration cost, but no place for intent or discussion, and it cannot express a hierarchy.
- **Record model, local only** (`type: theme` frontmatter): already half-implemented, but says nothing about a remote tracker, so the model would differ per tracker — the drift this ADR exists to end.
- **Declared model** (`theme.model: issue|label`): makes the drift a configuration choice instead of an error; rejected because a guarantee a repo can switch off is not a guarantee.

## Consequences

- The label model is removed, not deprecated: a `theme*` label in `github` mode is a validation error naming the fix. This is a breaking change to the skill's own `schemaVersion`, accepted because there are no installed consumers yet — the writer now emits `schemaVersion: 2`, and a `1` manifest keeps routing until its next `-Apply` upgrades it.
- A **Theme** requires the `Theme` **issue type** to exist on the owner account. The skill verifies this at bootstrap and provisions it by GraphQL mutation rather than assuming a human ran a command.
- Membership is the native sub-issue relation only. Conflicting markers become errors instead of the current "promote the child and print a warning", which silently produced a snapshot contradicting the parent relation.
- Intent and discussion stay on the issue, not in the **Snapshot**. A **Theme** may start title-only; its body and its comment thread live and are read on the tracker, and the derived **Tree** renders neither. The grammar (`id|theme|parent|priority|status|title`) therefore does not change, and fetching `body`/`comments` is not required by this decision.
- Because a **Theme** is recognisable by its **Issue type**, the label marker retires in both trackers: `github` reads the native issue type, `local-markdown` reads `type: theme`. That makes the skill's older rule — "grouping semantics must never live in a `type` value" — obsolete, and it is deleted rather than reworded.
- Issue types are owner-scoped in GitHub, so provisioning once covers every repo that owner holds; the skill must fail closed when the type is absent rather than fall back to labels.
