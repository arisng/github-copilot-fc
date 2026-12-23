# Migrating a repo to issue-tracking 3.0

3.0 adopts the shared issue contract
([issue-field-contract.md](issue-field-contract.md)) and moves the manifest
next to the store it describes. Three changes, all mechanical; nothing in your
issue files is invalidated.

## 1. Move the manifest (required)

The manifest moved from `.github/issue-tracker.json` to
**`.issues/issue-tracker.json`**. It lives with the store because it *is* the
store's contract (tracker, taxonomy, tree knobs) — one folder to read, and the
`.github/` tree stays purely GitHub-facing (templates, workflows).

Every script refuses a legacy manifest and prints the move command, so you
cannot miss it:

```text
issue-tree: legacy manifest at .github/issue-tracker.json - migrate it first:
New-Item -ItemType Directory -Force .issues; git mv .github/issue-tracker.json .issues/issue-tracker.json
(issue-tracking skill, references/migration.md)
```

Run it from the repo root (PowerShell / bash):

```powershell
New-Item -ItemType Directory -Force .issues | Out-Null
git mv .github/issue-tracker.json .issues/issue-tracker.json
```

```sh
mkdir -p .issues
git mv .github/issue-tracker.json .issues/issue-tracker.json
```

Then commit the move. Notes:

- `.issues/` may not exist yet (a `tracker: github` repo with no local store) —
  the `mkdir` above covers that; `issue-tracker-init.ps1 -Apply` creates it
  too.
- `pwsh <skill-folder>/scripts/issue-tracker-init.ps1 -Probe` reports
  `MANIFEST|legacy|.github/issue-tracker.json` plus a `MIGRATE|…` row until the
  move is done.
- Do **not** copy the file — two manifests is the split-brain this move
  prevents. `-Apply` refuses to write a new one while the legacy path exists.
- Update any repo doc or workflow comment that names the old path (grep for
  `.github/issue-tracker.json`).

## 2. Statuses (no action required)

The canonical set is GitHub's native planning status plus the local `blocked`
extension: `draft`, `backlog`, `todo`, `in-progress`, `in-review`, `blocked`,
`done`, `not-planned`, `duplicate`. Your existing `open` and `dropped` values
are **legacy aliases that stay valid** — the gate accepts them, the view renders
them, nothing fails.

Optional canonicalization (natural to do during triage, one file at a time):

| Was | Becomes |
|---|---|
| `status: open` | `status: todo` |
| `status: dropped` | `status: not-planned` |

Two things to check if you **pinned** `checklistStatuses` in the manifest:

- The shipped default is now the whole live set: `draft`, `backlog`, `todo`,
  `in-progress`, `in-review`, `blocked` (plus the legacy alias `open`), so a
  manifest **without** the key needs nothing.
- A manifest that carries the old default (`open`, `in-progress`, `blocked`)
  still validates, but its newer live statuses (`todo`, `draft`, `backlog`,
  `in-review`) are then **not** held to the acceptance-criteria rule. Widen it
  to the new default (or delete the key) to keep the fail-closed scope.

The theme-completion rule widened with the statuses: `not-planned` and
`duplicate` children now leave the denominator exactly like `dropped` did, and
a theme at 100% may carry any settled status, not just `done`/`dropped`.

## 3. New fields (optional)

`milestone`, `development` (linked PRs) and `relationships`
(`relates-to:`/`blocked-by:`/`duplicates:` ids) are now core fields you may
add to any issue. Omitting them is fully conformant — shapes and rules are in
[issue-field-contract.md](issue-field-contract.md).

## 4. Re-render the HTML view (required if you commit `.issues/tree.html`)

The tree template moved to **v1.4.0** (status set, completion buckets). A
committed `tree.html` from an older template reports version drift at the gate:

```text
TREE-HTML  .issues/tree.html version drift: generated with template v1.3.6, current template is v1.4.0
```

Patch = re-render, then both offline gates:

```powershell
pwsh <skill-folder>/scripts/render-issue-tree.ps1
pwsh <skill-folder>/scripts/issue-tree.ps1 -Check
pwsh <skill-folder>/scripts/render-issue-tree.ps1 -Check
```

(In `github mode` run `sync-github-tree.ps1` first — step 4's order.)

## 5. A child may not share its parent's type

Both stores refuse a child issue whose `type` repeats its parent's: a theme
holding a theme, an epic an epic, a task a task, and so on for every taxonomy
type. An untyped side is exempt, so most GitHub repos (issues with no native
type) need nothing. If the gate names a pair, either **retype the child** to the
type its work really is, or **flatten a redundant parent** (move the child up to
the grandparent and drop the grouping issue that no longer groups anything).
See [issue-field-contract.md](issue-field-contract.md#parent-and-child-types-differ).

## Gate messages if you skip a step

| You see | Meaning | Fix |
|---|---|---|
| `legacy manifest at .github/issue-tracker.json - migrate it first: …` | step 1 not done | run the `git mv` above |
| `MANIFEST\|legacy\|.github/issue-tracker.json` (from `-Probe`) | same, evidence row | same |
| `version drift: generated with template vX, current template is v1.4.0` | step 4 not done | re-render |
| `invalid status '<value>'` | a status outside the canonical set **and** aliases | use a value from the contract |
| `relationships '<entry>' does not exist` / `unknown relation` | a malformed or dangling typed link | fix the entry (contract shapes) |
| `child NNNN has the same type '<t>' as its parent NNNN` (issue-tree) | step 5: a child repeats its parent's type | retype the child, or flatten the redundant parent |
| `issue #N (type '<t>') is a child of #M (same type)` (sync) | step 5, GitHub side | same |
