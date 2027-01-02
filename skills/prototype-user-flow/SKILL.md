---
name: prototype-user-flow
description: Map user roles and user flows to pages, screens, screen variants, components, and component variants across lofi, mifi, and hifi HTML prototypes with deterministic flows.json mutations via script, and lock the mifi design system with ui-ux-pro-max. Use when creating, updating, or mutating flows.json, declaring a single-app or multi-app prototypes/manifest.json workspace, initializing a repo's workflow.json (openpencil and taskfile opt-ins), exploring a design system with ui-ux-pro-max during lofi/mifi, promoting it into design-system/ and binding it in flows.json, authoring interactive HTML prototypes, transitioning between lofi, mifi, and hifi fidelity stages, or (only when the workflow enables it) bridging mifi prototypes through OpenPencil.
metadata:
  version: 2.4.0
  author: arisng
---

# prototype-user-flow

Map `User Role -> User Flow -> Page -> Screen -> Screen Variant -> Component -> Component Variant` into a validated `flows.json`, then build self-contained HTML prototypes through `lofi`, `mifi`, and `hifi` fidelity stages. Never hand-edit structural manifest fields; use the bundled CLI so ids, parent links, variants, and transitions stay consistent.

Use `references/manifest-schema.md` for the full data model, validation rules, folder convention, and fixture convention, `references/workflow-manifest.md` for the app-level workflow settings (`workflow.json`), `references/workspace-manifest.md` for the single-app/multi-app layout (`prototypes/manifest.json`), `references/design-system.md` for the `ui-ux-pro-max` design-system lifecycle, and `references/verification.md` for the cross-cutting prototype conventions (preference axes, scope switches, mobile emulation, the variant HUD and annotations) and the variant-sweep contract.

> **v2.0.0 — clean break.** The skill files were renamed to single-word names: `flows.json` (was `flow-manifest.json`), `workflow.json` (was `prototype-workflow.json`), and `map.json` (was `flow-map.json`). The `flows/` folder keeps its name beside `flows.json`. There is no dual-read fallback; a v1 repo renames the three files before using this version.

Commands below assume the skill directory is the working directory. Use `python3` (on Windows the launcher may be `python`).

## 0. Choose the Workspace Layout (`prototypes/manifest.json`)

`prototypes/` is the repo-root home of prototype artifacts. A single-app repo keeps the skill files directly under `prototypes/`. A repo that carries several apps nests one self-contained folder per app under `prototypes/<app-slug>/` and records the layout in `prototypes/manifest.json`:

```json
{
  "schema_version": "1.0",
  "layout": "multi-app",
  "apps": [
    { "slug": "playground-lifeline-v2", "name": "Lifeline V2 · Participant journey" }
  ]
}
```

An absent manifest, or `"layout": "single-app"`, means the flat shape. Every command below takes `--file <that app's flows.json>`, so in multi-app mode pass `prototypes/<app-slug>/flows.json` and keep `workflow.json` beside it. `design-system/` uses the same `manifest.json` envelope. Validate the layout with:

```bash
python3 scripts/manifest_cli.py validate-workspace --root prototypes
```

See `references/workspace-manifest.md` for the full shape and app-vs-variant vocabulary.

## 1. Initialize or Mutate `flows.json`

Starting from scratch (a new `prototypes/` folder, or `prototypes/<app-slug>/` in multi-app mode): create the manifest with `init` (below), then scaffold the flow-map hub from this skill's `assets/hub-template.html`, filling its placeholders from the manifest (a hub generator script of your own, or a copy-and-edit pass). After that the hub is regenerated from the manifest, never hand-edited.

The hub has two layouts, and a change to one must keep the other working. On a wide screen it is the canvas plus the Directory rail. On a phone (below 1000px) the canvas is hidden and only the top bar and the rail show, in full width and scrollable: the rail is the readable part, and `body` must allow the page to scroll there because it is `overflow: hidden` for the canvas. When you change the hub's layout, check both widths.

