# Mobile Motion, Locked Shells & Touch Feedback — Field Lessons

Hard-won patterns from building a Kanban board view with animated lane transitions, tested in desktop and touch-emulated mobile browsers (including the VS Code integrated browser and headless Chrome CDP). Use this file when a motion prototype has mobile layouts, paged lanes, drag-and-drop, bottom sheets, or shared-element card flights.

---

## 1. Lock the mobile shell before animating inside it

A motion-rich mobile view must own the viewport, otherwise content height and overflowing children create huge vertical/horizontal page scroll areas around your carefully composed screen.

- Pin `html`, `body`, and the shell wrapper to the *visible* viewport dimensions with `overflow: hidden` and `overscroll-behavior: none`.
- Inside the shell use a flex column: fixed header → tab strip → the one scrollable region (horizontal pager) → hidden footer if space is tight.
- Only the pager scrolls horizontally; only each lane's card list scrolls vertically (`min-height: 0` on flex children is mandatory for nested scrolling to work).
- Source the shell size from `visualViewport` (`--vvw`, `--vvh`), not blindly `100vw`/`100dvh`, and update on resize. Emulators can leave a 980×2178 layout viewport next to a 412×915 visual viewport; pinning the shell to `--vvw/--vvh` keeps it phone-shaped either way. On real phones the values match the viewport.
- Position sheets, backdrops, and toasts as `position: absolute` inside the locked `body` (with `body { position: relative; height: var(--vvh) }`), not `position: fixed`. In mismatched emulation, `fixed; bottom: 0` anchors to the 2178px layout viewport bottom — invisible until the page is scrolled, and it also makes automated clicks think a backdrop intercepts the sheet.
- Verify with numbers: `window.scrollTo(600, 600)` must leave `scrollX/Y = 0`; `documentElement.scrollHeight/Width` must equal the visible viewport; a short phone (e.g. 390×560) must scroll the lane's `.lane-list` internally while the document stays put.

```css
@media (max-width: 900px), (hover: none) and (pointer: coarse) {
  html { height: var(--vvh, 100dvh); overflow: hidden; overscroll-behavior: none; }
  body { position: relative; width: var(--vvw, 100%); height: var(--vvh, 100dvh); min-height: 0; overflow: hidden; }
  .wrap { display: flex; flex-direction: column; width: var(--vvw, 100%); height: var(--vvh, 100dvh); min-height: 0; overflow: hidden; }
  .board-scroll { flex: 1 1 auto; min-height: 0; overflow-x: auto; overflow-y: hidden; scroll-snap-type: x mandatory; }
  #board { height: 100%; min-height: 0; }
  .lane { min-height: 0; overflow: hidden; display: flex; flex-direction: column; }
  .lane-list { flex: 1 1 auto; min-height: 0; overflow-y: auto; overscroll-behavior: contain; }
  .move-sheet, .sheet-backdrop { position: absolute; }
  .move-sheet { left: 0; bottom: 0; width: var(--vvw, 100%); max-height: calc(var(--vvh, 100dvh) * 0.8); }
  .toast { position: absolute; bottom: 14px; left: calc(var(--vvw, 100vw) / 2); }
}
```

```js
function syncVisualViewportSize() {
  const vv = window.visualViewport;
  const root = document.documentElement.style;
  root.setProperty("--vvw", (Math.round((vv?.width ?? innerWidth) * 100) / 100) + "px");
  root.setProperty("--vvh", (Math.round((vv?.height ?? innerHeight) * 100) / 100) + "px");
}
syncVisualViewportSize();
visualViewport?.addEventListener("resize", syncVisualViewportSize);
addEventListener("resize", syncVisualViewportSize);
```

---

## 2. Emulator / integrated-browser breakpoint quirk

Symptom: mobile device emulation shows the desktop layout even though `screen.width` and `visualViewport.width` are 412.

Measured inside VS Code's integrated browser with mobile emulation on:

