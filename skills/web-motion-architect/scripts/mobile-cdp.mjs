#!/usr/bin/env node
// Zero-dependency headless Chrome CDP harness for true mobile geometry, touch
// input, per-frame state traces, and screenshots. Node 22+ (global fetch +
// WebSocket). Uses an ephemeral port and temporary Chrome profile, both cleaned
// up on close().
//
// CLI:
//   node mobile-cdp.mjs <url> [--width 390] [--height 844] [--dpr 2]
//     [--desktop] [--wait 700] [--selectors ".wrap,#lane-tabs"]
//     [--tap "<selector>"] [--trace "<selector>"] [--trace-ms 800]
//     [--eval "<expression>"] [--screenshot <path>]
//
// Import:
//   import { launchMobile } from "./mobile-cdp.mjs";
//   const page = await launchMobile({ url, width: 390, height: 844 });
//   const report = await page.inspect([".wrap"]);
//   const trace = await page.trace("#lane-tabs", () => page.tapSelector("#lane-tab-todo"));
//   await page.close();

import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";

const MOBILE_MEDIA = "(max-width: 900px), (hover: none) and (pointer: coarse)";

const CHROME_CANDIDATES = [
  process.env.CHROME_PATH,
  "C:/Program Files/Google/Chrome/Application/chrome.exe",
  "C:/Program Files (x86)/Google/Chrome/Application/chrome.exe",
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
  "/usr/bin/chromium-browser",
].filter(Boolean);

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function findChrome(explicit) {
  const candidates = explicit ? [explicit] : CHROME_CANDIDATES;
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error("Chrome not found. Pass chromePath or set CHROME_PATH.");
}

