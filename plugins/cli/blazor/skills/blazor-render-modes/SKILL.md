---
name: blazor-render-modes
description: 'Manage Blazor render modes in this repository (codef-blazor). Switch the whole-app mode (InteractiveAuto, InteractiveServer, InteractiveWebAssembly, static SSR), set per-page or per-component interactivity, force static SSR on selected pages inside an interactive app, toggle prerendering, and keep server Program.cs wiring in sync. Factor-based decision playbook (business use case, user profile, interactivity, data locality, connectivity, SEO, cost) for recommending which mode fits a page or feature with clear analysis. Print a page tree with effective render modes and illustrate curated user journeys with page purposes. Use when the user asks to change, add, remove, select, recommend, or audit render modes or interactivity — or mentions @rendermode, prerender, HeadOutlet parity, AddInteractive*Components, AddInteractive*RenderMode, ExcludeFromInteractiveRouting, page map, user flow, or render-mode runtime errors such as "not supported by Interactive Server rendering".'
---

# Manage render modes

Manage interactivity in this Blazor Web App (.NET 10, interactive server +
WebAssembly hosting). Treat every change as a multi-file invariant: the mode
declared in `App.razor` and the server wiring in `Program.cs` must agree.

## Repo map

| File | Role |
|---|---|
| `src/Blazor/App.razor` | Whole-app mode on `<Routes @rendermode="...">`; must mirror on `<HeadOutlet>`. Contains `@using static Microsoft.AspNetCore.Components.Web.RenderMode` for short syntax. |
| `src/Blazor/Program.cs` | Server wiring: `AddRazorComponents().AddInteractiveServerComponents().AddInteractiveWebAssemblyComponents()` and `MapRazorComponents<App>().AddInteractiveServerRenderMode().AddInteractiveWebAssemblyRenderMode()`. |
| `src/Blazor.Client/` | Every WASM-bound routable page lives here — required for WebAssembly/Auto modes to ship in the browser bundle. |
| `src/Blazor/Features/` (+ `Layout/`) | `[ServerPinned]` server-only pages (e.g. `/admin`) live here so they never ship in the WASM bundle; `Routes.razor` discovers their routes via `AdditionalAssemblies` (`Assembly.Load("Blazor")`, guarded to non-browser). |
| `src/Blazor.Client/_Imports.razor` | Has `Microsoft.AspNetCore.Components.Web` but NOT `@using static ...RenderMode`; add it before using bare `@rendermode InteractiveServer` syntax on pages. |
| `src/Blazor.Client/Program.cs` | WASM DI: components executing in the browser resolve services from THIS file, not the server's. |
| `src/Blazor.Shared/ServerPinnedAttribute.cs`, `ServerOnlyAttribute.cs` | The render-mode pin (`App.razor` reads it from endpoint metadata) and the server-only-service marker; placement enforced by the analyzer (`RBM00x`), the service leak by `ServerOnlyLeakTests` |
| `.github/skills/blazor-render-modes/page-map.json` | Curated page purposes, audiences, and user journeys consumed by `scripts/page_map.py`. |

Baseline: global `InteractiveAuto` with both wiring pairs enabled.

## Choose or recommend a render mode (fast path)

When asked "which render mode should X use", answer in this order.

**Step 1 — hard rules (short-circuit):**

- SEO/marketing/lead-gen/content with no interactivity → **static SSR**.
- Staff/LOB pages using server-only services → **InteractiveServer**.
- Offline/field-first → **InteractiveWebAssembly** (Auto only if a
  one-time online bootstrap for the bundle is guaranteed).
