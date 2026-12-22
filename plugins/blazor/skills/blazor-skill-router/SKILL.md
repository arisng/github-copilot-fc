---
name: blazor-skill-router
description: Route a Blazor task to the right skill, chain multiple skills into a workflow, and audit skill coverage of a Blazor codebase. Use when the user asks which Blazor skill to use, how to combine or sequence skills for a multi-step Blazor problem, what skills exist for Blazor work, or which repo-level skills to implement / user-level skills to install to close coverage gaps. Also use at the start of non-trivial Blazor tasks whose scope may span several aspects (render modes, UI/styling, forms, state/MVVM, data, auth, JS interop, realtime, testing, performance, deployment, Aspire, AgentBlazor). Do not use for editing skill files themselves (skill-creator) or for tasks already fully owned by one specific skill.
---

# Blazor skill router

Act as a router: analyze the user's Blazor intent, pick the most appropriate
skill(s) — repo-level or user-level — or chain several into one workflow, and
report coverage of Blazor aspects with concrete gaps.

## Workflow

1. **Classify intent.** Map the request to one or more aspect IDs from the
   taxonomy in `scripts/taxonomy.json` (read that file when the mapping is not
   obvious; each aspect lists `skill_keywords` and a `phase` for ordering).
   Use `references/routing-patterns.md` when the task is multi-step or you need
   a worked routing example.

2. **Refresh the index.** Run from the repo root:

```text
   python <plugin>/skills/blazor-skill-router/scripts/build_skill_index.py
   ```

   Installed Copilot plugins are scanned automatically from
   `~/.copilot/installed-plugins` (covers `dotnet-blazor:*`,
   `dotnet-test:*`, and the AgentBlazor `ab-*` skills on disk). Only
   Blazor-relevant skills are indexed — explicit overrides or a
   `blazor_markers` match (blazor, razor, agentblazor, bunit, ...); other
   discovered skills are excluded and only counted (audit via
   `skill-index.json`'s `excluded_skills` or rerun with `--include-all`).
   Only if the session exposes Blazor-relevant skills NOT installed on
   disk, write them to a temp JSON (`[{"name": "...", "description": "..."}]`,
   copy descriptions verbatim from the session skills list) and pass
   `--plugins-json <path>`; dedupe favors on-disk entries.

1. **Route or chain.** Read `index/skill-index.md` produced by the script:
   - Prefer **repo-level** skills over user-level for project conventions;
     prefer user-level over plugin for general techniques.
   - Pick the highest-confidence match for the primary aspect; add at most one
     skill per additional aspect the task truly touches.
   - For multi-aspect tasks, order skills by ascending `phase` and load each
     with the `skill` tool before acting on its domain. See
     `references/routing-patterns.md` for chaining rules and common chains.
   - If no skill covers an aspect, say so and offer the gap advice from the
     coverage report instead of improvising silently.

2. **Report coverage on request** ("what skills am I missing", "coverage
   audit"): present the table from `index/coverage-report.md` with status per
   aspect, then list gaps with the implement (repo-level) vs install
   (user-level) recommendation. Offer to scaffold a repo-level gap skill via
   skill-creator when `recommend` is `repo` or `either`.

## Index maintenance

- The script regenerates `index/` deterministically; never hand-edit files
  under `index/` (they are gitignored). Re-run after adding or renaming any
  skill.
- To make a skill route better, edit `scripts/taxonomy.json`: add
  `skill_keywords` for fuzzy matching, or a `skill_overrides` entry
  (`"skill-name": ["aspect-id", ...]`) for exact mapping. Prefer overrides for
  skills whose descriptions are vague. Use
  `skill_prefix_overrides` (`"ab-": [...]`) to classify a whole plugin family
  without listing every skill, and `skill_annotations` (exact name or
  trailing-`-` prefix key) to record a skill family's purpose in the index
  (e.g. `ab-*` = "Integrate AI Agent Chat into a Blazor web app via the
  AgentBlazor NuGet package"). Add terms to `blazor_markers` to widen index
  membership (a skill is indexed only if it matches a marker or an override).
  Secondary aspect memberships (non-primary rows a skill appears under) must
  score at least 2 and at least half the primary's score — a single incidental
  keyword mention never claims coverage.
- Keep every aspect's `phase` on a 10-step grid so new aspects slot between
  existing phases without renumbering.
- Add repo-extras (technologies baked into this project) as aspects with a
  narrow `repo_signals` list so they never false-positive on other repos.