function freePort() {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.unref();
    server.on("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

export async function launchMobile(options = {}) {
  const {
    url,
    width = 390,
    height = 844,
    dpr = 2,
    touch = true,
    mobile = true,
    chromePath,
    waitMs = 800,
    readyTimeoutMs = 20000,
    extraArgs = [],
  } = options;

  const profileDir = mkdtempSync(join(tmpdir(), "mobile-cdp-"));
  const port = await freePort();
  const chrome = spawn(
    findChrome(chromePath),
    [
      "--headless=new",
      "--disable-gpu",
      "--hide-scrollbars",
      "--no-first-run",
      "--no-default-browser-check",
      `--remote-debugging-port=${port}`,
      `--user-data-dir=${profileDir}`,
      ...extraArgs,
      "about:blank",
    ],
    { stdio: "ignore" },
  );

  let ws;
  let nextId = 1;
  const pending = new Map();
  let closed = false;

  function send(method, params = {}) {
    return new Promise((resolve, reject) => {
      const id = nextId++;
      pending.set(id, { resolve, reject });
      ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async function connect() {
    let wsUrl;
    const deadline = Date.now() + readyTimeoutMs;
    while (Date.now() < deadline && !wsUrl) {
      try {
        const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
        wsUrl = targets.find((t) => t.type === "page")?.webSocketDebuggerUrl;
      } catch {
        // Chrome is still starting.
      }
      if (!wsUrl) await sleep(100);
    }
    if (!wsUrl) throw new Error("Timed out waiting for Chrome DevTools endpoint");
    ws = new WebSocket(wsUrl);
    await new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve);
      ws.addEventListener("error", reject);
    });
    ws.addEventListener("message", (event) => {
      const msg = JSON.parse(event.data);
      if (!msg.id || !pending.has(msg.id)) return;
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message || JSON.stringify(msg.error)));
      else resolve(msg.result);
    });
  }

  async function evaluate(expression) {
    const result = await send("Runtime.evaluate", {
      expression,
      returnByValue: true,
      awaitPromise: true,
    });
    if (result.exceptionDetails) {
      const detail = result.exceptionDetails.exception?.description || result.exceptionDetails.text;
      throw new Error(`evaluate failed: ${detail}`);
    }
    return result.result?.value;
  }

  async function waitForReady(timeout = readyTimeoutMs) {
    const deadline = Date.now() + timeout;
    while (Date.now() < deadline) {
      try {
        const state = await evaluate("document.readyState");
        if (state === "complete") return;
      } catch {
        // Navigation may still be replacing the execution context.
      }
      await sleep(100);
    }
    throw new Error("Timed out waiting for document.readyState === complete");
  }

  async function load(targetUrl, settleMs = waitMs) {
    await send("Page.navigate", { url: targetUrl });
    await waitForReady();
    if (settleMs) await sleep(settleMs);
  }

  async function dispatchTouch(type, x, y) {
    const touchPoints = type === "touchEnd" || type === "touchCancel" ? [] : [{ x, y, id: 1 }];
    await send("Input.dispatchTouchEvent", { type, touchPoints });
  }

  async function tap(x, y, holdMs = 60) {
    await dispatchTouch("touchStart", x, y);
    await sleep(holdMs);
    await dispatchTouch("touchEnd", x, y);
  }

  async function pointFor(selector) {
    return evaluate(`(() => {
      const el = document.querySelector(${JSON.stringify(selector)});
      if (!el) throw new Error("No element matches: " + ${JSON.stringify(selector)});
      const r = el.getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2, width: r.width, height: r.height };
    })()`);
  }

  async function tapSelector(selector, holdMs = 60) {
    const point = await pointFor(selector);
    await tap(point.x, point.y, holdMs);
    return point;
  }

  async function clickSelector(selector) {
    const point = await pointFor(selector);
    for (const type of ["mousePressed", "mouseReleased"]) {
      await send("Input.dispatchMouseEvent", {
        type,
        x: point.x,
        y: point.y,
        button: "left",
        clickCount: 1,
      });
    }
    return point;
  }

  async function inspect(selectors = []) {
    return evaluate(`(() => {
      const selectors = ${JSON.stringify(selectors)};
      const elements = {};
      for (const selector of selectors) {
        const el = document.querySelector(selector);
        if (!el) { elements[selector] = null; continue; }
        const cs = getComputedStyle(el);
        const r = el.getBoundingClientRect();
        elements[selector] = {
          rect: { x: Math.round(r.x * 100) / 100, y: Math.round(r.y * 100) / 100, width: Math.round(r.width * 100) / 100, height: Math.round(r.height * 100) / 100, right: Math.round(r.right * 100) / 100, bottom: Math.round(r.bottom * 100) / 100 },
          display: cs.display, visibility: cs.visibility,
          overflowX: cs.overflowX, overflowY: cs.overflowY,
          clientWidth: el.clientWidth, clientHeight: el.clientHeight,
          scrollWidth: el.scrollWidth, scrollHeight: el.scrollHeight,
          scrollLeft: Math.round(el.scrollLeft), scrollTop: Math.round(el.scrollTop),
          borderRadius: cs.borderRadius, tapHighlightColor: cs.webkitTapHighlightColor,
          transform: cs.transform, backgroundColor: cs.backgroundColor,
        };
      }
      const vv = window.visualViewport;
      const de = document.documentElement;
      return {
        url: location.href,
        viewport: { innerWidth, innerHeight, dpr: devicePixelRatio, scrollX, scrollY, scrollWidth: de.scrollWidth, scrollHeight: de.scrollHeight },
        visualViewport: vv ? { width: vv.width, height: vv.height, offsetLeft: vv.offsetLeft, offsetTop: vv.offsetTop, pageLeft: vv.pageLeft, pageTop: vv.pageTop, scale: vv.scale } : null,
        media: { mobile: matchMedia(${JSON.stringify(MOBILE_MEDIA)}).matches, max900: matchMedia("(max-width: 900px)").matches, coarse: matchMedia("(pointer: coarse)").matches, hoverNone: matchMedia("(hover: none)").matches },
        document: { clientWidth: de.clientWidth, clientHeight: de.clientHeight, bodyScrollWidth: document.body.scrollWidth, bodyScrollHeight: document.body.scrollHeight, htmlOverflow: getComputedStyle(de).overflow, bodyOverflow: getComputedStyle(document.body).overflow },
        elements,
      };
    })()`);
  }

  // Records the element's style/pseudo-class state every animation frame for
  // durationMs. Pass an async action (e.g. () => page.tapSelector(...)) to run
  // while recording; without an action it is a passive recording.
  async function trace(selector, action, { durationMs = 800 } = {}) {
    await evaluate(`(() => {
      window.__mcTrace = { frames: [], start: performance.now(), duration: ${durationMs}, selector: ${JSON.stringify(selector)}, done: false };
      (function tick() {
        const trace = window.__mcTrace;
        const el = document.querySelector(trace.selector);
        const cs = el ? getComputedStyle(el) : null;
        const r = el ? el.getBoundingClientRect() : null;
        trace.frames.push(el ? {
          t: Math.round(performance.now() - trace.start),
          active: el.matches(":active"), hover: el.matches(":hover"), focus: el.matches(":focus"), focusVisible: el.matches(":focus-visible"),
          ariaSelected: el.getAttribute("aria-selected"), ariaPressed: el.getAttribute("aria-pressed"),
          transform: cs.transform, background: cs.backgroundColor, color: cs.color, borderColor: cs.borderTopColor,
          boxShadow: cs.boxShadow, outline: cs.outlineStyle + " " + cs.outlineWidth,
          opacity: cs.opacity, visibility: cs.visibility,
          rect: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)],
        } : { t: Math.round(performance.now() - trace.start), missing: true });
        if (performance.now() - trace.start < trace.duration) requestAnimationFrame(tick);
        else trace.done = true;
      })();
      return true;
    })()`);
    let actionResult;
    if (typeof action === "function") actionResult = await action();
    const deadline = Date.now() + durationMs + 1000;
    while (Date.now() < deadline && !(await evaluate("window.__mcTrace && window.__mcTrace.done"))) await sleep(50);
    const result = await evaluate("window.__mcTrace");
    return { actionResult, durationMs, frameCount: result.frames.length, frames: result.frames };
  }

  async function screenshot(path) {
    const { data } = await send("Page.captureScreenshot", { format: "png" });
    writeFileSync(path, Buffer.from(data, "base64"));
    return path;
  }

  async function close() {
    if (closed) return;
    closed = true;
    try {
      ws?.close();
    } catch {
      // Already closed.
    }
    try {
      chrome.kill();
    } catch {
      // Already exited.
    }
    await sleep(250);
    try {
      rmSync(profileDir, { recursive: true, force: true });
    } catch {
      // Windows may hold the profile briefly; a leftover temp dir is harmless.
    }
  }

  try {
    await connect();
    await send("Page.enable");
    await send("Runtime.enable");
    await send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: dpr, mobile });
    await send("Emulation.setTouchEmulationEnabled", { enabled: touch });
    if (url) await load(url, waitMs);
  } catch (error) {
    await close();
    throw error;
  }

  return {
    send,
    evaluate,
    load,
    waitForReady,
    dispatchTouch,
    tap,
    pointFor,
    tapSelector,
    clickSelector,
    inspect,
    trace,
    screenshot,
    close,
    options: { width, height, dpr, touch, mobile, chromePath: findChrome(chromePath) },
  };
}

