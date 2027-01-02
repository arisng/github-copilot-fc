---
name: web-motion-architect
description: "Build high-craft animated web pages, story-decks, scrollytelling microsites, and motion prototypes as zero-build single-file HTML/CSS/JS or React, using motion tokens, four visual archetypes with reference templates, live-tuning jigs (?jig=1), and accessibility guardrails. USE FOR: animated landing pages, product recaps, keyboard/scroll/swipe slide decks, 3D spatial or cyber-bento showcases, motion-feel tuning, reduced-motion or keyboard-accessibility passes, and mobile gesture/touch interactions such as locked boards, paged lanes, shared-element card flights, drag-and-drop, bottom sheets, and tap-feedback polish. DO NOT USE FOR: static diagrams, architecture reports, or comparison tables with no motion (use visual-explainer); site design language or tokens (use postrboard-design); flows.json multi-screen prototypes (use prototype-user-flow); UX critique or design-system audits (use impeccable)."
metadata:
  version: 1.1.0
  author: arisng
  status: candidate
---

# Web Motion Architect

A standard coding-agent skill for designing and building **high-craft animated web pages, guided story-decks, and interactive demos** without relying on sluggish layout animations or generic AI styling.

---

## 1. Core Architectural Rules (Always Enforce)

1. **Single-Stage or Sectioned Viewport:** For story-decks and product recaps, lock the canvas to `100dvh` (`overflow: hidden`) and stack scenes with `position: absolute; inset: 0;`.
2. **Design Tokens in `:root`:** Declare all colors, font families, spacing, blur radii, and easing curves inside `:root` CSS custom properties so mood shifts and live tuning require zero DOM rewrites.
3. **Compositor-Friendly Animation Mandate:** Drive all motion with `transform`, `opacity`, and `clip-path`; color/background-color cross-fades on `:root` tokens are allowed, and static `filter: blur()` glows are fine. Never animate layout properties (`top`, `left`, `width`, `height`) or per-frame `filter: blur()`.
4. **Input Lock on Transitions:** When driving slides via wheel, touch swipe, or keyboard (`ArrowLeft`/`ArrowRight`), lock input (`isTransitioning = true`) for `400ms–700ms` so fast trackpad flicks cannot skip multiple scenes.
5. **Progression Discipline (`lofi → mifi → hifi`):**
   - **`lofi`:** Grayscale wireframe boxes, flow routing, placeholder text.
   - **`mifi`:** Lock typography, `:root` palette tokens, visual hierarchy, and realistic copy.
   - **`hifi`:** Freeze the approved CSS/DOM structure and layer on interactive JS state, canvas particles, text-scramble, or mouse parallax.
6. **Mobile Shell Before Motion:** On touch layouts lock the document to the visible viewport (`--vvw`/`--vvh` synced from `visualViewport`, `overflow: hidden`, `overscroll-behavior: none`) and move scrolling into internal containers (horizontal pager + per-lane vertical lists). Position sheets, backdrops, and toasts inside the locked shell instead of `position: fixed`.
7. **One Visible Clone & Moving Context:** Shared-element flights hide the destination placeholder with `visibility: hidden` (not inline `opacity`, which CSS entry animations override) until the clone lands, and the pager scroll travels in sync with the clone. An instant pager snap collapses source and destination rects onto the same screen coordinates on single-lane mobile layouts and reads as a teleport.

---

## 2. Motion Physics Tokens

Never use default CSS `ease` for hero choreography. Always include these `:root` curves:

```css
:root {
  --ease-fluent-out: cubic-bezier(0.16, 1, 0.3, 1);     /* Fast-start, soft-landing */
  --ease-shutter:    cubic-bezier(0.77, 0, 0.175, 1);  /* Crisp editorial curtain wipe */
  --ease-spring:     cubic-bezier(0.34, 1.56, 0.64, 1);/* Playful tactile overshoot */
  --ease-warp:       cubic-bezier(0.22, 1, 0.36, 1);   /* Spatial Z-axis deceleration */
  --dur-scene:       680ms;
  --stagger-step:    80ms;
}
```

**Recommended Stagger Sequence:**

1. Eyebrow / badge (`delay: 0ms`)
2. Headline inside `overflow: hidden` mask (`delay: 80ms`)
3. Supporting copy (`delay: 160ms`)
4. Hero visual / interactive card (`delay: 140ms–240ms`, subtle scale spring)

---

## 3. Four Visual Archetypes (Pick 1 Signature Effect per Page)

| Archetype | Palette & Fonts | Signature Motion | Best For |
| :--- | :--- | :--- | :--- |
| **Aurora Glass** | Dark base + shifting blurred radial blobs + `Inter` | Dynamic `:root` color cross-fade + masked baseline reveals | Product recaps, SaaS launches, keynote decks |
| **Editorial Brutalism** | Off-white paper (`#f3efe6`), 1px ink grid, `#ff3b1d` accent + `Instrument Serif` / `Space Grotesk` | Hard `clip-path: inset(...)` shutter wipes + outlined numerals | Annual reports, essays, lookbooks, bold campaigns |
| **3D Spatial Tunnel** | Deep radial void + `Inter` + monospace HUD | CSS `perspective` / `translateZ()` fly-through + starfield canvas + mouse tilt | Futuristic reveals, portfolios, interactive demos |
| **Cyber Bento OS** | Obsidian + neon lime (`#a3ff12`) + `JetBrains Mono` | Text-scramble decoding + CRT scanlines + left-rail module switcher | Dashboards, dev-tool showcases, telemetry decks |

---

## 4. Optional Live-Tuning Jig (`?jig=1`)