Initialize a new manifest (refuses to overwrite an existing file unless `--force`):

```bash
python3 scripts/manifest_cli.py init --file flows.json --fidelity lofi --viewport responsive --title "Feature Prototype"
# once per repo: the workflow's own settings (developer default: OpenPencil off, task surface on)
python3 scripts/manifest_cli.py init-workflow --file workflow.json
# consumer-targeted prototype: record the non-dev audience once (task surface and OpenPencil off)
# python3 scripts/manifest_cli.py init-workflow --file workflow.json --audience non-dev
```

Add entities in hierarchy order:

```bash
python3 scripts/manifest_cli.py add-role --file flows.json --id role_admin --name "Admin" --summary "Manages workspace access and settings"
python3 scripts/manifest_cli.py add-flow --file flows.json --id flow_invite --role role_admin --name "Invite Member" --goal "Send and track workspace invitations"
python3 scripts/manifest_cli.py add-page --file flows.json --id page_team --flow flow_invite --route "/team" --title "Team Management"
python3 scripts/manifest_cli.py add-screen --file flows.json --id scr_team_dir --page page_team --name "Team Directory"
python3 scripts/manifest_cli.py add-screen-variant --file flows.json --id svar_populated --screen scr_team_dir --name "populated" --description "Active members listed"
python3 scripts/manifest_cli.py add-screen-variant --file flows.json --id svar_empty --screen scr_team_dir --name "empty" --description "No active members yet"
python3 scripts/manifest_cli.py add-component --file flows.json --id comp_invite_btn --screen scr_team_dir --name "Invite CTA"
python3 scripts/manifest_cli.py add-component-variant --file flows.json --id cvar_primary --component comp_invite_btn --name "primary" --state "default"
python3 scripts/manifest_cli.py add-transition --file flows.json --id tr_last_remove --from-variant svar_populated --to-variant svar_empty --trigger "remove_last_member"
```

Ids must match `^[A-Za-z0-9][A-Za-z0-9_.-]*$` and be unique within their collection. Required text arguments cannot be empty. Parent references must already exist; a failed mutation leaves the manifest unchanged.

Optional fields: `--prototype <path>` on `add-page` and `add-screen` records the HTML file that implements the entity; `--fidelity <stage>` on `add-screen-variant` overrides the manifest fidelity for that variant (never lower than the manifest default).

Validate after every mutation:

```bash
python3 scripts/manifest_cli.py validate --file flows.json
```

`validate` exits `1` and prints one `ERROR:` line per issue (bad schema version, invalid fidelity/viewport, missing collections or fields, duplicate ids, invalid id format, dangling parent references or transition endpoints).

## 2. Execute Fidelity Stages in Order

1. **`lofi`** — information architecture: role-to-flow coverage, navigation routing, structural blocks, placeholder copy, and screen/variant switches. No heavy styling or state logic.
2. **`mifi`** — look and feel: typography, color tokens, spacing, iconography, and realistic fixture data via `window.__PROTO_FIXTURES__`. Keep JavaScript minimal so visual states are easy to inspect and adjust. Explore the visual direction with `ui-ux-pro-max` in the app's gitignored scratch folder (section 3); the design system is locked and promoted when this stage is accepted.
3. **`hifi`** — full interactive behavior: form validation, filtering, `localStorage` persistence, and executing `transitions`. Treat the approved `mifi` tokens and layout as frozen unless an interaction requires a targeted DOM addition; the locked design-system baseline is authoritative and `hifi` changes behaviour only.

Advance one stage at a time:

```bash
python3 scripts/manifest_cli.py set-fidelity --file flows.json --fidelity mifi
```

Skipping a stage or moving backward is rejected unless `--force` is passed.

### Revising after a stage is locked

A stage is locked once it has been approved and the manifest has advanced past
it. Revisions still arrive then, and each one is classified by what it changes:

- **Information-architecture (IA) revision** - a role, flow, page, screen,
  screen variant, or transition is added, removed, renamed, or re-parented.