| Signal | Value |
| :--- | :--- |
| `screen.width`, `visualViewport.width` | 412 |
| `window.innerWidth`, `documentElement.clientWidth` | **980** (Chromium's default mobile layout width) |
| `navigator.userAgent` | spoofed Android Pixel |
| `navigator.userAgentData.mobile` | `false`, platform `Windows` |
| `(hover: none) and (pointer: coarse)` | true |

CSS media queries evaluate against the **layout** viewport (980), so `@media (max-width: 900px)` never matches. Fix: add a coarse/no-hover clause to the mobile breakpoint (both CSS and the JS `matchMedia` that mirrors it), and use `--vvw/--vvh` to pin the shell to the visible 412-wide area:

```css
@media (max-width: 900px), (hover: none) and (pointer: coarse) { /* mobile layout */ }
```

```js
const MOBILE_MEDIA = "(max-width: 900px), (hover: none) and (pointer: coarse)";
const isMobileLayout = () => matchMedia(MOBILE_MEDIA).matches;
```

Use mobile-sized lane widths based on `--vvw` (`min(calc(var(--vvw, 100vw) * 0.88), 380px)`), not `vw`, otherwise lanes are computed from the 980px layout width in the emulator. Verify real phone geometry with headless Chrome CDP (`Emulation.setDeviceMetricsOverride { mobile: true }` + `setTouchEmulationEnabled`), because the integrated browser cannot represent true 390px layout.

---

## 3. Shared-element card flights between lanes

### One visible copy only — hide the destination placeholder

When a moved card is re-parented into the target lane, that destination node is already in the DOM while the flight clone is also visible: two copies. Don't rely on inline `opacity: 0`; a CSS entry animation (`animation: card-in ...`) re-runs on re-parent and overrides inline opacity, flashing the card early. Use a class that removes it from paint but keeps its layout slot for the flight target:

```css
.issue-card.is-awaiting-landing {
  visibility: hidden !important;  /* keeps the destination slot's geometry */
  animation: none !important;     /* entry animation would override opacity */
  transition: none !important;
  pointer-events: none;
}
```

- Add the class before/at re-parent; also set `card.style.animation = "none"` when you start moving so removing the class later does not restart the entry animation mid-landing.
- Flight clones must strip `is-awaiting-landing` / `is-dragging` before being appended to the overlay.
- Reveal the real card only after the flight settles; animate its landing with a short scale settle. Measure the landing ring from the live rect *after* the final scroll position is reached.
- Reduced motion path: reveal immediately, short opacity fade, snap pager.

### The lane must move with the card

On a single-lane pager, every lane occupies the *same screen coordinates*. If you snap the pager instantly to the target lane before flying, the clone's start and end screen rects are nearly identical: it just bobs in place and looks like a teleport/jump. The previous smooth pager movement is what made the transition read as travelling *between* lanes.

Synchronise a rAF scroll tween with the WAAPI flight:

1. Record `firstRects` for all cards at the starting scroll offset.
2. Compute `startScroll = boardScroll.scrollLeft`, `targetScroll = laneScrollLeft(targetIndex)` (content offset, independent of current scroll).
3. Re-parent the card (hidden placeholder) while the board is still at `startScroll`.
4. Measure the new card's raw rect at the current scroll; project it to its final on-screen position: `toRect.left = raw.left - (targetScroll - startScroll)` (top/width/height unchanged for horizontal paging). This is the flight's landing point.
5. Start the rAF pager tween and the flight at the same time; both finish around the same duration (e.g. pager ~520ms ease-in-out, flight ~540ms arc). The lanes visibly slide beneath the airborne card and arrive just before landing.
6. Resolve `Promise.all([flightPromise, pagerPromise])` before revealing the destination card/ring.

```js
function tweenBoardScroll(fromLeft, toLeft, duration) {
  cancelPagerTween();
  if (!boardScroll || Math.abs(toLeft - fromLeft) < 1) return Promise.resolve();
  pagerTweening = true;
  return new Promise((resolve) => {
    const state = { raf: 0, resolve };
    pagerAnim = state;
    let startedAt = null;
    const frame = (ts) => {
      if (pagerAnim !== state) return;
      if (startedAt === null) startedAt = ts;
      const t = Math.min(1, (ts - startedAt) / duration);
      const eased = t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2; // easeInOutCubic
      boardScroll.scrollTo({ left: fromLeft + (toLeft - fromLeft) * eased, behavior: "instant" });
      if (t < 1) state.raf = requestAnimationFrame(frame);
      else {
        pagerAnim = null;
        pagerTweening = false;
        boardScroll.classList.remove("is-paging");
        boardScroll.scrollTo({ left: toLeft, behavior: "instant" });
        resolve();
      }
    };
    boardScroll.classList.add("is-paging");
    state.raf = requestAnimationFrame(frame);
  });
}
```

### `scroll-snap` fights per-frame scroll tweens

With `scroll-snap-type: x mandatory` on the pager, small per-frame `scrollLeft` updates snap back to the nearest lane until the scroll passes the midpoint, then jump to the next snap point. The tween becomes a lane-by-lane stagger. Toggle snap off for the duration of a JS scroll tween and re-enable on completion:

```css
.board-scroll.is-paging { scroll-snap-type: none; }
```

Also remember `scroll-behavior: smooth` on a container turns `scrollTo({ behavior: "auto" })` into a smooth scroll. Use `behavior: "instant"` for true jumps (reset, reduced motion, pager projection), and cancel active tweens on reset/manual navigation. Guard chained promises with `if (!card.isConnected) return`.

---

## 4. Never `scrollIntoView` inside a locked shell

`activeTab.scrollIntoView({ inline: "center" })` scrolls every scrollable ancestor, including the root/visual viewport in mobile emulation. In a locked shell this pans the whole UI sideways (observed: `nav#lane-tabs` at `left: -200px`, width 744px) and the page no longer spans the viewport.

Scroll the tab strip container itself only, and clamp:

```js
const navRect = laneTabsEl.getBoundingClientRect();
const btnRect = active.btn.getBoundingClientRect();
const delta = (btnRect.left - navRect.left) - (navRect.width - btnRect.width) / 2;
const max = Math.max(0, laneTabsEl.scrollWidth - laneTabsEl.clientWidth);
const target = Math.max(0, Math.min(max, laneTabsEl.scrollLeft + delta));
laneTabsEl.scrollTo({ left: target, behavior: prefersReducedMotion() ? "instant" : "smooth" });
```

When focusing a moved/focused element after animation, pass `focus({ preventScroll: true })` so focus does not pan the shell either. In tests, instrument `Element.prototype.scrollIntoView` and assert it is never called.

---

## 5. Pager-driven tab state: don't let intermediate frames bounce selection

If a `scroll` listener derives the active tab from scroll position, a *programmatic* smooth scroll to a distant lane fires intermediate scroll frames closer to the old lane. The tab selection toggles new → old → new, perceived as a double flash.

- Set the destination tab active immediately when the user chooses it.
- Ignore scroll-derived sync while programmatic paging is in progress: set a lock flag before `scrollTo`, release on `scrollend` and with a fallback timer (~650ms), and skip sync in the scroll listener while locked.
- Suppress scroll-driven sync during JS pager tweens too (`pagerTweening`).
- Manual swipes still sync normally because they never set the lock.
- Reset clears the lock and tab strip scroll. Note `scrollTo({ behavior: "instant" })` avoids Reset visibly sliding through every lane.

---

## 6. Touch polish: kill rectangular flashes, avoid double press states

Native mobile browser tap feedback paints a rectangular highlight over rounded pills/cards and betrays a "fake native" feel.

```css
* { -webkit-tap-highlight-color: transparent; }
button {
  -webkit-appearance: none;
  appearance: none;
  touch-action: manipulation;
  -webkit-user-select: none;
  user-select: none;
  -webkit-tap-highlight-color: transparent;
}
button:focus:not(:focus-visible) { outline: none; }
```

Replace it with shape-aware press feedback that respects `border-radius`: `.pill:active { transform: scale(0.95) }`, optional color tint, card `:active:not(.is-dragging) { transform: scale(0.985) }`, icon close buttons `scale(0.9)`.

**Double flash causes to check:**

1. **Sticky `:hover` on touch.** A tap can match `:hover` as well as `:active`; hover may persist after release, so users see active style → hover style. Wrap hover rules in `@media (hover: hover) and (pointer: fine)` so touch only gets `:active`; keep `:focus-visible` rules outside that media query for keyboards.
2. **Selection bouncing** (Section 5).
3. **`:active` tint + selection color transition** stacking without a lock; avoid changing the selected tab's background on `:active`; only tint unselected tabs (`[aria-selected="false"]:active`).

Use `transition` on `transform` with a spring token for tactile release, and 180ms ease-out for color only.

---

## 7. Touch drag, bottom sheets, and gestures

- Cards need `touch-action: pan-x pan-y` (not `none`) so a swipe starting on a card still scrolls the pager/list; only raise a drag on a long-press (~280ms). Cancel the hold timer if the finger moves > ~8px first (that's a swipe/scroll).
- Once dragging, add `body.is-dragging-card { touch-action: none; overscroll-behavior: contain }` and call `preventDefault()` in a non-passive `touchmove` listener; pointer capture is not needed and can interfere.
- Mobile edge auto-advance: while a long-press drag dwells within ~46px of the viewport edge for ~320ms, page to the next lane and highlight it; re-arm while the finger keeps dwelling.
- A plain touch tap (no lift, travel < 8px) opens a bottom "Move to…" action sheet. The tap that opens the sheet also synthesizes a click right after; ignore backdrop clicks for ~350ms after opening (`sheetOpenedAt`) or the sheet closes itself immediately.
- If a drag/drop move starts while the destination lane has to be paged, reuse the same pager tween or cancel cleanly; don't leave the previous flight's promise resolving onto a detached card.
- Default placement preference (top/bottom of target lane) should apply to programmatic moves (buttons, keyboard, sheet, auto demo); drag-and-drop should compute exact insertion index by comparing pointer Y with sibling card midpoints (ignore hidden in-flight placeholders).

---

## 8. Verification recipes

### Bundled helper: `scripts/mobile-cdp.mjs`

Use this zero-dependency Node 22+ harness (in this skill's `scripts/` folder) instead of rewriting a Chrome launcher every run. It picks a free port, creates and cleans a temp profile, applies mobile metrics + touch emulation, and prints JSON.

```bash
# True 390x844 mobile geometry, shell rects, media flags, and scroll sizes
node scripts/mobile-cdp.mjs "file:///path/to/demo.html" \
  --selectors ".wrap,#lane-tabs,#board" \
  --eval "({ toolbar: getComputedStyle(document.querySelector('.toolbar')).display })"

# Tap a tab and record its per-frame pseudo-class/style/aria state for 800ms
node scripts/mobile-cdp.mjs "file:///path/to/demo.html" \
  --trace "#lane-tab-todo" --tap "#lane-tab-todo" --trace-ms 800 --selectors "#lane-tabs"

# Screenshot (use sparingly; JSON measurements are cheaper than images)
node scripts/mobile-cdp.mjs "file:///path/to/demo.html" --screenshot shot.png
```

Import it for custom assertions:

```js
import { launchMobile } from "./scripts/mobile-cdp.mjs";
const page = await launchMobile({ url, width: 390, height: 844 });
try {
  const report = await page.inspect([".wrap", "#lane-tabs"]);
  const trace = await page.trace("#lane-tab-todo", () => page.tapSelector("#lane-tab-todo"));
  await page.evaluate("...");      // awaitPromise + returnByValue
  await page.tap(x, y);            // CDP touchStart/touchEnd
  await page.clickSelector("#id"); // desktop mouse press/release
  await page.screenshot(path);
} finally {
  await page.close();
}
```

### Headless Chrome CDP for true mobile geometry + touch

Playwright's touchscreen API requires `hasTouch` on the browser context; CDP works directly (or via the helper above):

1. Launch Chrome `--headless=new --disable-gpu --hide-scrollbars --remote-debugging-port=<port> --user-data-dir=<temp>`.
2. Connect WebSocket from `http://127.0.0.1:<port>/json/list`.
3. `Emulation.setDeviceMetricsOverride { width: 390, height: 844, deviceScaleFactor: 2, mobile: true }`, then `Emulation.setTouchEmulationEnabled { enabled: true }`.
4. Real touch taps: `Input.dispatchTouchEvent` `touchStart` / `touchEnd`. Synthetic `PointerEvent` in `page.evaluate` works for opening handlers but does not set CSS `:active`.
5. Per-frame trace: start a rAF loop recording computed style + `matches(':active' / ':hover' / ':focus-visible')` + `aria-selected`, then dispatch touch start/end via CDP; diff successive frames to catch double flashes and selection bounce.
6. Sample a rAF recorder *during* an animated move: assert pager `scrollLeft` has many distinct intermediate values (e.g. 12 → 62 → 182 → 414 → 798 → 1244 → 1531 → 1691 → 1743), flight clone exists with changing `getBoundingClientRect().top` (arc) for the whole flight, destination slot has `visibility: hidden` on every flight frame, and after landing no `.is-awaiting-landing` or `.flight-card` remains.
7. Assert the shell stayed anchored: `nav.getBoundingClientRect().left === 0`, width equals viewport, `window.scrollX/Y === 0`, `visualViewport.width` matches.
8. Verify released pointer/hover state has no residual hover transform on touch; verify desktop (1440px, mouse) still has hover and toolbar.

### Simulating the emulator mismatch

Use a 980×1600 coarse-pointer viewport, then set `--vvw: 412px; --vvh: 915px` on `document.documentElement` to emulate the VS Code integrated browser; assert shell, pager width, and sheet anchor to 412×915 while `window.scrollX/Y` stay 0.