function parseArgs(argv) {
  const args = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (!token.startsWith("--")) {
      args._.push(token);
      continue;
    }
    const key = token.slice(2);
    const next = argv[i + 1];
    if (next === undefined || next.startsWith("--")) args[key] = true;
    else {
      args[key] = next;
      i++;
    }
  }
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const url = args._[0];
  if (!url) {
    console.error("Usage: node mobile-cdp.mjs <url> [--width 390] [--height 844] [--dpr 2] [--desktop] [--wait 700] [--selectors '.wrap,#lane-tabs'] [--tap <selector>] [--trace <selector>] [--trace-ms 800] [--eval <expression>] [--screenshot <path>]");
    process.exit(2);
  }
  const desktop = Boolean(args.desktop);
  const selectors = typeof args.selectors === "string" ? args.selectors.split(",").map((s) => s.trim()).filter(Boolean) : [];
  const page = await launchMobile({
    url,
    width: args.width ? Number(args.width) : 390,
    height: args.height ? Number(args.height) : 844,
    dpr: args.dpr ? Number(args.dpr) : 2,
    mobile: !desktop,
    touch: !desktop,
    waitMs: args.wait ? Number(args.wait) : 700,
  });
  try {
    const output = { report: await page.inspect(selectors) };
    const tapAction = args.tap
      ? () => (desktop ? page.clickSelector(args.tap) : page.tapSelector(args.tap))
      : null;

    if (args.trace) {
      const action = tapAction || undefined;
      output.trace = await page.trace(args.trace, action, {
        durationMs: args["trace-ms"] ? Number(args["trace-ms"]) : 800,
      });
    } else if (tapAction) {
      output.action = { tap: args.tap, ...(await tapAction()) };
      await sleep(250);
    }

    if (args.eval) output.eval = await page.evaluate(String(args.eval));
    if (args.screenshot) await page.screenshot(String(args.screenshot));
    if (args.trace || tapAction || args.eval) output.after = await page.inspect(selectors);
    console.log(JSON.stringify(output, null, 2));
  } finally {
    await page.close();
  }
}

if (process.argv[1] && import.meta.url.endsWith(process.argv[1].replace(/\\/g, "/"))) {
  main().catch((error) => {
    console.error(error.stack || String(error));
    process.exit(1);
  });
}