- **Styling revision** - only tokens, markup, or fixture content change inside
  an existing screen or variant.

A styling revision stays in the current stage: edit the prototype and re-run
the stage's checks. An IA revision is structural and propagates upward, because
the higher-stage work was built on the old structure:

1. Mutate the manifest only through `manifest_cli.py` (`add-*` for a new entity;
   a rename or removal is the atomic JSON edit described in Gotchas), then
   `validate`.
2. Regenerate the flow-map hub from the manifest - it is derived, never
   hand-edited.
3. Restyle the new screen or variant at the current fidelity: it enters at the
   stage's quality, not at `lofi`.
4. Update the fixtures keyed by the new variant name, and add the transitions
   that reach it.
5. Re-run the stage gates that apply: the variant sweep (including the
   mobile-UA and preference-axis passes in `references/verification.md`), the
   artifact drift check, and the OpenPencil checkpoint when the workflow
   enables it.
6. Treat every derived artifact - rendered snapshots, OpenPencil imports and
   exports, the flow map and its hub - as stale until it is regenerated. The
   HUD reads `map.json`, so a manifest edit without regeneration leaves the
   variant list visibly stale.

`set-fidelity --force` backward moves are for re-opening a stage for a whole-stage
re-review; they are not the mechanism for patching one revision. When you do go
back, re-derive the stages above from the revised lower stage instead of
re-authoring them. Commit one revision per commit, so a reviewer sees exactly
what changed after sign-off.

## 3. Explore and Lock the Design System with `ui-ux-pro-max`

This skill owns the lifecycle; `ui-ux-pro-max` (an external skill) supplies the design-system shape and the rapid exploration. Its durable artifacts are `MASTER.md`, `tokens.json` (W3C DTCG), and `pages/<route-slug>.md` for deliberate page deviations; `tokens.css` and `preview.html` are derived and never committed.

- **Explore (`lofi` → `mifi`, throw-away).** Run `ui-ux-pro-max` with `--design-system --persist --tokens dtcg -p "<Variant Name>" --output-dir "<prototypes-root>/<app-slug>"` (single-app: `--output-dir "<prototypes-root>"`). Its output lands in the gitignored scratch `prototypes/<app-slug>/design-system/<variant-slug>/`; regenerate or delete it freely until the visual direction is chosen.
- **Lock (`mifi`).** When the `mifi` prototype is accepted, promote the reviewed package by hand into the durable home `design-system/<app-slug>/<variant-slug>/` (single-app: `design-system/<variant-slug>/`). Never run `--force` against the committed home; generate in scratch, review the diff, and merge. Keep the `Generated:` provenance line.
- **Bind.** Record the lock in `flows.json` with the CLI so drift is detectable:

```bash
python3 scripts/manifest_cli.py set-design-system --file flows.json \
  --app "Playground.Lifeline.V2" --app-slug playground-lifeline-v2 \
  --variant lifeline-v2 \
  --baseline design-system/playground-lifeline-v2/lifeline-v2/MASTER.md \
  --tokens design-system/playground-lifeline-v2/lifeline-v2/tokens.json --fidelity mifi
```

`design_system` is required when a registered variant's prototype reaches `mifi` or `hifi`; an unregistered prototype carries no binding. Framework names (BlazorBlueprint CSS variables, MudBlazor theme, …) never enter the variant package: they live in the app-scoped `design-system/<app-slug>/adapter.json` (single-app: `design-system/adapter.json`). See `references/design-system.md` for the full artifact table, binding fields, and drift rules.

## 4. Bridge `mifi` Through OpenPencil Before `hifi` (opt-in)

OpenPencil is an **opt-in** visual checkpoint before writing stateful JavaScript, and it is never a gate: the `mifi` stage passes on the prototype's own review. Whether a repo uses it is a workflow setting, not a judgement call at the moment:

```bash
python3 scripts/manifest_cli.py validate-workflow --file workflow.json
# openpencil=off (the default) -> skip this section entirely
# turn it on:  python3 scripts/manifest_cli.py set-workflow --file workflow.json --key openpencil --value true
```

