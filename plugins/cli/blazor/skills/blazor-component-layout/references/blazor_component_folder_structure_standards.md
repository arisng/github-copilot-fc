# Blazor Component Folder Structure & Architecture Standards

*Distilled from Jon Hilton's ["How I organise my Blazor components"](https://jonhilton.net/blazor-component-folder-structure/)*

## 1. Directory Naming & Hierarchy

* **Feature-Centric Root:** Rename the default `Pages` folder to `Features` to enforce a domain- and feature-first mindset rather than a flat page-centric structure.
* **Recursive Fractal Pattern:** Every level of the hierarchy (root, feature, and sub-feature) follows the exact same structural template:
  * `Index.razor`: The primary entry/landing page for that specific scope (e.g., `Features/Index.razor` for the site home, `Features/FeatureA/Index.razor` for Feature A's home).
  * `Components/`: A dedicated subfolder containing UI components scoped strictly to that level and its descendants.
  * *Sibling Pages:* Additional routable pages within the same feature sit directly alongside `Index.razor` (e.g., `Features/FeatureA/AnotherPage.razor`).

### Reference Structure

```text
Features/
├── Components/               <-- App-wide generic UI primitives (Buttons, Modals, Panels)
├── Index.razor               <-- Default application landing page
└── FeatureA/
    ├── Components/           <-- Components exclusive to FeatureA
    ├── Index.razor           <-- FeatureA default landing page
    ├── AnotherPage.razor     <-- Secondary page within FeatureA
    └── SubFeature/
        ├── Components/       <-- Components exclusive to SubFeature
        └── Index.razor       <-- SubFeature default landing page
```

## 2. Dependency & Isolation Rules (The "Silo" Constraint)

* **Strict Unidirectional Top-Down Visibility:** Components may only reference shared components located at their **own level** or **higher up** in the directory tree.
* **No Sibling or Downward Imports:** A feature or page **must never** import or reference a component from a sibling feature folder or a nested sub-feature folder below it. Treat feature boundaries as solid walls.
* **Promotion Rule:** If a component inside a feature's `Components/` folder is legitimately needed by a sibling feature, it must be refactored and promoted ("pulled up") to the nearest common ancestor's `Components/` folder (e.g., `Features/Components/`).

## 3. Component Reusability & Refactoring Discipline

* **Colocation by Default:** Place new components in the `Components/` folder closest to the feature that uses them. Only place truly generic, design-system-level primitives (e.g., standard buttons, modals, base panels) in the top-level `Features/Components/` directory.
* **Sub-Feature Extraction:** When a single page within a feature grows complex and accumulates multiple dedicated child components not shared by sibling pages, extract that page into its own `SubFeature/` directory with its own `Index.razor` and `Components/` folder.
* **Resist Premature Abstraction (Rule of Three / Conceptual Identity):**
  * Do not rush to make components reusable across features merely because they share a similar visual structure or name (e.g., two different features having a `Panel.razor`).
  * Keep separate, feature-specific implementations (`FeatureA/Components/Panel.razor` vs. `FeatureB/Components/Panel.razor`) if they represent distinct domain concepts.
  * Prematurely merging components introduces conditional branching (`if/else` flags for different contexts), inflates complexity, and creates high-risk "god components" that developers are afraid to modify.

## 4. Enforcement (this repository)

The rules above are enforced by `scripts/check_component_layout.py`
(`task lint-components`, plus the `.githooks/pre-commit` gate):

| Rule | Code | Severity |
|---|---|---|
| No `Pages/` folder under `src/` | LAYOUT001 | error |
| A routable page (`@page`) inside a `Components/` folder | LAYOUT002 | error |
| Sibling/downward import (visibility is top-down only) | LAYOUT003 | error |
| PascalCase tag that resolves to no project component | LAYOUT101 | warning |
| A `Features/<Feature>/` folder without `Index.razor` | LAYOUT102 | warning |

`LAYOUT003` resolves tags by file name: a tag `<ShowcaseHeader>` maps to the
file `ShowcaseHeader.razor` and inherits that file's scope. A component in
`Features/A/Components/` is provided at `Features/A`, so it is visible to
`Features/A/**` and nothing else. Anything outside `Features/` (`Layout/`,
`App.razor`, `Routes.razor`) is project-wide.

Enable the hook once per clone: `git config core.hooksPath .githooks`.

## 5. Known exemptions

Razor slot syntax (`<Icon>…</Icon>`, `<Columns>…</Columns>` declared as
`RenderFragment` parameters by library components) closes over the same tag
name it opens, so the checker treats any tag with a closing tag as a slot and
never as a component reference. Framework tags (`Router`, `EditForm`,
`NavLink`, …) and library prefixes (`Bb`, `Lucide`) are excluded by name.
