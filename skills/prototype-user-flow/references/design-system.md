# Design System: Explore with `ui-ux-pro-max`, Lock at `mifi`, Bind in `flows.json`

`prototype-user-flow` owns the lifecycle. `ui-ux-pro-max` is an external skill
used inside the prototype stages to craft throw-away design systems quickly; it
is not a second lifecycle owner. The durable design-system shape is whatever
`ui-ux-pro-max` persists (`MASTER.md` + `tokens.json` + page overrides), so the
artifact shape stays identical across repos and no repo-local dialect is
invented. This skill decides where those artifacts live, when they become
durable, and how they bind to the prototype.

`ui-ux-pro-max` stays installed as its own skill (for example under
`~/.agents/skills/ui-ux-pro-max`); this skill refers to its commands and outputs
and never copies its data or scripts.

## Terms

| Term | Meaning |
|---|---|
| **app** | One application scope in `prototypes/manifest.json` (and the matching app in `design-system/manifest.json`), e.g. `playground-lifeline-v2`. |
| **variant** | One design-system package under the app: one `ui-ux-pro-max` project, e.g. `lifeline-v2`. |
| **project-slug** | `ui-ux-pro-max`'s folder slug; it equals the variant slug. |

Single-app repo: the app scope is implicit and the durable home is
`design-system/<variant-slug>/`. Multi-app repo: the durable home is
`design-system/<app-slug>/<variant-slug>/`, and the adapter is scoped to the app
at `design-system/<app-slug>/adapter.json`.

## Artifact Durability

| `ui-ux-pro-max` artifact | Durable? | Home / rule |
|---|---|---|
| `MASTER.md` | Yes | `design-system/<app-slug>/<variant-slug>/MASTER.md` |
| `tokens.json` (W3C DTCG) | Yes | Same folder |
| `pages/<route-slug>.md` | Only for a deliberate page deviation | Same folder, `pages/`; page-level only (route slug, e.g. `/sessions` -> `sessions.md`) |
| `tokens.css` | No — derived | Regenerate from `tokens.json`; gitignored |
| `preview.html` | No — derived | Regenerate with `--preview`; gitignored |
| Console / ASCII output | No — transient | Not recorded |

## Phase 1 — Explore During `lofi` and `mifi` (Throw-Away)

While the visual direction is not locked, `ui-ux-pro-max` writes only into the
app's **scratch** folder, never into the repo-root `design-system/` home:

```text
prototypes/<app-slug>/design-system/<variant-slug>/   multi-app (scratch)
prototypes/design-system/<variant-slug>/              single-app (scratch)
```

Point `--output-dir` at the scratch parent and let `ui-ux-pro-max` create its
own `design-system/<project-slug>/` package:

```bash
python <ui-ux-pro-max>/scripts/search.py "<product> <industry> <keywords>" \
  --design-system --persist --tokens dtcg -p "<Variant Name>" \
  --output-dir "<prototypes-root>/<app-slug>"
# re-run with --force, or delete the scratch folder, to try another direction
```

The scratch `design-system/` folder under the prototype root is gitignored.
Run `--design-system` as many times as the exploration needs — the output is
throw-away until the `mifi` prototype is accepted. A `--page "<route-slug>"`
override created in scratch is also throw-away until lock.

## Phase 2 — Lock and Promote at `mifi`

A design system is **locked** when the `mifi` prototype passes its review.
Promote the reviewed package by hand into the durable home (copy only the files
that survived review):

```text
design-system/<app-slug>/<variant-slug>/MASTER.md
design-system/<app-slug>/<variant-slug>/tokens.json
design-system/<app-slug>/<variant-slug>/pages/<route-slug>.md   (deliberate deviations only)
```

Rules:

- **Never run `--force` against the committed `design-system/` home.**
  `ui-ux-pro-max` skips an existing `MASTER.md` (and existing page/token files)
  unless forced; to change a durable baseline, generate in scratch, review the
  diff, and merge by hand. Keep the `Generated:` line as provenance; do not
  backdate it.
- Do not commit `tokens.css` or `preview.html`. They are derived outputs.
- **Framework-neutral core.** `MASTER.md` and `tokens.json` keep the
  `ui-ux-pro-max` / DTCG shape. Implementation names live in an app-scoped
  adapter, not in the variant folder:

  ```json
  {
    "schema_version": "1.0",
    "target": "blazorblueprint-css",
    "map": { "color.primary": "--primary" }
  }
  ```

  One `adapter.json` per app: `design-system/<app-slug>/adapter.json`
  (single-app: `design-system/adapter.json`). The adapter is app-level, not
  per-variant, and there is no `adapters/` directory. Two apps in one repo may
  target different frameworks (for example BlazorBlueprint CSS variables and a
  MudBlazor theme).

## Bind in `flows.json`

At lock, record the binding in the app's `flows.json` through the CLI (never
hand-edit):

```bash
python3 scripts/manifest_cli.py set-design-system --file flows.json \
  --app "Playground.Lifeline.V2" --app-slug playground-lifeline-v2 \
  --variant lifeline-v2 \
  --baseline design-system/playground-lifeline-v2/lifeline-v2/MASTER.md \
  --tokens design-system/playground-lifeline-v2/lifeline-v2/tokens.json \
  --fidelity mifi
```

`set-design-system` computes `tokensSha256` from the `--tokens` file (or accepts
`--tokens-sha256` when the file is not co-located). The block:

| Field | Meaning |
|---|---|
| `app` | Human-readable app name (e.g. `Playground.Lifeline.V2`) |
| `appSlug` | App folder slug in both workspace manifests |
| `variant` | Variant (design-system package) slug |
| `baseline` | Repo-relative path to the durable `MASTER.md` |
| `tokens` | Repo-relative path to the durable `tokens.json` |
| `tokensSha256` | Hex SHA-256 of the `tokens.json` bytes at lock |
| `fidelity` | Stage at lock: `mifi` (or `hifi` if locked later) |

Binding rules:

- Required when a variant is registered in `design-system/` and its prototype
  reaches `mifi` or `hifi` (a registered variant may declare its prototype in
  `design-system/manifest.json`). Below `mifi` the design system is still
  throw-away.
- An unregistered prototype (no durable design-system home yet) passes with no
  binding.
- After lock the durable baseline is authoritative: `hifi` changes behaviour
  only and must not drift tokens or layout. Changing `MASTER.md` or `tokens.json`
  is a re-promotion and refreshes `tokensSha256`.
- Branding (`?tenant=`) is a global axis and never becomes a variant.

## Drift Prevention

- Explore in scratch only; promote once.
- After lock, edit the committed baseline deliberately and re-promote; never
  regenerate over it.
- `tokens.json` is the machine source; `adapter.json` maps its DTCG keys to the
  app's implementation names. A token without a mapping is a finding for the
  app's design-system audit.
- Treat the `mifi` tokens and layout classes as frozen during `hifi` (see the
  OpenPencil checkpoint in section 4 and promotion in section 6 of `SKILL.md`).