When the resolved `openpencil` is `false`, skip every step below (capture, import, lint, export) without ceremony, and do not add OpenPencil artifacts to the repo. When it is `true`, run the procedure.

What it adds: a browser only shows that a page looks plausible, while OpenPencil turns the same page into an auditable design document - tokens become variables bound to layers, the screen becomes an inspectable tree, and lint rules catch contrast, text-size and touch-target defects that are invisible in a screenshot.

Procedure:

1. **Snapshot the rendered DOM.** A static importer never runs the page's JavaScript, so importing the page's HTML directly captures only empty frames. Serve the prototypes over HTTP, let each screen render, then save `document.documentElement.outerHTML` in the same folder depth as the page (so relative assets still resolve), for example `node tools/capture-rendered.mjs --base http://127.0.0.1:8765` writing `.rendered/<screen>/index.html`.
2. **Import each snapshot** with `--variables` (and `--modes` for light/dark if the prototype has a dark theme) so tokens map as design variables: `openpencil import .rendered/<screen>/index.html -o .openpencil/<screen>.fig --variables`.
3. **Lint and fix in the prototype**, never in the design document: `openpencil lint .openpencil/<screen>.fig --preset accessibility --json`. Fix contrast, small text and touch targets in the `mifi` stylesheet or the token layer, then recapture and re-import. Treat the `recommended` preset's `prefer-auto-layout` items as informational (an HTML import cannot know auto layout) and the `accessibility` preset's errors as worth fixing.
4. **Export for review**: `openpencil export .openpencil/<screen>.fig -f png -o review/<screen>.png`.
5. **Freeze the approved CSS variables and layout classes** so `hifi` behavior cannot drift the visuals.

Keep the artifacts derived, never edited: `.openpencil/`, `.rendered/` and the exported images are gitignored capture output. A change made by hand in a `.fig` is lost on the next import, and an import approximation (icons drawn from an `<svg><use>` sprite, for example) never flows back into the prototype. Edit the sources, then regenerate.

Detect drift instead of remembering it: stamp the source hashes at capture time and compare them with the artifacts, for example `node tools/check-artifacts.mjs` reporting when a source changed after the stamp or an artifact predates it. A passing drift check proves the artifact was regenerated, not that it is correct, so keep the variant sweep (page errors, overflow, unresolved icons) as the independent verification.

## 5. Generate Self-Contained HTML with Variant Switcher

Produce a self-contained HTML file that reads or embeds the validated `flows.json` and includes a compact switcher HUD to jump across `role`, `flow`, `screen`, `screen_variant`, and `fidelity` views during review. Drive screen variants from fixture data keyed by `screen_variant` name rather than hardcoding variant text in every DOM block.

On every page the switcher HUD is a floating, edge-snapped, draggable button opening a scrollable bottom sheet whose variant list comes from the generated `map.json` (never a hand-maintained duplicate), and prototype annotations (`.anno`) are moved into that sheet so none sit in page flow. Preference axes (density, text size, contrast, theme) are variants on every affected screen and resolve in one order: URL/variant override -> saved preference -> default. See `references/verification.md` for these conventions and the full variant-sweep contract the repo's `tools/sweep-variants.mjs` must satisfy (including the mobile-UA pass).

### Wire the task surface, then verify it

The workflow assumes the go-task CLI is installed on the machine, and the repo exposes its prototype tasks through the root `Taskfile.yml`. That task surface is the developer posture: the absent-key default is developer-centric, so a consumer-targeted prototype must explicitly opt out by recording `audience: non-dev` (`python3 scripts/manifest_cli.py set-workflow --file workflow.json --key audience --value non-dev`). Under `non-dev`, the task surface and OpenPencil are off, `verify_taskfile.py` exits 0 through its disabled short-circuit, and hand-over uses direct `node ...` / `python3 ...` commands the agent runs instead of asking the consumer to install `task`. See `references/workflow-manifest.md` for the profile posture. When the resolved `taskfile.enabled` is true (developer audience):

