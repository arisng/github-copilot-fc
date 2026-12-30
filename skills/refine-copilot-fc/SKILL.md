---
name: refine-copilot-fc
description: "Close the feedback loop from a consumer repo into the github-copilot-fc factory. Author mode patches a clone here (edit, bump version, gate, push, refresh install); consumer mode files a convention-compliant issue on arisng/github-copilot-fc (issue type, theme parent, priority label, written acceptance criteria). USE FOR: a published skill that failed or lacked a step; refining an installed skill; reporting feedback upstream. DO NOT USE FOR: promoting a repo-level skill (join-copilot-fc); authoring a new skill; backlog triage (triage-backlog); issue stores (issue-tracking); skill scoring (waza-cli)."
metadata:
  version: 1.0.3
  author: arisng
  status: candidate
---

# Refine the copilot-fc factory from a consumer repo

The feedback loop runs **evidence -> mode -> land -> verify**. A consumer session
notices that an installed skill is wrong, incomplete, or stale; this skill turns
that observation into either a direct patch of the authoring repo or a properly
shaped upstream issue. Pick one mode, never both, and report success only after
the mode's own gate passes.

Commands use `<skill-folder>` = the folder holding this SKILL.md
(`~/.agents/skills/refine-copilot-fc/` when installed).

## 0. Resolve the mode (mandatory first step)

```powershell
pwsh <skill-folder>/scripts/Resolve-FactoryClone.ps1
```

Rows: `FACTORY|<path>|<branch>|<remote>` when a clone is usable, else
`FACTORY|none|<reason>`. Resolution order is `-FactoryPath`, then
`COPILOT_FC_FACTORY`, then the conventional locations, then a sibling scan (the
folder named `github-copilot-fc` beside the current directory and beside its
parent), then a shallow scan of `-Root` when you pass one. A clone counts only
when `remote.origin.url` names `github-copilot-fc` — a folder with `.git` is not
evidence.

| Result | Mode |
|---|---|
| `FACTORY` with a path, and the user asked to fix / refine / patch it | **author** ([references/author-mode.md](references/author-mode.md)) |
| `FACTORY` with `none`, or the user asked to report / file / request upstream | **consumer** ([references/consumer-mode.md](references/consumer-mode.md)) |
| clone found but the user is not on that machine's owner account, or the checkout is dirty and the user wants it left alone | **consumer** |

Say which mode you chose and why before editing or filing. An ambiguous request
("this skill is wrong") defaults to **consumer** when no clone is writable:
a filed issue is recoverable, an unreviewed patch to a shared checkout is not.

## 1. Build the evidence package (both modes)

No mode starts without evidence that survives review. Collect, in the consumer
repo:

1. **Which skill and version** — `npx skills list` (or `~/.agents/.skill-lock.json`)
   gives the installed version and source commit.
2. **What went wrong** — the exact command, prompt, or step; the observed result;
   the expected result. Quote real output, never a paraphrase.
3. **Where in the factory** — the file and lines that carry the defect.
4. **Drift** — whether the installed copy already lags the factory:

   ```powershell
   pwsh <skill-folder>/scripts/Get-SkillDrift.ps1 -Skill <name> -FactoryPath <clone>
   ```

   Rows: `SKILL|<name>|installed=<v>|factory=<v>`, `DRIFT|<status>|<path>` per
   differing file (status `M`/`A`/`D`), then `SUMMARY|<n>|<reason>`. A large
   drift means "reinstall first" — a stale install is not a factory defect, and
   filing or patching on top of one wastes the round trip.

A defect that cannot be reproduced from the evidence is still filable, but say so
in the issue and downgrade the priority.

## 2. Land it in the chosen mode

### Author mode — patch the factory clone

Read [references/author-mode.md](references/author-mode.md) before editing. The
short form:

1. Edit only `skills/<name>/` in the clone; keep the skill consumer-agnostic
   (no consumer-repo names, paths, or gates) — the same agnostic bar the factory
   applies when publishing, captured in the `join-copilot-fc` skill's
   `references/agnostic-checklist.md`.
2. Bump the version of every changed skill:

   ```powershell
   pwsh <skill-folder>/scripts/Set-SkillVersionBump.ps1 -Skill <name> -FactoryPath <clone> -Bump patch
   ```

   Rows: `VERSION|<skill>|<old>|<new>`; refuses a missing `metadata.version`, a
   non-semver value, and a downgrade.
3. Run the factory's own gate from the clone root — `task lint` while iterating
   (~10 s); for a script or test edit run the skill's own tests, and let the
   pre-push hook run the full suite.
4. Commit and push with the factory's conventions; the pre-push hook is the
   publish gate.
5. Refresh the installed copy and prove it matches what landed (`npx skills
   update <name> -g -y`; a skill not in the install lock answers `No installed
   skills found matching` — refresh it with
   `npx skills add arisng/github-copilot-fc -g -s <name> -y`).

### Consumer mode — file the upstream issue

Read [references/consumer-mode.md](references/consumer-mode.md) — it carries the
`issue-tracking` conventions this must satisfy (native issue type, theme
membership through a native sub-issue, `priority:P0`-`P3` label, and written
acceptance criteria). The short form:

```powershell
pwsh <skill-folder>/scripts/New-UpstreamIssue.ps1 -Skill <name> -Type bug `
    -Title "<one line>" -Summary "<observed vs expected>" `
    -Acceptance "<observable outcome>" -Theme <theme-number> -DryRun
```

`-DryRun` prints the composed `gh` command and body path without touching
GitHub; drop it to file. The script refuses a body with no written acceptance
criterion, dedupes against existing issues, verifies the issue type exists on the
owner account, and ensures the `priority:*` label exists before creating.

## 3. Verify and report

| Mode | Proof required before reporting success |
|---|---|
| author | factory gate green; push landed (`git -C <clone> status -sb` clean, HEAD == origin); `Get-SkillDrift.ps1` now reports `identical` for the refreshed install |
| consumer | `gh issue view <n>` returns the issue with the intended type, label, and parent; the URL is handed to the user |

Report the mode, what changed (or the issue link), and what the user must do
next (`npx skills update <name> -g -y` for author mode; nothing for consumer
mode beyond tracking the issue).

## Guardrails

1. **One artifact per run.** Refining two skills is two runs; so is patching and
   filing the same defect.
2. **Evidence before action.** A patch without a reproduced symptom, or an issue
   without an observable acceptance criterion, is refused by the script and by
   review.
3. **Never edit a consumer repo to work around a skill defect.** The fix belongs
   in the factory; a consumer-local override is what the issue exists to prevent.
4. **Never push red.** The factory's pre-push hook runs the real suite; fix what
   it reports instead of bypassing it (`--no-verify` is not an option).
5. **Author mode leaves the clone clean.** No stray files, no reverted
   experiments, no staged leftovers from a failed hook — re-read `git status`
   before staging a correction.
6. **Consumer mode never mutates the factory.** No clone, no push, no local
   branch; the issue is the only output.
7. **Defer the conventions, don't restate them.** Issue shape comes from the
   `issue-tracking` skill; when it changes, this skill's body should not need a
   rewrite — only `references/consumer-mode.md` names the current field set.
