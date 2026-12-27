---
name: join-copilot-fc
description: "Extract (promote) a repo-level agent skill from the current repository into the github-copilot-fc skills factory and publish it as a user-level skill — the join-copilot-fc flow: locate the repo skill, strip repo-specific references, add metadata.version, commit and push inside the factory, then remove the skill from the source repo and repoint its references. Use when the user asks to 'promote this repo skill', 'extract the repo-level skill', 'move a skill into github-copilot-fc', 'make this repo skill public/user-level', 'install this repo skill globally', or says 'join-copilot-fc'. Not for updating, version-bumping, or fixing an already-published skill (use refine-copilot-fc), authoring a brand-new skill, or publishing skills that did not originate in a repo."
metadata:
  version: 1.1.5
  author: arisng
---

# Join the copilot-fc skills factory

Promote a repo-level skill into the `github-copilot-fc` factory and publish it as a
user-level skill. Run the pipeline **locate -> agnostize -> land in fc -> clean up source
-> verify**. The factory push is the install gate: report success only after it lands.

## 1. Locate the repo-level skill

Find `SKILL.md` files outside plugin/payload content. Common roots, checked in order:

1. `.github/skills/<name>/` (Copilot repo-level skills)
2. `.claude/skills/<name>/`, `.agents/skills/<name>/`, `.codex/skills/<name>/`
3. repo-root `skills/<name>/`

Match on the user's named skill; if several candidates remain, ask which one to extract.
Inventory the folder (`SKILL.md`, `scripts/`, `references/`, `assets/`) — everything in
it moves together.

## 2. Agnostize before copying

Rewrite repo-specific content in the **candidate copy**; step 4 owns the source repo. Read
[references/agnostic-checklist.md](references/agnostic-checklist.md) for the grep
patterns and before/after rewrites. Rules of thumb:

- Replace repo-local script paths (`tools/…`, `.github/…`, `task <x>`, repo gates) with
  the published path `~/.agents/skills/<name>/…` or generic wording.
- Keep behavior byte-identical: touch wording and paths only.
- A link-checker rejects markdown links to `~` paths: reference them as inline code.
- Validate the candidate copy before it reaches the factory: run skill-creator's
  `~/.agents/skills/skill-creator/scripts/quick_validate.py <candidate-dir>` and
  fix what it reports. The factory lint checks markdown; this checks frontmatter
  shape (including the angle-bracket ban in `references/agnostic-checklist.md`).
  A failure found here costs one edit — after the push it costs a follow-up
  commit, a re-push, and a reinstall.

## 3. Land the skill in the factory

Factory clone: `C:\Workplace\Agents\github-copilot-fc` (branch `main`, remote
`arisng/github-copilot-fc`). Confirm it rather than hunt for it: `git -C` that path must
report branch `main` with that remote. Ask the user only when the path is absent or the
check disagrees — do not enumerate candidate folders first.

1. Copy the agnostized folder to `skills/<name>/`.
2. Add public-skill metadata to the frontmatter (required so consumers can run
   `npx skills update -g`); keep `name` and `description` untouched:

   ```yaml
   metadata:
     version: 1.0.0
     author: arisng
   ```

3. Lint what you changed from the factory root with explicit paths: `npx --yes markdownlint-cli2 "skills/<name>/**/*.md"` (running from another directory reports "0 files" and lints nothing).
4. Commit with the factory's style — `agent(skill): add <name> skill`. Approved factory types are `agent`, `build`, `chore`, `copilot`, `devtool`, `docs`, `feat`, `refactor`, `style`, `test`; there is no `fix`, and follow-up fixes use `agent(skill): ...` (for example `agent(skill): clarify <name> trigger`). The pre-commit hook runs `workspace-check` in quick mode and prints the fix for whatever failed.
5. Push `origin main`. The pre-push hook runs `workspace-check` (the full suite:
   markdown lint, consistency, supply chain, pytest and Pester). Fix failures and
   re-push — the push landing is
   the publish gate.
6. Install what you pushed: `npx skills add arisng/github-copilot-fc -g -s <name> -y`
   the first time, `npx skills update <name> -g -y` on a refresh. This clone ships
   only `pre-commit` and `pre-push` hooks — the skills CLI is the install path, and
   `~/.agents/.skill-lock.json` records it. Step 5 verifies the install.

## 4. Clean up the source repo

1. Delete the skill directory from the source repo.
2. Grep the whole repo for the old skill path and repoint every reference (README,
   AGENTS.md, tool error messages, build recipes) to `~/.agents/skills/<name>/…`.
3. Run the repo's local gate (`task check`, `npm test`, hooks — discover it, do not
   guess) and fix what your edits broke.
4. Commit using the source repo's conventions: conventional commits, explicit staged
   paths, and `EXPECTED_HEAD=$(git rev-parse HEAD)` on shared-branch repos so the hook
   aborts if a sibling session moved HEAD. Push the source repo on the user's request.

## 5. Verify

- `git diff --no-index <fc>/skills/<name> ~/.agents/skills/<name>` → empty (installed
  copy matches the pushed factory copy).
- Validate frontmatter (skill-creator's `scripts/quick_validate.py`).
- Confirm the installed copy exists with `Test-Path ~/.agents/skills/<name>` and the
  lockfile records it — `Get-Content ~/.agents/.skill-lock.json -Raw | ConvertFrom-Json`
  and inspect `.skills.<name>` — instead of dumping the full `npx skills list -g --json`
  inventory.
- Smoke-test bundled scripts: `--help`, then one real end-to-end run in a temp dir;
  delete temp files afterwards.

## Guardrails

1. **Order is the contract:** agnostize -> factory commit -> factory push -> clean up
   source -> verify. The factory push is the publish gate; the source deletion lands
   only after it succeeds.
2. **One skill per run.** Start a fresh run for each additional skill.
3. **Correct with follow-up commits** in both repos; published history stays as is.
4. **Leave the source repo's gate green** — your reference edits ship in the same
   commit as the skill deletion.
5. **After a failed pre-commit hook, re-read `git status` before staging the
   correction.** The failed attempt's files are still staged and ride into the
   next commit under the wrong message.
6. **Publishing is the last step of this flow.** Once a skill is public, later
   corrections go through `refine-copilot-fc` (author mode when a factory clone is
   on this machine, consumer mode otherwise) — not through this pipeline again.