1. Include the prototype tasks from the root Taskfile (`includes: { proto: ./taskfiles/proto.yml }`, or whatever `taskfile.include` names).
2. Start from the skill's `assets/taskfile-proto.yml` and keep the tasks the workflow uses: `serve`, `stop`, `sweep`, `map:check`, `artifacts:check`, `capture`, and `openpencil:lint` only when OpenPencil is enabled. Copy the skill's `assets/serve.mjs` to `tools/serve.mjs`: `serve` and `stop` run it to guarantee one listener on the port (stale `http.server` listeners are stopped first), print copy-paste urls (`BIND=0.0.0.0` opts into LAN access), raise a best-effort Windows toast with the url, and stop the live server from any terminal. See `references/verification.md` for the serving contract. Also copy `assets/run-python.mjs` to `tools/run-python.mjs`: `map:check` runs `tools/generate_flow_map.py` through it, trying `python3` then `python` on macOS/Linux and `python` then `python3` on Windows. When OpenPencil is enabled, also copy `assets/openpencil-lint.mjs` to `tools/openpencil-lint.mjs`: `openpencil:lint` runs it with Node on every platform (no PowerShell dependency), reports accessibility findings, and fails only when `STRICT=true`.
3. Verify the wiring rather than trusting it: `python3 scripts/verify_taskfile.py --root .` checks the include, the tasks, and the binaries on PATH, and prints one `OK`/`FAIL` line per check. It never edits anything.

A remembered one-liner is the thing that rots; a task is what keeps the workflow runnable, so prefer a task for every command the flow needs more than once.

## 6. Promote Screens Into Their Page (hifi only)

Integration is a hifi activity - a promoted screen is a finished screen. Author the page with one placeholder per promoted screen:

```html
<!-- screen:edit -->
<!-- /screen:edit -->
```

and fill the placeholders with a build step of your own: it must refuse anything below hifi, read each promoted screen from the manifest (screen `status: integrated`, its `prototype` and `anchor`), and write the result to an ignored `build/` folder rather than over the authored page. In `iframe` mode the screen stays a separate file and is hosted by the page; in `inline` mode its markup is pasted in (only for screens that are truly static HTML - a JS-rendered drawer cannot be inlined).

## Standard Flows

Three worked scenarios. They share one loop: one manifest mutation at a time, validate, then open the hub.

**Commands:** `CLI` is `python3 ~/.agents/skills/prototype-user-flow/scripts/manifest_cli.py`. `M` is `prototypes/flows.json` (single-app) or `prototypes/<app-slug>/flows.json` (multi-app). `HUB` is `index.html` beside it. `SCRATCH` is `prototypes/design-system/` (single-app) or `prototypes/<app-slug>/design-system/` (multi-app), gitignored.

### A. Getting started from scratch

```bash
# 1. Registry (lofi is the default starting stage)
python3 CLI init --file M --fidelity lofi --viewport responsive --title "My Feature"

# 2. Hierarchy, in order: role -> flow -> page -> screen -> variant -> component
python3 CLI add-role  --file M --id role_agent --name "Agent"
python3 CLI add-flow  --file M --id flow_invite --role role_agent --name "Invite member"
python3 CLI add-page  --file M --id page_team --flow flow_invite --route /team --title "Team" --prototype pages/team/index.html
python3 CLI add-screen --file M --id scr_team_dir --page page_team --name "Team directory" --prototype pages/team/index.html --anchor dir
python3 CLI add-screen-variant --file M --id svar_populated --screen scr_team_dir --name populated
python3 CLI add-screen-variant --file M --id svar_empty --screen scr_team_dir --name empty
python3 CLI add-transition --file M --id tr_remove --from-variant svar_populated --to-variant svar_empty --trigger remove_last_member
python3 CLI validate --file M

# 3. Scaffold the hub from this skill's template, then generate
#    (copy assets/hub-template.html to prototypes/index.html and fill it from the manifest)
python3 CLI validate --file M

# 4. Files: one page file, screens as overlays or standalone
#    pages/team/index.html        (page + overlay screens)
#    pages/team/screens/dir.html  (optional standalone screen)
```

