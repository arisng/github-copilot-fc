# Flow Manifest Schema and Fixture Contract

## Hierarchy

Entities form a strict parent-child hierarchy:

1. `roles`: User personas or permission roles (`id`, `name`, `summary`).
2. `flows`: Task sequences owned by a role (`id`, `role_id`, `name`, `goal`).
3. `pages`: Routes or top-level containers belonging to a flow (`id`, `flow_id`, `route`, `title`).
4. `screens`: Distinct views within a page (`id`, `page_id`, `name`).
5. `screen_variants`: Macro states of a screen such as `populated`, `empty`, `loading`, `error`, or `restricted` (`id`, `screen_id`, `name`, `description`).
6. `components`: Modular UI regions inside a screen (`id`, `screen_id`, `name`).
7. `component_variants`: Local states or visual modes of a component (`id`, `component_id`, `name`, `state`).
8. `transitions`: State transitions between `screen_variants` triggered by user or data events (`id`, `from_screen_variant_id`, `to_screen_variant_id`, `trigger`).

## Top-Level Fields

- `schema_version`: must be `"1.0"`.
- `title`: Human-readable prototype name.
- `fidelity`: `"lofi"` | `"mifi"` | `"hifi"`.
- `viewport`: `"desktop"` | `"mobile"` | `"responsive"`.
- One array per entity collection, all required: `roles`, `flows`, `pages`, `screens`, `screen_variants`, `components`, `component_variants`, `transitions`.

## Optional Fields

- `pages[].prototype` and `screens[].prototype`: path to the HTML file that implements the entity, relative to the manifest (`pages/team/index.html`). Several screens may point at the same page file when they are overlays of it, distinguished by `anchor`; a screen being prototyped standalone points at `pages/<page-id>/screens/<screen-id>.html` with an empty `anchor`.
- `screens[].anchor`: the deep-link name inside the page file (`screen=edit`), so an overlay is reachable as `pages/team/index.html#member=p1&screen=edit`.
- `screen_variants[].fidelity`: overrides the manifest `fidelity` for this variant. It may only be equal to or higher than the manifest default (`lofi` < `mifi` < `hifi`); `validate` rejects a lower one.
- `design_system`: the lock binding written by `set-design-system` when the `mifi` design system is promoted into `design-system/` (see `references/design-system.md`). Shape: `{ "app", "appSlug", "variant", "baseline", "tokens", "tokensSha256", "fidelity" }`; all fields are non-empty strings, `tokensSha256` is 64 lowercase hex characters, and `fidelity` is `"mifi"` or `"hifi"` (`validate` rejects a malformed block). It is required once a registered variant's prototype reaches `mifi` or `hifi`; a prototype not yet registered in `design-system/` carries none.

## Validation Rules (`manifest_cli.py validate`)

`validate` exits `0` for a valid manifest and `1` with one `ERROR:` line per problem on stderr. It checks:

- `schema_version` equals `"1.0"`; `fidelity` and `viewport` are in their allowed sets.
- Every collection exists and is a JSON array; every entry is a JSON object.
- Every entry `id` is a non-empty string matching `^[A-Za-z0-9][A-Za-z0-9_.-]*$` and is unique within its collection.
- Optional fields (`summary`, `goal`, `description`, `state`) may be empty or absent.
- Every parent reference resolves to an existing entry in the target collection, and every transition endpoint resolves to an existing `screen_variant`.

## CLI Hardening Rules

- `init` refuses to overwrite an existing manifest unless `--force` is passed.
- `set-fidelity` advances one stage at a time (`lofi` -> `mifi` -> `hifi`). Skipping a stage or moving backward is rejected unless `--force` is passed; setting the current stage again is a no-op. `--force` re-opens a stage for re-review; it is not how one revision is patched after sign-off - see "Revising after a stage is locked" in `SKILL.md`.
- Every mutation validates its new id, required text, parent reference, and uniqueness before writing.
- Writes are atomic: content is written to a temporary file in the same directory and then renamed over the manifest, so an interrupted command never leaves a half-written JSON file.
- Failed mutations leave the existing manifest untouched.

## Folder Convention

The manifest is the registry of an `prototypes/` folder at the repo root. In a
single-app repo the files sit directly under `prototypes/`; in a multi-app repo
each app folder `prototypes/<app-slug>/` repeats the layout and
`prototypes/manifest.json` declares the layout (`references/workspace-manifest.md`):

```text
prototypes/
  manifest.json         workspace layout (optional; absent = single-app)
  flows.json
  workflow.json         repo workflow options (optional; absent = defaults)
  map.json              flow-map data (generated from flows.json)
  index.html            the flow-map hub (generated from flows.json)
  glossary.md
  assets/               shared CSS, JS, fonts, logos
  flows/<path>.md       the narrative per path (the folder keeps its name beside flows.json)
  pages/<page-id>/
    index.html          the page prototype (default variant)
    <variant>.html      other page variants
    screens/            standalone screen prototypes for this page
      <screen-id>.html
  design-system/        gitignored scratch for ui-ux-pro-max exploration (never durable)
```

The durable design system lives in the repo-root `design-system/` home; see
`references/design-system.md`.

A **Page** is a routed destination and owns a file under `pages/`. A **Screen** is a
surface inside it (an overlay, drawer, dialog) - by default it is addressed in the page
file by its `anchor`; when a designer builds it standalone under
`pages/<page-id>/screens/`, the manifest points `prototype` at that file with an empty
`anchor`, and promoting it back into the page restores the anchor and retires the file.
Branding (`?tenant=`) is a global axis, never a variant.

**Integration is hifi-only.** A screen may only be promoted into its page at `hifi`
fidelity: the page manifest must be at `hifi` (or a screen variant may raise its own
fidelity to `hifi`), and a build below that must refuse to embed it. A consumer's build
step fills `<!-- screen:<anchor> -->` placeholders in the page with the promoted screen and
writes the result to an ignored `build/` folder - the authored page is never overwritten.

## HTML Fixture Convention

In `mifi` and `hifi` HTML prototypes, expose a single `window.__PROTO_FIXTURES__` object keyed by `screen_variant` name (for example `populated`, `empty`, `error`) so the same DOM structure renders fixture data in `mifi` and responds to stateful transitions in `hifi`.

Clone a fixture when deriving another variant from it; shared mutable arrays or
objects let one variant's interaction change another's data. A preference axis
(row density, text size, contrast) is a set of screen variants too - see
`references/verification.md` for the `density-*` naming, resolution order,
scope-switch rule, and sweep checks.
