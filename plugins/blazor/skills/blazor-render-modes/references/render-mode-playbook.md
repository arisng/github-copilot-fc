# Render mode decision playbook

Deep reference for recommendations. SKILL.md holds the fast path (hard
rules + compact matrix); use this file when a prompt is ambiguous, contested,
or needs a defensible multi-factor analysis.

## Contents

1. [Factor catalog](#factor-catalog)
2. [Tie-break rules](#tie-break-rules)
3. [Recommendation output template](#recommendation-output-template)
4. [Worked examples](#worked-examples)

## Factor catalog

Extract these from the prompt before recommending. Name the factors that
decided the call — an unexplained mode name is not a recommendation.

### Business use case

| Use case | Leads to | Why |
|---|---|---|
| Landing / marketing / lead-gen | Static SSR | SEO, shareable URL, zero interactivity cost |
| Blog, docs, FAQ, status pages | Static SSR | crawlable, cheap at any traffic |
| E-commerce browse (catalog) | Static SSR (or Auto) | SEO for product pages; cart/search need interactivity |
| Checkout / payments | InteractiveServer or Auto | session state, fraud checks, server-side payment secrets |
| Public SaaS app UI | InteractiveAuto | fast first paint (prerender) + client interactivity |
| Backoffice / LOB CRUD | InteractiveServer | server-only DB/services, no WASM upgrade trap |
| Realtime monitoring / NOC | InteractiveServer | SignalR push, always-online users |
| Rich editor / planner / configurator | InteractiveWebAssembly or Auto | heavy client state, instant local response |
| Offline field app | InteractiveWebAssembly | no circuit available without connectivity |
| Kiosk / demo / signage | Auto or static | demo interactivity without server affinity |

### User profile

| Users | Leads to | Notes |
|---|---|---|
| Anonymous public visitors | Static SSR for content; Auto for app areas | SEO + bundle economics matter |
| Logged-in customers | Auto (or Server if data is server-only) | watch the WASM DI trap on server-only services |
| Internal staff, always online | InteractiveServer | intranet proximity, no bundle download |
| Field workers, intermittent network | InteractiveWebAssembly | offline capability is the deciding factor |
| Kiosk / signage | Auto or static | long-lived sessions, no auth pressure |

### Interactivity requirements

| Level | Examples | Leads to |
|---|---|---|
| None (read-only) | content, pricing, docs | Static SSR |
| Forms-only | sign-up, contact, simple CRUD | Static SSR (plain forms) or Server (complex validation) |
| Moderate | filters, tabs, dialogs, grids | Auto (public) or Server (staff) |
| Rich client state | editors, drag-drop, canvas, live preview | WASM or Auto |
| Realtime collaboration | cursors, shared boards, tickers | Server (circuit) — WASM still needs the server |

### Data and services locality

| Situation | Leads to | Trap |
|---|---|---|
| Public/CDN data, no server services | WASM or Auto | none |
| Server-only DB, secrets, internal APIs | InteractiveServer | Auto: works on prerender, **breaks after WASM upgrade** |
| Mix: public data + a few server endpoints | Auto + API layer | or pin server-heavy sections |
| Client-heavy datasets (large local models/lists) | WASM | server round-trips kill the UX |

### Connectivity and environment

| Condition | Leads to |
|---|---|
| Always online (office, intranet) | Server |
| Intermittent / offline required | WASM |
| Public internet, variable quality | Auto (prerender gives usable HTML fast) |
| High-latency mobile networks | Auto or WASM (client interaction has no round-trip) |

### Scale, cost and ops

| Concern | Leans | Note |
|---|---|---|
| Huge read-heavy public traffic | Static SSR | no circuit memory per visitor |
| Per-user server memory budget tight | WASM or static | circuits hold state per connection |
| One simple server, no API team | Server | WASM needs an API layer for server data |
| CDN/static hosting preferred | Static SSR or WASM | Server needs a persistent connection |
| First-paint speed | Static SSR > Auto > Server > WASM | prerender beats bundle download |

### SEO and discovery

- Needs crawlable indexable content → Static SSR (or Auto at minimum:
  prerendered HTML). Interactive-only pages rank worse and break shared
  links' previews.
- Share-URL previews (OG tags) must exist in the initial HTML → static
  prerender of the page (works for all modes, but the static exception
  is the strongest guarantee).

## Tie-break rules

When factors point different directions:

1. **Hard rules win** (SKILL.md step 1) — SEO→static, staff/LOB→Server,
   offline→WASM, public interactive→Auto.
2. **No ✗ allowed** — eliminate modes a hard factor forbids (server-only
   data forbids WASM-for-primary; offline forbids Server).
3. **Pick the mode with the most decisive ●●●** among survivors; if still
   tied, prefer in this repo's order: Auto (public) > Server (staff) >
   WASM (only when client-state/offline justifies) > static (when truly
   no interactivity).
4. **Prefer the least architecture change**: global default → pinned
   section → whole-app switch (in increasing invasiveness).
5. **Say what would change the answer** ("if invoices must render offline,
   switch to WASM with a sync layer") — recommendations are for the stated
   factors.

## Recommendation output template

```text
Recommendation: <mode> (<confidence: clear/likely/contested>)

Why (factors that decided it):
- <factor>: <prompt evidence> → <mode influence>
- ...

Architecture slot in this repo: <global default | static exception |
pinned section | per-page | whole-app switch> — <one line on the mechanism>

Watch-outs: <1-2 entries from the error catalog, e.g. WASM DI trap,
attribute-on-interactive-page boot-404, server-pinned page 404
(Routes AdditionalAssemblies guard)>
```

## Worked examples

### A. "Landing page for a product launch — SEO and email capture"

- SEO critical, shareable URL, email form = forms-only interactivity →
  hard rule: **Static SSR**. No factor argues against it (no realtime,
  no server-only data beyond the form POST).
- Slot: static exception (`[ExcludeFromInteractiveRouting]` +
  `PageRenderMode` null branch — the only page in the app with the
  attribute). Reference implementation: `Features/Landing/Index.razor`.
- Watch-outs: give it a bare `@layout` (app chrome buttons are dead in
  static SSR); test the form POST from a real browser (antiforgery
  cookie+token).

### B. "Customer service portal: agents log in, see tickets from our DB, update status"

- User profile: internal staff, always online. Data: server-only DB.
  Interactivity: moderate CRUD + search. SEO: none (auth-gated).
- Hard rules: staff + server-only data → **InteractiveServer**. Auto is
  disqualified by the WASM upgrade trap (tickets query would break after
  the bundle loads); WASM offline capability is irrelevant for desk agents.
- Slot: pinned section — `@attribute [ServerPinned]` on the portal pages,
  placed in the server project (`src/Blazor/Features/`); `App.razor` reads it
  from endpoint metadata. Do NOT add `[ExcludeFromInteractiveRouting]`
  (interactive Router would boot the circuit into 404). Cross-boundary
  links from public pages: plain anchors (enhanced nav verified, including
  WASM-phase visits to server-assembly routes — no `forceLoad` needed).
- Watch-outs: authentication is not scaffolded in this repo yet — real
  portal work starts there. Keep the ticket-store contract in
  `Blazor.Shared`, implementation + registration server-only.

### C. "Public product configurator: drag parts, live preview, shareable URLs"

- Interactivity: rich client state (drag-drop, live preview). Users:
  anonymous public. SEO/share: shareable config URLs want indexable HTML.
- Factors conflict: rich client state → WASM/Auto; shareable+public →
  prerender (static/Auto). Offline not required → WASM's main advantage
  (offline) unused.
- Recommendation: **InteractiveAuto** (clear). Prerender gives crawlable
  HTML for shared URLs; WASM phase gives instant client interaction;
  Server circuit carries the first visit. If the config needs
  server-side pricing/quote secrets, keep those calls API-backed (client
  must not hold secrets).
- Slot: global default (whole app on Auto) or a pinned section if the
  rest of the site is static.

### D. "Field inspection app: technicians fill checklists offline in warehouses"

- Connectivity: intermittent/offline is decisive. Users: field workers.
  Data: captured locally, synced later.
- Hard rule: offline → **InteractiveWebAssembly** (Server impossible
  without a circuit; Auto would degrade to nothing useful offline after
  first visit's bundle... Auto needs one online visit to fetch the bundle,
  then works offline — Auto is acceptable if one-time online bootstrap is
  guaranteed; otherwise pure WASM/PWA).
- Recommendation: **InteractiveWebAssembly** (clear) — or Auto if the
  bootstrap-online assumption holds and you want prerendered first paint.
- Slot: whole-app switch (an offline app should not be the default for
  this marketing site — it's a separate deployment) or a pinned section
  if hosted together.

### E. "Internal NOC wall dashboard: live metrics, always on, big screen"

- Users: internal staff, always online. Interactivity: realtime push.
  SEO: none. Ops: single server acceptable.
- Recommendation: **InteractiveServer** (clear) — SignalR push, no bundle
  download, server-side metric queries. (A static page with JS polling
  is the cheaper alternative if "live" only means 30s refresh — mention
  it, but interactivity + server data still favor Server.)
- Slot: pinned section (`@attribute [ServerPinned]` on pages in the server
  project) or whole-app switch if the whole deployment is internal.

### F. Tie-break demo: "Account area: profile forms + invoice history from our DB, wrapped in a public marketing site"

- Factors: authenticated forms (Server or Auto), invoices from
  server-only DB (Server; Auto has the upgrade trap), marketing site
  around it (static/Auto), no offline need.
- Eliminations: WASM (server data), static (forms/interactivity).
  Tie between Server and Auto → tie-break rule 1 (server-only data is a
  hard rule) → **InteractiveServer pinned section** for `/account`,
  static exception for marketing pages, Auto left as the global default
  for everything else.
- Alternative worth stating: if the org prefers one global mode, Auto +
  an invoice API the client can call also works — but that is an
  architecture change (API layer), so Server-pinning is the lower-cost
  recommendation.
- The answer names these trade-offs instead of pretending they don't
  exist.
