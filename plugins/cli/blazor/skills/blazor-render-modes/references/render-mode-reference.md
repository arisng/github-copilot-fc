# Render mode reference

Support file for [SKILL.md](../SKILL.md). Verified against the .NET 10
Blazor render-modes documentation.

## Contents

1. [Mode comparison](#mode-comparison)
2. [Real-life use cases](#real-life-use-cases)
3. [Per-page directives under a global mode](#per-page-directives-under-a-global-mode)
4. [Program.cs wiring table](#programcs-wiring-table)
5. [Mode-reduction cleanup](#mode-reduction-cleanup)
6. [Custom shorthand render modes](#custom-shorthand-render-modes)
7. [Persistent prerender state handoff](#persistent-prerender-state-handoff)
8. [Cross-render-mode navigation](#cross-render-mode-navigation)
9. [Static SSR pages in an interactive app](#static-ssr-pages-in-an-interactive-app)
10. [Page map and user-flow tooling](#page-map-and-user-flow-tooling)
11. [Runtime error catalog](#runtime-error-catalog)

## Mode comparison

| Mode | Renders | Interactive | Prerender (default) | Needs server pair | Needs WASM pair |
|---|---|---|---|---|---|
| Static SSR | Server | No | n/a — the page IS the server render | No | No |
| InteractiveServer | Server (SignalR circuit) | Yes | ON (HTML first, circuit attaches over it) | Yes | No |
| InteractiveWebAssembly | Browser (after bundle download) | Yes | ON (HTML first, browser render takes over) | No | Yes |
| InteractiveAuto | Server, then browser | Yes | ON (HTML first, server circuit, then WASM on later visits) | Yes | Yes |

Prerendering is a first static server render of an *interactive*
component to improve first paint; static SSR is permanent server rendering
that never becomes interactive. With prerendering on, lifecycle methods run
on the server and again when interactivity attaches (circuit or browser) —
and the prerendered payload carries `prerenderId` plus
`Blazor-*-Component-State` markers (verified live in this repo's responses).
Control it globally via the `AddInteractive*RenderMode(prerender: false)`
mapping flags or per occurrence via render-mode instances — see SKILL.md
"Prerendering (per mode) and toggles".

## Real-life use cases

Baseline for choosing a mode per page/feature/component. "In this app"
anchors map to the Blueprint showcase that ships in `Blazor.Client`.

### Static SSR

| Feature/page type | Why static |
|---|---|
| Landing/marketing, pricing, docs, blog, FAQ | SEO, shareable URLs, zero circuit cost |
| Legal/terms/privacy, about, contact info | rarely changes, no interactivity |
| Status/health pages, read-only catalogs at high traffic | scales with plain HTTP; resilient (works without JS) |
| Form endpoints (POST/redirect), search via query strings | request/response fits middleware auth and rate limiting |

In this app: any future marketing or docs page; a read-only public catalog.
Interactive-only Blueprint features (dialogs, toasts, event handlers) must
not be used on these pages.

### InteractiveServer

| Feature/page type | Why server |
|---|---|
| Admin/ops dashboards on live server data | SignalR push; no WASM download; DB access without an API layer |
| Intranet/LOB CRUD tools | users always online near the server; simplest operations |
| Pages needing server-only secrets or services | data never leaves the server |
| Internal tools where first-load speed matters | no browser bundle to download |

In this app: an admin analytics page over server-side data; back-office tools.
Cost: every connected user holds a circuit in server memory.

### InteractiveWebAssembly

| Feature/page type | Why WASM |
|---|---|
| Rich editors (Quill/BbRichTextEditor), command palettes | instant local response, rich client state |
| Drag-drop planners/kanban, canvas/design tools | heavy DOM interaction without round trips |
| Offline/low-connectivity (field apps, PWAs) | runs in the browser without a circuit |
| Client-heavy validation/autocomplete on large datasets | offloads compute from the server |

In this app: the Editors and CommandPalette showcase pages fit this profile.
Cost: WASM bundle download on the first visit; server-only services must also
be registered in the client `Program.cs`.

### InteractiveAuto

| Feature/page type | Why Auto |
|---|---|
| Public SaaS-style apps mixing marketing and app | server prerender for fast first paint, WASM on repeat visits |
| Apps migrating from server to client interactivity | no hard server affinity while both wirings stay available |
| General-purpose interactive apps (this repo's default) | best first-load UX with eventual client-side interactivity |

Cost: ships both server circuits and the WASM payload; lifecycle code runs on
the server (prerender) and again in the browser — keep `OnInitialized*` side
effects idempotent.

### Quick rules

- Public and SEO-sensitive → static SSR. Public and interactive → Auto
  (repo default).
- Internal and data-close → Server. Browser-heavy or offline-capable → WASM.
- Never assign a different interactive mode per page under a global mode;
  use static-SSR exceptions only, or move the app to per-page interactivity.

## Per-page directives under a global mode

Verified empirically on this repo (.NET 10.0.12, SDK 10.0.401): with a
global `@rendermode` on `<Routes>`, a page-level `@rendermode` directive is
**inert**. Test evidence: a page with
`@rendermode @(new InteractiveServerRenderMode(prerender: false))` rendered
inside the global `Auto` boundary (`"type":"auto"` marker, no
`"type":"server"` marker, content prerendered despite `prerender: false`).
Routable pages inherit the Router's render mode.

Consequences:

- Under a global mode, per-page deviations are the
  [static SSR exception pattern](#static-ssr-pages-in-an-interactive-app)
  or **page-level pinning**: `@attribute [ServerPinned]` on a page placed in
  the server project (this repo's mechanism — `App.razor` reads it from
  endpoint metadata; inline `HttpContext.Request.Path` branching in
  `PageRenderMode` is the generic alternative form). Pinned interactive pages
  must NOT carry
  `[ExcludeFromInteractiveRouting]` — the interactive Router skips excluded
  pages, so the circuit boots into the 404 UI (verified empirically:
  prerender served the page, then the connected Router replaced it with
  NotFound). The attribute belongs only to static-SSR exceptions.
  Cross-boundary links need no special handling once it is gone (see
  [Cross-render-mode navigation](#cross-render-mode-navigation)).
- Per-page directives only take effect in per-page interactivity apps (no
  `@rendermode` on `Routes`).
- Instance-form `@rendermode` on child components still creates a boundary,
  but a different mode than the parent's is a runtime error — so under a
  global mode children effectively inherit the global mode too.

## Program.cs wiring table

Server file: `src/Blazor/Program.cs`.

| Target mode | Service registration (builder) | Endpoint mapping (app) |
|---|---|---|
| InteractiveServer | `.AddInteractiveServerComponents()` | `.AddInteractiveServerRenderMode()` |
| InteractiveWebAssembly | `.AddInteractiveWebAssemblyComponents()` | `.AddInteractiveWebAssemblyRenderMode()` |
| InteractiveAuto | both of the above | both of the above |
| Static SSR | none | none |

Both halves of a pair are required: services without mapping (or the reverse)
fail at runtime. `AddAdditionalAssemblies(typeof(Blazor.Client._Imports).Assembly)`
stays whenever the server references `Blazor.Client` — it is how the router
finds the pages.

## Mode-reduction cleanup

When a mode stops being used (neither global nor any page/component
references it), remove in this order:

1. `.AddInteractiveWebAssemblyRenderMode(...)` from the
   `MapRazorComponents<App>()` chain.
2. `.AddInteractiveWebAssemblyComponents()` from the service registration.
3. Optional: the `Microsoft.AspNetCore.Components.WebAssembly.Server` package
   reference (only needed for WASM/Auto server support).
4. When moving to static SSR only: the `@using static ...RenderMode` line in
   `App.razor` becomes unused.

**Do NOT remove** the `ProjectReference` to `Blazor.Client` or
`AddAdditionalAssemblies(...)` while any routable page lives in the client
project — the server compiles those pages for server rendering too. Removing
the client project is a separate structural task, not mode cleanup.

## Custom shorthand render modes

The page-level `@rendermode` directive rejects `new ...` instances directly
(RZ1041: "expects an identifier or explicit razor expression") but accepts
the explicit razor expression form — both compile-verified on .NET 10:

```razor
@rendermode @(new InteractiveServerRenderMode(prerender: false))
```

For a reusable, readable shorthand, define static fields instead:

```csharp
// e.g. src/Blazor.Client/RenderModes.cs
using Microsoft.AspNetCore.Components;
using Microsoft.AspNetCore.Components.Web;

public static class RenderModes
{
    public static readonly IComponentRenderMode AutoNoPrerender =
        new InteractiveAutoRenderMode(prerender: false);
    public static readonly IComponentRenderMode ServerNoPrerender =
        new InteractiveServerRenderMode(prerender: false);
    public static readonly IComponentRenderMode WasmNoPrerender =
        new InteractiveWebAssemblyRenderMode(prerender: false);
}
```

(`IComponentRenderMode` lives in `Microsoft.AspNetCore.Components` — the
type is `IComponentRenderMode`; there is no `IRenderMode`.) Use on a page:
`@rendermode RenderModes.ServerNoPrerender`. Use on an instance:
`<Child @rendermode="RenderModes.ServerNoPrerender" />`.

Remember: page-level directives are inert while a global mode sits on
`<Routes>` — see [Per-page directives under a global mode](#per-page-directives-under-a-global-mode).

## Persistent prerender state handoff

When prerendering is ON and the component's init fetches data that the
interactive phase would otherwise fetch again, capture the state during
prerender and restore it instead of refetching. API surface verified on
.NET 10 (`PersistentComponentState`: `RegisterOnPersisting`,
`PersistAsJson`, `TryTakeFromJson`; `PersistingComponentStateSubscription`).

```razor
@implements IDisposable
@inject PersistentComponentState PersistentState
@inject ILeadStore LeadStore

@code {
    private List<Lead>? _leads;
    private PersistingComponentStateSubscription _subscription;

    protected override void OnInitialized()
    {
        _subscription = PersistentState.RegisterOnPersisting(PersistState);

        if (!PersistentState.TryTakeFromJson<List<Lead>>("leads", out var restored))
        {
            _leads = LeadStore.GetLeads();   // would run twice without the handoff
        }
        else
        {
            _leads = restored;               // interactive phase reuses prerender data
        }
    }

    private Task PersistState()
    {
        PersistentState.PersistAsJson("leads", _leads);
        return Task.CompletedTask;
    }

    public void Dispose() => _subscription.Dispose();
}
```

Rules: keys must be unique per component instance usage; persisted values
must be JSON-serializable; the payload rides the prerender response (the
`Blazor-*-Component-State` markers), so keep it small — a giant graph bloats
every prerendered HTML response. The `[PersistentState]` attribute on a
field/property is the declarative alternative when you don't need the
explicit restore branch. Works for server-circuit and WASM/Auto
transitions alike.

## Cross-render-mode navigation

All six in-app crossings were tested end-to-end in this repo (synthetic
anchor clicks through enhanced navigation) after removing the
`[ExcludeFromInteractiveRouting]` attribute from the interactive admin
pages:

| From \ to | Static (`/landing`) | Auto (public) | Server-pinned (`/admin`) |
|---|---|---|---|
| Static | — | ✓ | ✓ |
| Auto (public) | ✓ (full reload, by design) | ✓ | ✓ |
| Server-pinned | ✓ (full reload into static; 0 boundary markers) | ✓ | ✓ |

Same-mode crossings (Auto→Auto, Server→Server) were verified separately
and behave as standard enhanced navigation.

- The broken transitions observed earlier were caused by the attribute on
  interactively-rendered pages, not by mode changes themselves.
- A static-SSR target intentionally forces a full-page reload — that is
  the attribute's documented purpose, and it works.
- The previously unverified case — a **WASM-upgraded Auto session**
  navigating into a Server-pinned section — is now verified in a live
  browser (2026-10-26), including after the pinned pages moved to the
  server assembly where the WASM router cannot see their routes: enhanced
  navigation performed a server round trip and rendered the target.
  Plain anchors are correct; `forceLoad: true` is not required.

## Static SSR pages in an interactive app

For pages that must run in a plain request/response cycle (cookie access,
middleware-driven authorization) while the rest of the app stays interactive:

1. On the page: `@attribute [ExcludeFromInteractiveRouting]`
   (`Microsoft.AspNetCore.Components`).
2. In `src/Blazor/App.razor`, replace the fixed modes with a computed one.
   Because this repo's server project has no `_Imports.razor`, add
   `@using Microsoft.AspNetCore.Components.Routing` at the top of `App.razor`
   (for `AcceptsInteractiveRouting`); the pattern fails to compile without it
   (CS1061):

```razor
<!DOCTYPE html>
<html>
<head>
    ...
    <HeadOutlet @rendermode="@PageRenderMode" />
</head>
<body>
    <Routes @rendermode="@PageRenderMode" />
    ...
</body>
</html>

@code {
    [CascadingParameter]
    private HttpContext HttpContext { get; set; } = default!;

    private IComponentRenderMode? PageRenderMode
        => HttpContext.AcceptsInteractiveRouting() ? InteractiveAuto : null;
}
```

`HttpContext` cascades only during prerender; that is when `PageRenderMode`
is evaluated, so this works. Navigating to an excluded page forces a full-page
reload, re-rendering `App` statically for that request. Do not force static
SSR on pages that work interactively — it is less responsive.

Runtime-verified on this repo: the excluded page served static HTML with zero
Blazor boundary markers while normal pages kept their interactive `Auto`
boundary.

Layout gotcha: static pages still inherit `RouteView`'s `DefaultLayout` —
the app's `MainLayout` chrome (theme switcher, menus) renders with dead
interactive controls. Give marketing pages a bare layout:

```razor
@layout MarketingLayout   @* Layout/MarketingLayout.razor: @inherits LayoutComponentBase + @Body *@
```

Form POSTs work in pure SSR (`EditForm` + `FormName` +
`[SupplyParameterFromForm]` + `OnValidSubmit`, antiforgery token auto-emitted
once), but verify them from a real browser — scripted POSTs returned 400
even when the cookie and token were both present.

## Page map and user-flow tooling

`scripts/page_map.py` inventories every `@page` route and renders the
curated page/purpose map; `page-map.json` (skill folder) supplies the
purposes, audiences, and user journeys.

| Command | Output |
|---|---|
| `page_map.py --tree` | ASCII page tree: route, effective mode, how it was determined, prerender, purpose, audience |
| `page_map.py --flow [id ...]` | Mermaid flowchart(s) for curated journeys; edges crossing render modes are labeled `cross-mode` |
| `page_map.py --init` | Scaffold a manifest skeleton from discovered routes (refuses to overwrite; `--force` replaces) |
| `--tree`, `--flow` gaps | Prints `[note]` for drift (unmapped routes, stale manifest entries, unknown journey steps) and still exits 0 — illustration only; enforcement is the analyzer + `task test` |

Effective-mode resolution order (mirrors this repo's `App.razor`):

1. `[ExcludeFromInteractiveRouting]` on the page → Static SSR.
2. Dynamic `PageRenderMode`: the `[ServerPinned]` attribute on the matched
   page (endpoint metadata — this repo's form; pinned pages resolve via
   their `@attribute`). The parser also decodes inline
   `StartsWithSegments(...)` and policy-class section-pin forms. Falls
   through to the `AcceptsInteractiveRouting() ? Mode : null` fallback.
   Undecodable conditional logic raises a warning instead of a silent
   wrong label.
3. Global fixed mode on `<Routes>`; a page-level `@rendermode` under a
   global mode is reported as inert.
4. Per-page app (no global mode): the page's own directive.

Manifest schema (`page-map.json`):

```json
{
  "sections": { "/showcase": { "purpose": "...", "audience": "..." } },
  "pages": { "/landing": { "purpose": "...", "audience": "..." } },
  "journeys": [
    { "id": "visitor", "title": "...", "steps": ["/landing", "/showcase"] }
  ]
}
```

Page entries override section prefixes (longest prefix wins); showcase
pages inherit the `/showcase` section entry unless overridden. Drift
warnings cover: routes with no purpose mapping, manifest entries whose
route no longer exists, and journey steps pointing at unknown routes.
Purposes double as the playbook's business-use-case factor, so keep them
current when pages are added or renamed.

## Runtime error catalog

| Symptom | Cause | Fix |
|---|---|---|
| `...render mode '...WebAssemblyRenderMode' is not supported by Interactive Server rendering` | Child component declares a different interactive mode than its parent | Remove the child's `@rendermode`; children inherit the parent mode |
| `Cannot pass the parameter 'ChildContent' ... parameter is of the delegate type 'RenderFragment' ... cannot be serialized` | Interactive `@rendermode` on a component receiving non-serializable parameters | Wrap the child content in a plain wrapper component; put `@rendermode` on the wrapper |
| Runtime error: render mode not enabled / blank interactivity | Mode used in markup but its `Program.cs` pair is missing or only half-present | Add both halves per the wiring table |
| Buttons do nothing, no JS interop, forms need full reload | Page renders static SSR (no mode assigned, or `PageRenderMode` resolved to `null`) | Assign the intended mode; check `ExcludeFromInteractiveRouting` and `AcceptsInteractiveRouting` wiring |
| `InvalidOperationException` on JS interop in `OnInitializedAsync` | Prerendering disabled or component assumes browser during prerender | Guard with `RendererInfo.IsInteractive`; keep prerendering on for JS-dependent startup |
| `Unable to resolve service for type ...` in the browser | Service registered only in the server `Program.cs`; component runs on WASM | Register it in `src/Blazor.Client/Program.cs` too (Auto runs components in-browser after upgrade) |
| Head content/`<PageTitle>` stops updating after navigation | `HeadOutlet` render mode missing or differs from `Routes` | Mirror the exact same `@rendermode` on `HeadOutlet` |
| Page-level `@rendermode` appears to do nothing (prerender setting ignored, no boundary) | Global interactivity is active: routable pages inherit the Router's mode (empirically verified) | Use the `ExcludeFromInteractiveRouting` pattern for static pages; for mixed interactive modes, move to per-page interactivity first |
| `error CS0103: The name 'InteractiveServer' does not exist` | Bare short syntax without the static using | Add `@using static Microsoft.AspNetCore.Components.Web.RenderMode` or qualify as `RenderMode.InteractiveServer` |
| `error RZ1041: The 'rendermode' directive expects an identifier or explicit razor expression ("@()")` | `new ...` used directly in a page directive | Use `@(new InteractiveServerRenderMode(prerender: false))` or a static field |
| Lifecycle methods (`OnInitialized*`) run twice per page load | Prerendering (default): server prerender, then circuit or browser activation | Keep side effects idempotent or gate with `RendererInfo.IsInteractive` |
| Prerendered content flickers or disagrees with the interactive render | State recomputed across the phase boundary where time, DI, or environment have changed (server → circuit/browser) | Make init idempotent/deterministic, or hand state across explicitly with `PersistentComponentState` (`PersistAsJson`/`TryTakeFromJson`) or `[PersistentState]` |
| Page renders fine, then breaks a few seconds later (missing services in the browser) | Auto/WebAssembly page consumed a server-only service; the WASM phase has no such DI registration | Pin the section with `[ServerPinned]` (server project pages), or register the service in `Blazor.Client/Program.cs` too |
| Page prerenders fine (200 with full content) but boots to the 404 UI once the circuit connects | `[ExcludeFromInteractiveRouting]` on an interactively-rendered page: the interactive Router excludes it from matching | Remove the attribute from interactive pinned-section pages; it is only for static-SSR exception pages |
| In-app navigation to a page renders stale content or a transient 404 | The target page carried `[ExcludeFromInteractiveRouting]` while being interactively rendered | Remove the attribute from interactive pages; all six mode crossings are enhanced-nav-safe without it (see Cross-render-mode navigation) |
| `[ServerPinned]` page 404s during prerender (or the circuit boots to 404) although its endpoint exists | `Routes.razor`'s guarded `AdditionalAssemblies = Assembly.Load("Blazor")` was removed or the guard no longer runs outside the browser, so the Router cannot match server-assembly routes | Restore the non-browser guard in `src/Blazor.Client/Routes.razor`; verify with a direct GET (200 + content) and a browser click from an Auto page |

## Notes specific to this repo

- Global mode lives ONLY on `<Routes>` in `src/Blazor/App.razor`; pages under
  `Blazor.Client` inherit it.
- Server-pinned pages (`src/Blazor/Features/`) run under the same global mode
  via `App.razor`'s attribute branch; the shared `Routes.razor` matches their
  routes through its guarded `AdditionalAssemblies = Assembly.Load("Blazor")`
  (non-browser only) — removing that guard 404s them during prerender.
- All Blueprint pages are interactive-capable; any static-SSR exception page
  must not rely on Blueprint interactive components (dialogs, toasts,
  event handlers).
- `MainLayout.razor` ends with global providers (`BbToastProvider`,
  `BbDialogProvider`, `BbPortalHost`) — render-mode changes never remove them.
