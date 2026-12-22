---
name: blazor-component-layout
description: 'Organize this repository''s Blazor components with the feature-first folder standard: Features/ tree (Index.razor landing page, sibling routable pages, Components/ folders), strictly top-down visibility with no sibling or downward imports, promotion of shared components to the nearest common ancestor, and feature-scoped _Imports.razor. Use when creating, moving, renaming, splitting, extracting, or promoting a .razor page or component, when a page grows a SubFeature, when deciding where a component belongs, when a Build error or LAYOUT00x report points at a misplaced or cross-imported component, or when asked to audit the component tree against the standard. Covers the task lint-components gate and .githooks/pre-commit wiring.'
---

# Organize Blazor components (feature-first)

The authoritative rules live in
[references/blazor_component_folder_structure_standards.md](references/blazor_component_folder_structure_standards.md).
This skill is the procedure; the reference is the law.

The gate is `scripts/check_component_layout.py` (bundled with this skill; in a repo it runs via `task lint-components`
and the `.githooks/pre-commit` hook). Errors fail; warnings do not.

## Repo map

| Path | Role |
|---|---|
| `src/Blazor.Client/Features/` | WASM-bound routable pages + their components. |
| `src/Blazor/Features/` | `[ServerPinned]` pages (e.g. `Features/Admin/Index.razor`). |
| `Features/Index.razor` | The `/` landing page. |
| `Features/<Feature>/Index.razor` | The feature's landing route. |
| `Features/<Feature>/Components/` | Components used only by that feature. |
| `Features/Components/` | Design-system primitives shared by several features. |
| `scripts/check_component_layout.py` | The gate (LAYOUT001/002/003 errors, 101/102 warnings). |

Visibility model: a file at `Features/A/Components/X.razor` is **provided**
at `Features/A`. A file at `Features/A/Y.razor` **consumes** at
`Features/A`. A consumer may use a component provided at its own scope or any
ancestor scope. That is it.

## Workflow: place a new page or component

1. **Decide the scope.** Which feature owns this UI? A page only that feature
   routes to → inside that feature. A primitive several features share → only
   then `Features/Components/`.
2. **Choose the file name.**
   - New landing route for the feature → `Index.razor`.
   - Another route → a descriptive name beside `Index.razor`
     (`Features/Blueprints/Mail.razor`).
   - Non-routable child component → `Features/<Feature>/Components/Name.razor`.
3. **Never** place a `@page` file in a `Components/` folder.
4. **Wire imports** for the new scope with a feature-level `_Imports.razor`
   (see below) when the component is consumed from Components/.
5. **Validate**: `task lint-components`.

## Workflow: move or rename a page

Moving a `.razor` file changes four things beyond the file itself:

1. **Tailwind sources** — `src/Blazor/wwwroot/css/app-input.css` lists
   `@source` dirs. Remove a folder from the scan and its utilities are
   silently purged from `app.css`.
2. **Feature `_Imports.razor`** — the namespace matches the folder. A moved
   `Components/` folder needs its `@using` updated in the feature's
   `_Imports.razor`.
3. **Namespaces in `.cs` companions** — e.g.
   `SampleData.cs` declares `namespace Blazor.Client.Features.Showcase;`.
4. **Docs and demo copy** that name the old path (showcase pages tell users to
   delete `Features/Showcase/`).

Then run `task css` if Tailwind sources changed, and `task lint-components`.

## Workflow: promote a shared component

Two sibling features need `Panel.razor`:

1. Move the component to the nearest common ancestor's `Components/` folder
   (`Features/Components/Panel.razor` for top-level features).
2. Add `@using <Project>.Features.Components` to each consuming feature's
   `_Imports.razor` — or rely on the parent scope if they are direct
   children.
3. Delete the old feature-local copies.
4. `task lint-components` — LAYOUT003 must be clean.

Do **not** merge merely-similar components. Two different `Panel.razor`
files that represent different domain concepts stay separate (Rule of Three);
merging them creates a conditional god-component.

## Workflow: extract a SubFeature

A page accumulates child components not shared by its siblings:

1. Create `Features/<Feature>/<SubFeature>/`.
2. Move the page to `Features/<Feature>/<SubFeature>/Index.razor`.
3. Move its exclusive children to `Features/<Feature>/<SubFeature>/Components/`.
4. Add `Features/<Feature>/<SubFeature>/_Imports.razor` with the new
   Components namespace.
5. Update `@source` if Tailwind classes only existed under the old folder.
6. `task lint-components`.

## Gate reference

| Code | Meaning | Fix |
|---|---|---|
| LAYOUT001 | A `Pages/` folder exists under `src/` | Move pages into `Features/`. |
| LAYOUT002 | `@page` file inside `Components/` | Move it beside `Index.razor`. |
| LAYOUT003 | Sibling/downward component reference | Promote to a common ancestor's `Components/`. |
| LAYOUT101 | Tag resolves to no project component (warning) | Usually a library tag; verify. |
| LAYOUT102 | Feature folder without `Index.razor` (warning) | Add a landing page or confirm intent. |

Enable the hook once per clone: `git config core.hooksPath .githooks`.
Bypass deliberately with `git commit --no-verify` (CI still runs the gate).

## Validate

```text
task lint-components      # the gate
task build            # Fast feedback that the move did not break compilation
python scripts/check_component_layout.py --root . --strict   # warnings as errors
```

After any move, also run the render-mode guardrails so the route set stays
unchanged:

```text
python .github/skills/blazor-render-modes/scripts/check_render_modes.py
python .github/skills/blazor-render-modes/scripts/page_map.py --tree
```
