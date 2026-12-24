---
name: skill-lint-setup
description: >-
  Skill-frontmatter validation as local CI in any repo with Copilot skills:
  install a JSON Schema (description 10-1024 chars, kebab name, metadata.version
  optional for repo-level, required for user-level skills), a stdlib-only
  validator, a version-bump gate (changed skills move metadata.version when
  declared), a .githooks/pre-commit gate, and a Taskfile lint task; GitHub
  Actions stays opt-in and off by default; Copilot hooks are never used. USE
  FOR: (1) bootstrapping the gate into a fresh repo in one command; (2) wiring
  it into an existing repo with .githooks, core.hooksPath, a pre-commit hook, or
  a Taskfile - chain what exists, never clobber it; (3) enforcing a
  metadata.version bump when files under skills/<name>/ change; (4) opting into
  the cloud workflow with --ci. DO NOT USE FOR: authoring or improving skill
  content itself (use skill-creator), a one-off description length check (run
  scripts/validate_skill_frontmatter.py directly), or any Copilot
  hook/postToolUse automation (out of scope by design).
metadata:
  version: 0.5.4
  status: candidate
---

# Skill lint setup

Install one standard validation flow for `SKILL.md` frontmatter — local-first:
schema + validator + version-bump gate + git hook + Taskfile task. Cloud CI is
an opt-in extra, never the default gate.

## What gets installed

| File | Role |
|---|---|
| `schemas/skill.schema.json` | Canonical rules: description 10–1024 chars, kebab `name` ≤64, `metadata.version` optional for repo-level skills and required for user-level skills |
| `scripts/validate_skill_frontmatter.py` | Stdlib-only validator (no PyYAML/jsonschema); discovers `skills/` or `.github/skills/` and its schema; exit 0 green, 1 violations, 2 config error, 3 drift |
| `scripts/check_skill_version_bump.py` | Stdlib+git bump gate; exit 0 green/skipped, 1 forgot-to-bump, 2 config error |
| `.githooks/pre-commit` | Runs the validator, then the bump gate, on every commit |
| `core.hooksPath=.githooks` | Activates the hook (only when unset or already `.githooks`) |
| `Taskfile.yml` → `lint:skills` | Reported snippet running both checks; the script never edits Taskfile.yml |
| `.github/workflows/skill-lint.yml` | **Only with `--ci`**: `workflow_dispatch` trigger; push/PR triggers shipped commented out |

This skill's own layout follows the factory convention: executable code lives in
`scripts/` (`validate_frontmatter.py`, `check_skill_version_bump.py`,
`setup_skill_lint.py`), while `assets/` holds only non-executable seed content —
the schema and the pre-commit template the installer copies out.

**Skill level rule.** Repo-level skills may omit `metadata.version` (and
`metadata` entirely); user-level skills must declare it. The validator resolves
the level from the skills folder — `~/.copilot/skills`, `~/.agents/skills`, and
`~/.claude/skills` are user-level, any other location is repo-level — and
`--level repo|user` overrides the detection.

## Bootstrap a fresh repo

Run the installer once from this skill:

```bash
python3 scripts/setup_skill_lint.py --repo /path/to/repo
```

Then verify the gate fires:

```bash
cd /path/to/repo
python3 scripts/validate_skill_frontmatter.py   # expect green
python3 scripts/check_skill_version_bump.py     # expect green
git config --get core.hooksPath                 # expect .githooks
```

Flags: `--dry-run` reports without writing; `--force` overwrites (and warns
first whenever the file being replaced was not authored by this skill or was
locally edited); `--ci` adds the opt-in workflow; exit code 1 means one or more
`[WARN]`/`[FAIL]` lines need attention.

## Version-bump enforcement

`scripts/check_skill_version_bump.py` fails any change under `skills/<name>/`
whose `metadata.version` did not move since the comparison ref. It reuses the
validator's frontmatter parser (no second YAML reader) and is stdlib + git
only. Three modes, each wired into one layer of the local flow:

| Mode | Compares | Wired into |
|---|---|---|
| `--staged` | git index vs HEAD (exactly what the commit records) | `.githooks/pre-commit` |
| (default) | working tree vs HEAD, incl. untracked files | `task lint:skills` |
| `--base REF` | HEAD vs merge-base(REF, HEAD) | opt-in cloud workflow, PR/push events |

