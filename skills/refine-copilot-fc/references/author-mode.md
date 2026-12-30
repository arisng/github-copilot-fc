# Author mode — patch the factory clone directly

Read this when step 0 of [SKILL.md](../SKILL.md) resolved a usable clone and the
user asked to fix the defect rather than report it. The clone is the single
source of truth: edit it, gate it, push it, then refresh the installed copy.

## 1. Scope the edit

| Symptom | Where it lives | What to change |
|---|---|---|
| Wrong command, path, flag | `skills/<name>/SKILL.md` | the step that names it; check `references/` too |
| Missing branch of a decision | `SKILL.md` step list | add the branch, keep the numbered flow intact |
| Script bug | `skills/<name>/scripts/*.ps1` (or `.py`) | the script plus its test |
| Router mis-fires (skill not discovered, or discovered wrongly) | the `description` frontmatter field | the `USE FOR:` / `DO NOT USE FOR:` clauses |
| Undocumented detail | `references/<topic>.md` | add a section; keep the body under 500 lines |

Re-read the whole file first. A fix that satisfies the reported symptom while
contradicting the surrounding steps is a regression, and the factory gate cannot
see that — only the diff can.

**Keep it consumer-agnostic.** The factory ships to every consumer, so the clone
must not learn one consumer's repo names, gates, or directory layout. The rules:

- Replace consumer-local paths and commands with the contract (`the repo's gate`,
  `the consumer's build`) or the published path (`~/.agents/skills/<name>/...`).
- Reference a `~` path as inline code, never as a markdown link — the
  link-checker rejects a link into a home directory.
- Do not put angle brackets in the `description`; skill-creator's frontmatter
  validator rejects them even though the factory schema allows them.

The full grep-and-rewrite table lives in the `join-copilot-fc` skill's
`references/agnostic-checklist.md`; it is the same bar, applied in reverse (a
consumer finding is what makes a skill need that rewrite).

## 2. Bump the version — gated, not optional

```powershell
pwsh <skill-folder>/scripts/Set-SkillVersionBump.ps1 -Skill <name> -FactoryPath <clone> -Bump patch
```

- `patch` — wrong or stale content, a fixed script, no behavior contract changes.
- `minor` — a new decision branch, a new reference file, a new optional flag.
- `major` — a removed step, a changed default, an incompatible argument shape.

The script prints `VERSION|<skill>|<old>|<new>` and writes only the `metadata.version`
line. It refuses a skill with no `metadata.version`, a non-semver value, and any
downgrade. The factory's `check_skill_version_bump.py` fails the commit when a
changed `skills/<name>/` carries an unchanged version, so a forgotten bump is
caught twice.

Bump exactly the skills you changed. A version bump on an untouched skill is
noise the catalog gate then shows to everyone. A bump also changes the skill's
row in the generated catalog, so regenerate it (`task skills:catalog`) before
the gate.

## 3. Gate before committing

```powershell
cd <clone>
task lint          # pre-commit subset: markdown + schema/consistency (~10 s)
```

Iterate on `task lint`. For a script or test edit, run the scoped checks — the
`check-powershell.ps1 -Path` parse check below and the skill's own pytest
(`python3 -m pytest skills/<name>/tests -q -n auto`) — then let the pre-push hook
run the full suite on the tree you push. A manual `task check` before pushing
duplicates that ~2–3 min run; reserve it for debugging a pre-push failure.

For a `.ps1` edit, parse-check first — it is under a second and names the line:

```powershell
pwsh -NoProfile -File scripts/workspace/check-powershell.ps1 -Path skills/<name>
```

Two factory rules catch most skill edits:

- **Markdown lint is ratcheted.** A touched file must not add findings. MD004
  (bullet style), MD032 (blank line around a list), and MD031 (fenced block
  spacing) are the usual ones. Fix the file, never the baseline.
- **The catalog is generated.** A new or renamed skill, a changed frontmatter
  `description`, or a `metadata.version` bump makes `skills/README.md` stale.
  Regenerate with `task skills:catalog` (or
  `python3 scripts/workspace/generate-skills-catalog.py`) before `task lint`.

## 4. Commit and push

Commit message follows the factory constitution — `agent(skill): <summary>` for
skill content, `scripts(workspace):` for gate changes. Stage explicit paths;
never `git add .`.

```powershell
git -C <clone> add skills/<name>
git -C <clone> commit -m "agent(skill): <summary>"
git -C <clone> push origin main
```

The pre-push hook runs the full suite (~90-180 s of quiet before output). Slow is
the gate working. A push that touches `.github/workflows/` needs gh's token
instead of the credential manager — pass the two `-c` overrides the factory's
steering file documents (`credential.helper=` and the `gh auth git-credential`
helper) between `git` and `push origin main`.

## 5. Refresh and prove the installed copy

```powershell
npx skills update <name> -g -y
pwsh <skill-folder>/scripts/Get-SkillDrift.ps1 -Skill <name> -FactoryPath <clone>
```

`Get-SkillDrift.ps1` compares the installed folder against the clone and prints
`SUMMARY|0|identical` when they match. Anything else means the install did not
pick up the push — re-run the update before reporting success. If `npx skills
update <name> -g -y` answers `No installed skills found matching`, the skill is
on disk but not in the install lock: refresh and register it with
`npx skills add arisng/github-copilot-fc -g -s <name> -y`.

## Guardrails

1. **One skill per run.** Start a fresh run for the next skill.
2. **Correct with follow-up commits.** Published history stays as it is; force
   pushing the factory is not a refinement.
3. **Leave the clone clean.** After a failed hook, re-read `git status` — the
   failed attempt's files are still staged and would ride into the next commit
   under the wrong message.
4. **Never bypass the hook.** `--no-verify` skips the exact gate that keeps the
   published skill working for every consumer.