When iterating on motion *feel*, offer a lightweight collapsible tuning drawer activated via `?jig=1` (or a subtle floating gear button) exposing sliders for:

- `--dur-scene` (`200ms–1400ms`)
- `--stagger-step` (`0ms–200ms`)
- Background glow / scanline opacity
- Accent color picker

This lets the user dial in exact feel live in the browser before freezing the final tokens.

---

## 5. Accessibility & QA Pre-Flight Checklist

- [ ] **Reduced Motion:** Includes `@media (prefers-reduced-motion: reduce)` fallback swapping complex motion for short opacity fades.
- [ ] **Keyboard Navigation:** Supports `ArrowRight` / `ArrowDown` / `Space` (next) and `ArrowLeft` / `ArrowUp` (prev).
- [ ] **ARIA Live & Skip Link:** Primary stage uses `aria-live="polite"` with a visually hidden `"Skip to main content"` link.
- [ ] **Mobile Safe (`390px`):** Uses `100dvh` (not `100vh`) and responsive type clamping so headlines never clip on narrow screens.
- [ ] **Locked Shell & Pager:** Document does not scroll; only the pager and inner lists scroll (`overscroll-behavior: contain`). `scrollIntoView` is never called inside the shell (scroll the tab strip container itself). `scroll-snap` is disabled during JS scroll tweens, and `behavior: "instant"` is used wherever CSS `scroll-behavior: smooth` would hijack a jump.
- [ ] **Selection & Scroll Sync:** Programmatic paging locks scroll-derived active-tab sync until `scrollend` (plus a fallback timer) so intermediate scroll frames cannot bounce selection and cause a double flash.
- [ ] **Touch Feedback:** `-webkit-tap-highlight-color: transparent`, `appearance: none` on buttons, `touch-action: manipulation`, rounded `:active` transforms/tints; hover rules gated behind `@media (hover: hover) and (pointer: fine)` so touch does not get a sticky hover + active double state.
- [ ] **Input Lock:** Fast wheel/trackpad gestures cannot skip multiple slides simultaneously.

---

## 6. Bundled Reference Assets (`assets/`)

Copy or fork one of these zero-build, self-contained HTML reference files as your starting template instead of generating layout/motion CSS from scratch. They inline compiled Tailwind utilities and use system font fallbacks, so they run offline; the optional Google Fonts link upgrades typography when online. Every template meets the Section 5 checklist (reduced motion, keyboard navigation, skip link, live region, input lock) and can be opened directly in a browser.

```text
web-motion-architect/
├── SKILL.md
├── references/
│   └── mobile-motion-and-shell-lessons.md
├── scripts/
│   └── mobile-cdp.mjs              # zero-dependency headless Chrome CDP harness (mobile geometry, touch, frame traces)
└── assets/
    ├── aurora-glass.html           # Aurora Glass: shifting mesh blobs + glassmorphic cards + dynamic :root palette cross-fade
    ├── editorial-brutalism.html    # Editorial Brutalism: Swiss 1px grid + clip-path shutter wipes + outlined numerals
    ├── spatial-tunnel-3d.html      # 3D Spatial Tunnel: CSS perspective/translateZ fly-through + starfield canvas + mouse tilt
    └── cyber-bento-os.html         # Cyber Bento OS: left-rail telemetry deck + CRT scanlines + text-scramble decoder
```

| Asset File | Best For | Key Reusable Pattern |
| :--- | :--- | :--- |
| `assets/aurora-glass.html` | Product recaps, SaaS launches, keynote story-decks | Dynamic `:root` color morphing + masked baseline reveals |
| `assets/editorial-brutalism.html` | Annual reports, essays, lookbooks, bold campaigns | `clip-path: inset(...)` shutter transitions + serif/sans contrast |
| `assets/spatial-tunnel-3d.html` | Futuristic reveals, portfolios, interactive demos | Z-axis depth stack (`passed` / `active` / `behind` / `far`) |
| `assets/cyber-bento-os.html` | Dashboards, dev-tool showcases, telemetry decks | Text-scramble decoding + interactive module rail + sparklines |

---

## 7. Field Lessons Reference

Read [references/mobile-motion-and-shell-lessons.md](references/mobile-motion-and-shell-lessons.md) before building mobile boards, paged lanes, drag-and-drop, bottom sheets, or shared-element card flights. It captures tested patterns and failure modes:

- Locked full-viewport mobile shell with internal pager + lane-list scrolling; overlays absolute inside the shell; `--vvw`/`--vvh` from `visualViewport`.
- VS Code integrated-browser mobile emulation quirk: 980px layout viewport beside a 412px visual viewport, desktop `userAgentData`, coarse pointer — breakpoint must include `(hover: none) and (pointer: coarse)`.
- Kanban/shared-element flight: hidden destination placeholder until landing, target rect projected to final scroll position, rAF pager tween synchronized with the flight, `scroll-snap` disabled while paging, `behavior: "instant"` where needed, `card.isConnected` guards.
- Never `scrollIntoView` inside a locked shell; selection lock during programmatic paging to prevent double-flash tab toggles.
- Touch polish: transparent tap highlight, no `appearance: auto`, hover gated behind `(hover: hover) and (pointer: fine)`, rounded `:active` feedback; long-press drag thresholds, tap-vs-swipe detection, edge auto-advance, sheet backdrop click guard.
- CDP/headless verification recipes for true 390px mobile, per-frame flash/state traces, pager interpolation sampling, and emulator mismatch simulation — use the bundled [scripts/mobile-cdp.mjs](scripts/mobile-cdp.mjs) instead of rewriting a headless Chrome launcher each time.