Lofi means structure only: placeholder copy, real routes and blocks, the screen/variant switches working. Do not spend time on styling yet.

### B. Iterating lofi -> mifi -> hifi

```bash
# Lofi review is done: one stage at a time, never skip
python3 CLI set-fidelity --file M --fidelity mifi
# ...craft the visual direction with ui-ux-pro-max into SCRATCH, iterate freely,
#    style the screens with the shared tokens, realistic fixtures...
#    re-check the hub against the manifest

# mifi review is done: promote SCRATCH -> design-system/<app-slug>/<variant-slug>/
# (MASTER.md, tokens.json, deliberate pages/*.md), then bind:
python3 CLI set-design-system --file M --app "<App>" --app-slug <app-slug> \
  --variant <variant-slug> --baseline design-system/<app-slug>/<variant-slug>/MASTER.md \
  --tokens design-system/<app-slug>/<variant-slug>/tokens.json --fidelity mifi

# optional OpenPencil checkpoint passed or skipped, tokens frozen
python3 CLI set-fidelity --file M --fidelity hifi
# ...add interactive behaviour, validation, localStorage, transitions...
#    re-check the hub against the manifest
```

Each stage may take many edits and browser reviews. The manifest stage changes only when the whole prototype is ready for the next kind of review, and the hub check plus the link check run after every round.

### C. Many iterations of one screen (standalone -> promoted)

```bash
# 1. Prototype the screen alone, uncoupled from its page
#    pages/team/screens/dir.html   (+ its own variants)
# 2. Point the manifest at it (empty anchor = standalone)
#    edit that screen's prototype field to pages/team/screens/dir.html and clear its anchor,
#    then validate (no remove/edit command exists, so this one field is a JSON edit)
python3 CLI validate --file M

# 3. Iterate the file freely; the page never changes
# 4. The winner: put the anchors back and promote at hifi
#    status: integrated, prototype: pages/team/index.html, anchor: dir
python3 CLI validate --file M
#    then run your placeholder build step

# 5. Retire the standalone file (no remove command: edit the JSON atomically, then validate)
python3 CLI validate --file M
```

Rule of thumb: while a screen is still changing shape, keep it standalone. Promote when it has stopped changing, and only at hifi.

## Gotchas

- **Hand-editing nested JSON**: manual edits leave dangling ids or skip transitions. Always run `manifest_cli.py validate` after any change.
- **Skipping validation after edits**: `add-*` commands reject bad parent links locally, but structural integrity across the whole file is proven only by `validate`.
- **Rewriting CSS during `hifi`**: adding interactive JavaScript tempts CSS refactoring. Keep `mifi` styling intact unless a specific interaction demands a new visual state.
- **`init --force` destroys content**: it replaces the whole manifest, including all entities and transitions.
- **No remove command**: the CLI can add but not delete entries. To retire one (a promoted screen's standalone file, a test variant), edit the JSON and run `validate` - it is the only way back, and it must still be atomic (write a temp file, then replace).
- **Shared fixture objects across variants**: deriving one variant from another without cloning its mutable arrays/objects lets one variant's action mutate another; clone on derive. A global scope switch (lifeline, workspace, tenant, role) must swap fixtures on detail pages too, not only lists.
- **Mobile emulation hides behind `(pointer: fine)`**: gate the phone shell on a user-agent class, not `(pointer: coarse)`; see `references/verification.md`.
- **Stale static servers share the port**: Windows binds `http.server` with `SO_REUSEADDR`, so an earlier session's server keeps its bind and answers requests with `Empty reply from server` (or serves another checkout). Use `tools/serve.mjs` (copied from `assets/serve.mjs`) for `serve`/`stop` instead of a bare `python -m http.server` task; see `references/verification.md`.