- Public interactive app → **InteractiveAuto** (this repo's default).
- This repo's constraints: page-level `@rendermode` is inert under the
  global mode; never put `[ExcludeFromInteractiveRouting]` on an
  interactively-rendered page (circuit boots to 404); cross-boundary
  links stay plain anchors — enhanced navigation handles every crossing,
  including WASM-phase visits to server-assembly routes (verified in a
  live browser; `forceLoad: true` not required).

**Step 2 — factor matrix (when rules alone don't decide):**

| Factor | Static SSR | Server | WASM | Auto |
|---|---|---|---|---|
| SEO / shareable URL | ●●● | ○ | ○ | ○ |
| No interactivity | ●●● | – | – | – |
| Forms-only CRUD | ● | ●●● | ●● | ●● |
| Rich client state (editors, DnD) | – | ●● | ●●● | ●●● |
| Realtime push / collaboration | – | ●●● | ●● | ●● |
| Server-only data / secrets | – | ●●● | ✗ | ⚠ trap |
| Offline / intermittent | – | ✗ | ●●● | ●● |
| Anonymous high-traffic reads | ●●● | ● | ● | ●● |
| Staff intranet, always online | – | ●●● | ● | ●● |
| Fast first paint | ●●● | ●● | ● | ●●● |
| Post-load interaction latency | – | ●●● | ●●● | ●●● |
| Ops simplicity (single server) | ●●● | ●●● | ●● | ●● |

Pick the mode with the strongest ●●● and no ✗/⚠ among the factors the
prompt actually cares about — and name which factors decided it. Full
factor tables (business use case, user profile, connectivity, scale),
tie-break rules, and worked examples:
[references/render-mode-playbook.md](references/render-mode-playbook.md).
Per-mode use-case tables with in-repo examples:
[render-mode-reference.md § Real-life use cases](references/render-mode-reference.md#real-life-use-cases).

**Step 3 — map to this repo's architecture:**

| Slot | Mechanism |
|---|---|
| Global default | `PageRenderMode` fallback (`InteractiveAuto`) |
| Static exception | `[ExcludeFromInteractiveRouting]` + null branch (bare `@layout`) |
| Pinned section | `[ServerPinned]` attribute on the page (endpoint metadata in `App.razor`); no path fallback — misplaced pins fail the analyzer (`RBM003`/`RBM004`) at build, a forgotten pin on a server-only page fails `ServerOnlyLeakTests` |
| Per-page | page `@rendermode` — only when no global mode exists |
| Whole-app switch | `App.razor` Routes + `Program.cs` wiring table |

**Reply format:** recommendation + confidence; the factors that decided it;
the architecture slot; 1-2 watch-outs from the error catalog.

## Workflow: map pages and user flows

Inventory every route with its effective render mode and illustrate the
user journeys with page purposes. **Illustration only** — the script never
validates and never gates; enforcement lives in the analyzer and the
architecture tests (see Validate). Run this before recommending modes (the
diagram is the ground truth the fast path reasons over) and after adding or
renaming pages.

1. `python <plugin>/skills/blazor-render-modes/scripts/page_map.py` —
   **Mermaid flowchart of the whole page tree** (default view), every node
   labeled with its route, **effective render mode**, and purpose. This is
   the view to paste into a chat or PR for review.
2. `python <plugin>/skills/blazor-render-modes/scripts/page_map.py --tree` —
   the same inventory as an ASCII tree: effective mode and how it was
   determined (global, PageRenderMode branch, static-SSR attribute,
   fallback, or inert page directive), prerender status, purpose, audience.
3. `python <plugin>/skills/blazor-render-modes/scripts/page_map.py --flow` —
   a Mermaid flowchart per curated journey in
   [page-map.json](page-map.json) (or `--flow <id>` for one journey); each
   node carries route, mode, and purpose, and edges that cross render modes
   are labeled `cross-mode`.
4. After adding/removing pages: `... --init` scaffolds fresh manifest
   entries (refuses to overwrite; `--force` replaces). Fill
   `purpose`/`audience`, then keep `journeys` (`id`, `title`, `steps`)
   current.

Purposes double as the *business use-case* factor of the playbook — keep
them accurate. The script prints `[note]` for gaps it cannot draw (a route
with no purpose mapping, a manifest entry for a route that no longer exists,
a journey step pointing at an unknown route) and still exits 0: it is a
mirror, not a gate. If you need those gaps enforced, run the architecture
tests.

## Workflow: switch the whole-app mode

1. Edit `src/Blazor/App.razor` — set the same mode on both tags (remove the
   attributes entirely for static SSR):

   ```razor
   <HeadOutlet @rendermode="InteractiveServer" />
   ...
   <Routes @rendermode="InteractiveServer" />
   ```

2. Sync `src/Blazor/Program.cs` wiring to the target mode using the table in
   [references/render-mode-reference.md](references/render-mode-reference.md).
   Apply mode-reduction cleanup: delete the `AddInteractive*` service call and
   the matching `AddInteractive*RenderMode` mapping call for any mode the app
   no longer uses.
3. When dropping WebAssembly/Auto, keep the `Blazor.Client` project reference
   and `AddAdditionalAssemblies(...)` — pages live there and still render
   interactively on the server. Only the WebAssembly wiring goes.
4. Preserve `AddBlazorBlueprintComponents()` in both `Program.cs` files.
5. Validate (see below).

## Workflow: per-page or per-component render modes

**Gate — check the mode topology first.** In this repo's baseline,
interactivity is GLOBAL (`@rendermode` on `<Routes>`). Routable pages then
inherit the Router's mode: a page-level `@rendermode` directive is **inert**
(verified empirically — no render boundary is created and the directive's
prerender setting is ignored). Under a global mode, deviate per-page with the
static-SSR workflow below, or pin a whole section to one interactive mode
with the backoffice workflow below. To let each page choose its own
interactive mode freely, first remove the global mode from `Routes` and adopt
per-page interactivity.

In a **per-page app** (no `@rendermode` on `<Routes>`):

- Short syntax needs the static using — bare `@rendermode InteractiveServer`
  fails to compile (CS0103) without it. Add to
  `src/Blazor.Client/_Imports.razor`:
  `@using static Microsoft.AspNetCore.Components.Web.RenderMode`
  (or qualify each usage as `RenderMode.InteractiveServer`).
- Page: `@rendermode InteractiveServer` under `@page`. Instance:
  `<MyComponent @rendermode="InteractiveServer" />`.
- WebAssembly/Auto components must live in (or be referenced by)
  `Blazor.Client`. Confirm the mode's server wiring exists before adding it.
- Children inherit the parent's mode — never assign a different interactive
  mode to a child (runtime error). Parameters must be serializable: no
  `RenderFragment`/child content — wrap in a plain component.
- The directive rejects `new ...` instances (RZ1041) but accepts
  `@(new InteractiveServerRenderMode(prerender: false))` or a static field
  (both compile-verified; see reference).

## Workflow: force static SSR on selected pages of an interactive app

Do NOT remove the global mode. Annotate the page and make `App.razor`
conditional:

```razor
@attribute [ExcludeFromInteractiveRouting]
```

```razor
<Routes @rendermode="@PageRenderMode" />
<HeadOutlet @rendermode="@PageRenderMode" />

@code {
    [CascadingParameter]
    private HttpContext HttpContext { get; set; } = default!;

    private IComponentRenderMode? PageRenderMode
        => HttpContext.AcceptsInteractiveRouting() ? InteractiveAuto : null;
}
```

Use the interactive mode the app already runs (here `InteractiveAuto`).
`App.razor` has no `_Imports.razor` in this repo, so add
`@using Microsoft.AspNetCore.Components.Routing` at the top of `App.razor`
(for `AcceptsInteractiveRouting`) — without it the snippet fails to compile
(CS1061). Full snippet and caveats: reference file.

## Workflow: pin a section to one interactive mode (backoffice/LOB)

For staff-facing or line-of-business sections, extend the dynamic
`PageRenderMode` in `App.razor` instead of leaving them on the global
default. The pin is a page-level `[ServerPinned]` attribute, read from
the matched endpoint's metadata in `App.razor`; the badge, the analyzer
(`RBM003`/`RBM004`), and the architecture tests all read the same attribute
off the page type, so the mechanism, the visualization, and the guardrail
cannot drift:

```csharp
// App.razor - keep the final AcceptsInteractiveRouting line verbatim
// (scripts/page_map.py regexes it to resolve the fallback mode).
if (HttpContext.GetEndpoint()?.Metadata.GetMetadata<ServerPinnedAttribute>() is not null)
{
    return InteractiveServer;
}

return HttpContext.AcceptsInteractiveRouting() ? InteractiveAuto : null;
```

```csharp
// Mark the page itself - and keep server-pinned pages in the SERVER
// project (src/Blazor): they never need the WASM bundle. Analyzer
// RBM003 rejects a [ServerPinned] page in the client assembly at build.
@attribute [ServerPinned]
```

- There is deliberately no path-prefix fallback: a forgotten `[ServerPinned]`
  on a page that injects a server-only service fails
  `tests/Blazor.Tests/Architecture/ServerOnlyLeakTests` - a real
  guardrail instead of a silent URL convention. A `[ServerPinned]` page in
  the wrong assembly, or combined with `[ExcludeFromInteractiveRouting]`,
  fails the analyzer (`RBM001`/`RBM003`) at build.
- **Route discovery is wired, don't re-derive it:** a `[ServerPinned]` page
  in `src/Blazor/Features/` is served by the server's endpoint routing, and the
  shared `Routes.razor` (client assembly) matches its route through
  `AdditionalAssemblies = Assembly.Load("Blazor")` guarded to non-browser —
  without that guard the page 404s during prerender even though the endpoint
  exists. The WASM browser never loads the server assembly; enhanced
  navigation covers that direction with a server round trip (verified live:
  direct `/admin/leads` → 200 Server·prerender; WASM-phase click on Admin →
  full dashboard, no `forceLoad`).
- `page_map.py` decodes the `[ServerPinned]` attribute plus the older inline
  `StartsWithSegments(...)` and policy-class call forms;
  on any conditional logic it cannot decode it warns rather than silently
  mislabeling routes.
- Do **NOT** put `[ExcludeFromInteractiveRouting]` on pinned interactive
  pages: the interactive Router excludes such pages from matching, so the
  circuit boots into the 404 UI even though prerendering served the page
  (verified empirically). The attribute is only for static-SSR exception
  pages, whose boundary never runs a circuit.
- Server-only services (DB contexts, internal APIs, secrets) can be injected
  directly — the payoff of InteractiveServer. Keep the *contract* (interface
  - models) in `Blazor.Shared`, the *implementation and registration*
  server-only in `Program.cs`. A real backoffice also needs authentication
  (this repo has no auth scaffold yet).
- Never leave backoffice pages on Auto: Auto upgrades to WebAssembly, where
  server-only services are unresolvable — pages break after the bundle loads.
- Cross-render-mode links stay plain anchors: enhanced navigation
  handles every mode crossing once interactive pages carry no
  `[ExcludeFromInteractiveRouting]` (verified for all six crossings — see
  the reference's "Cross-render-mode navigation" matrix). The formerly
  unverified case — a WASM-upgraded Auto session navigating into a pinned
  section — was verified in a live browser after the pinned pages moved to
  the server assembly: the click performed a server round trip and rendered
  the dashboard, so `forceLoad: true` is not needed.
- Verify: the section URL serves `"type":"server"` markers **and survives
  circuit boot** (h1/KPIs still present after several seconds — a boot-time
  404 means the attribute crept back in); `src/Blazor/Features/Admin/LeadsDashboard.razor`
  is the reference implementation.

## Workflow: scaffold the implementation

Run this after the mode + prerender decision is made. Order matters:
layout → page → components → DI → optional state handoff → validate.

1. **Layout first** (chrome decisions are mode-aware):
   - Marketing/content (static exception): bare layout (`MarketingLayout`
     pattern) — app-chrome buttons are dead controls without a circuit.
   - Backoffice/staff: `AdminLayout` pattern (static nav, mode badge).
   - Full-screen blueprint/demo: bare layout that KEEPS the Blueprint
     providers (`BbToastProvider`, `BbDialogProvider`, `BbPortalHost`) —
     tooltips/dialogs/toasts break silently without a provider on the page.
   - Default app pages: `MainLayout` (providers included).
2. **Page**:
   - Add route(s) and the slot's mechanism: static exception →
     `@attribute [ExcludeFromInteractiveRouting]` + bare layout; pinned
     section → `@attribute [ServerPinned]` on a page placed in
     `src/Blazor/Features/` (no `App.razor` edit — endpoint metadata carries
     it; `Routes.razor` discovers the route); global default → nothing;
     per-page app → `@rendermode`.
   - Public or static pages: `<PageTitle>` + `<HeadContent>` (description,
     canonical, OG/Twitter) so the initial HTML carries the metadata.
3. **Components**: write them phase-agnostic — guard JS interop and
   environment reads with `RendererInfo.IsInteractive`; parameters that
   cross a render-mode boundary must be serializable (no `RenderFragment`).
4. **DI by mode**:
   - InteractiveServer (pinned section or global): contract + models in
     `Blazor.Shared`, implementation + registration server-only in
     `Program.cs` (the `ILeadStore` split).
   - Auto/WASM: register every consumed service in BOTH `Program.cs`
     files — browser DI takes over after the upgrade.
   - Static SSR: no services in the page itself; handle form POSTs
     server-side (antiforgery token + browser-tested).
5. **PersistentComponentState (optional, only when prerender is ON and
   init fetches state the interactive phase would re-fetch)**: capture
   during prerender, restore instead of refetching — pattern in the
   reference. `[PersistentState]` is the declarative alternative.
6. Validate (see Validate section) — for a new mode slot also confirm the
   boundary markers (`"type":"server"`, none on static, `prerenderId`)
   and that the page survives circuit boot.

## Workflow: prerendering (per mode) and toggles

Prerendering is a *first static server render of an interactive
component* to improve first paint, replaced or enhanced once interactivity
attaches. It is NOT the same as static SSR, which is server-rendered on
every request and never becomes interactive.

| Mode | Prerender support | Default | What the user sees |
|---|---|---|---|
| Static SSR | n/a (the page IS the server render) | — | server HTML every request; never interactive |
| InteractiveServer | yes | ON | HTML instantly; interactive once the circuit connects |
| InteractiveWebAssembly | yes | ON | HTML instantly; interactive after the WASM bundle boots |
| InteractiveAuto | yes | ON | HTML instantly; server-interactive on first visit, WASM afterwards |

Toggles:

- **Global off** (every occurrence of a mode): `.AddInteractiveServerRenderMode(prerender: false)` and/or
  `.AddInteractiveWebAssemblyRenderMode(prerender: false)` in
  `src/Blazor/Program.cs`.
- **Per occurrence**: pass an instance —
  `<MyComponent @rendermode="new InteractiveServerRenderMode(prerender: false)" />`.
  The page-level `@rendermode` directive accepts `@(new ...)` or a static
  field (custom shorthand, see reference).

Rules of thumb:

- Prerendering is **not a free lunch**: it splits one lifecycle into two
  phases, and the second phase starts where *time, DI, and environment*
  have changed (server → circuit/browser). State recomputed across that
  boundary can flicker or disagree with the prerendered HTML, and side
  effects (timers, paid API calls, mutations) run twice.
- Make initialization idempotent and deterministic, gate environment-
  sensitive logic with `RendererInfo.IsInteractive`, or hand state across
  the boundary explicitly: `PersistentComponentState`
  (`PersistAsJson`/`TryTakeFromJson`, `RegisterOnPersisting`) or the
  `[PersistentState]` attribute (all verified on .NET 10).
- Disabling prerender under Auto/WebAssembly delays first paint until the
  bundle loads — noticeably slower perceived performance for public pages.
  The trade is real both ways: no prerender = one lifecycle but late paint.
- **Keep ON or turn OFF?** The default tilt to ON rests on asymmetric
  costs: ON's risks are contingent and fixable per component (mitigations
  above), while OFF's cost is universal and unrecoverable (blank first
  paint for every visitor, no crawlable HTML). Keep ON when init is cheap
  and deterministic, when first paint or SEO matters, or when
  `PersistentComponentState` makes a fetch-once flow worthwhile. Turn OFF
  per occurrence when init must run exactly once (mutations, paid API
  calls, emails), when state can never agree across phases and guarding
  costs more than the brief blank, or when init is expensive compute that
  phase 2 discards anyway — e.g. high-traffic internal tools where paint
  latency and SEO are irrelevant.
- JS interop in `OnInitialized*` breaks while prerendering (no browser
  yet) — guard it, or disable prerender for that occurrence.

## Validate

Enforcement is **compile-time and test-time**. The Roslyn analyzer and the
architecture tests are the gate; the two Python scripts are illustration
tools and never block a change.

1. `task build` — the render-mode **Roslyn analyzer**
   (`src/Blazor.Analyzers`) runs here. It fails the build on the placement
   invariants that used to be runtime-only: `[ServerPinned]` outside the
   server assembly, `[ServerPinned]` + `[ExcludeFromInteractiveRouting]` on
   one page, either attribute on a non-routable type, and a bare routable
   page in the server assembly (which 404s on WASM-phase navigation). Fix
   any `RBM00x` it reports. If it reports "up to date" right after adding a
   `.razor` file, force with `task build -f`.
2. `task test` — the architecture tests in
   `tests/Blazor.Tests/Architecture/`. The analyzer sees the *static* shape;
   the tests cover what only exists after a build: `[ServerOnly]` service
   leaks into InteractiveAuto pages (DI throws on the WASM second visit),
   and whether `Routes.razor`'s hard-coded `Assembly.Load("Blazor")` still
   resolves to an assembly that actually holds the pinned pages.
3. `task lint` — format check.
4. **Illustrate** (optional, never gating): `.../scripts/page_map.py` for a
   Mermaid map of every route's effective mode, `--tree` for the ASCII
   form, `--flow` for curated journeys. `check_render_modes.py` prints a
   wiring cross-check for reading, not a pass/fail gate.
5. For behavior changes, `task run` and smoke-test one page per affected
   mode (interactive click + static render). Test form POSTs **from a real
   browser session**: antiforgery requires the cookie+token pair, and
   scripted (curl/IWR) POSTs returned 400 even with both present.

## Error catalog and tables

Read [references/render-mode-reference.md](references/render-mode-reference.md)
for: the mode-to-wiring table with exact cleanup calls, the custom-shorthand
prerender pattern, and the runtime error catalog (mode-not-supported,
serialization failures, dead event handlers, missing WASM DI services).