Rules: new skill (no baseline) passes - the schema governs its version;
removed `SKILL.md` passes - nothing to bump; a rename reads as remove + add
(bump manually if you track continuity); a downgrade fails ("versions must
increase"); a changed build-metadata suffix (`1.0.0+a` -> `1.0.0+b`) counts
as changed. Non-semver baselines compare by string inequality (format is the
validator's job). Baselines without `metadata.version` (pre-adoption history)
are skipped with an explicit line until the first enforced bump. A changed
repo-level skill whose current frontmatter omits `metadata.version` is skipped
with an explicit `[SKIP]` line (the validator still enforces the field for
user-level skills); unparseable frontmatter still fails and points at the
validator.

The staged mode also detects the partial-stage trap: if the working tree
already carries the bump but the index does not, the failure message says
`stage it: git add <path>`.

## Wire an existing repo

The installer refuses to clobber existing wiring. When it exits 1, resolve each
warning yourself:

- **Existing `.githooks/pre-commit`**: insert two lines **immediately after its
  shebang** (first checks to run, so a fast fail beats slower existing checks,
  and no later `set -e`/`exit` can skip them) —
  `python3 scripts/validate_skill_frontmatter.py || exit 1` and
  `python3 scripts/check_skill_version_bump.py --staged || exit 1`.
- **`core.hooksPath` set to another directory**: leave it; call both checks
  from a hook inside that directory.
- **`Taskfile.yml` already defines `lint:skills`** but it does not run both
  checks: the installer exits 1 with the snippet — reconcile by hand so the
  task cannot silently validate nothing or leave the bump rule unchecked.
- **Hook or task wired to the validator only** (an older install of this
  standard): the installer exits 1 — review the wiring, then re-run with
  `--force` to upgrade it to both checks.
- **No `.git`**: copy the files only; wire hooks when the repo is initialized.
  The bump gate is inert without git and says so on an explicit `[SKIP]` line.

## Opt into cloud CI

Cloud CI is disabled by default — local hooks are the primary gate. When the
team wants a runner too:

```bash
python3 scripts/setup_skill_lint.py --repo /path/to/repo --ci
```

Then uncomment `push:` / `pull_request:` in
`.github/workflows/skill-lint.yml` to enforce on every change; leaving them
commented keeps it manual (`workflow_dispatch` only).

## Validate without committing

```bash
python3 scripts/validate_skill_frontmatter.py --root /path/to/repo
python3 scripts/check_skill_version_bump.py --root /path/to/repo   # vs HEAD
# or, once wired: task lint:skills
```

## Layout discovery (one script, every repo shape)

The scripts find their own layout instead of assuming the factory's, so the
same bytes install unchanged everywhere and a drift check can compare them:

| What | Probed in order | Override |
|---|---|---|
| Skills folder | `skills/`, `.github/skills/` | `--skills-dir` (relative to `--root`) |
| Schema | `<root>/schemas/skill.schema.json`, beside the script, `<script dir>/schemas/skill.schema.json` | `--schema` |

A schema outside `--root` is only considered when the script itself sits inside
that repo (the `tools/skill-lint/` layout); an installed copy never adopts a
schema from wherever it happens to live, so the rules applied are always the
repo's own.

The bump gate keeps ONE repo-specific line — the `SKILLS_DIR_CANDIDATES` tuple —
and it may be trimmed to just the layout its repo uses without counting as
tampering.

## Checking for drift

An installed copy is a fork the moment it is written, and nothing used to say
whether it was current. `--check-drift` compares this repo's gate against the
installed standard (`~/.agents/skills/skill-lint-setup/scripts/`):

```bash
python3 scripts/validate_skill_frontmatter.py --check-drift
```

Exit 0 = in step, 3 = drifted (named file(s) listed), 2 = the installed standard
is missing. `validate_skill_frontmatter.py` is compared byte-for-byte;
`check_skill_version_bump.py` is compared with its candidate tuple neutralised,
so a legitimately trimmed layout is not reported as an edit.

A green drift check only proves this repo matches the copy installed on this
machine — it is not proof the rule matches upstream. Hand-editing the installed
copies (`~/.agents/skills/...`, `~/.copilot/skills/...`) makes the check compare
two edited copies and pass while `npx skills update` will overwrite them. Send
rule changes to the skill source (`github-copilot-fc`), push, then refresh
installs with `npx skills update`.

## Troubleshooting

- `gate is inert until a skill exists` (exit 0) — no `*/SKILL.md` in any probed
  folder. Intentional, and it is what lets a home repo carry the gate
  hibernating (see `home-repo-bootstrap`); note this diverges from the canonical
  github-copilot-fc gate, which FAILs an empty `skills/`. If the repo uses
  another layout, pass `--skills-dir` or trim `SKILLS_DIR_CANDIDATES`.
- `schema not found` (exit 2) — re-run the installer, or pass `--schema`; the
  message names a schema the script did discover when one exists.
- `drifted from the installed standard` (exit 3) — re-run the installer with
  `--force`, then re-apply the repo's skills-dir depth if it differs.
- Hook never fires — check `git config --get core.hooksPath` and that
  `.githooks/pre-commit` is executable (`chmod +x`).
- `python3/python not found` at commit time — install Python 3, or bypass once
  with `git commit --no-verify` (never as the default workflow).
- `files changed but metadata.version is still X` — bump `metadata.version` in
  that skill's `SKILL.md` and stage it; if the message says `stage it: git add`,
  the bump exists only in the working tree. Amending a skill change that was
  committed without a bump counts as a change too: bump, then re-stage.
- `--base REF is not a resolvable commit` (exit 2) — the ref is misspelled or
  the checkout lacks history; the opt-in workflow sets `fetch-depth: 0` for
  exactly this reason.
- `version-bump check inert` (`[SKIP]`, exit 0) — no git repository or no
  commits yet; expected during bootstrap, and the frontmatter gate still runs.
- Validator and repo disagree on a rule — the schema is the source of truth;
  edit `schemas/skill.schema.json`, not the validator.
