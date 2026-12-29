#!/usr/bin/env python3
"""Empirical console-plan audit for model-allowlist.json (browser-free, no login).

Cross-checks three independent surfaces and reports only evidence:

  1. Console plan page  GET <console-url>   which model ids does the
     subscription page promise? (server-rendered rows carry data-model="<id>")
  2. Gateway catalog    GET <provider-url>/models  which ids does the API
     actually serve? (id -> display name)
  3. Machine manifest   model-allowlist.json  which ids do we offer?

Verdicts
  ok                  manifest id served by gateway AND listed in the plan
  missing_from_gateway  manifest id not served (run audit-models.py to probe)
  missing_from_console  manifest id not in the subscription plan (billing risk)
  console_only        plan promises an id the gateway does not serve
  name_drift          same id, different label on console vs gateway (info)
  not_in_plan         gateway id absent from the plan - expected for free /
                      embedding / pay-as-you-go extras (info)

The model list needs NO login and NO browser: opencode.ai serves the plan
table as server-rendered HTML, so re-checks are fully automated. Account-level
console pages need a one-time headed login into the persistent profile
convention (see SKILL.md, "Console auth state"):

  playwright-cli -s=<scope> open --headed --profile <profile-dir> <login-url>

Scope naming matches byok-profiles.json accounts (`opencode-go`, `commandcode`)
so one convention covers every provider.

Exit codes: 0 clean, 1 findings need review, 2 operational failure
(fetch/extract/provider unknown).

Usage
  python3 audit-console.py
  python3 audit-console.py --provider opencode-go --json
  python3 audit-console.py --login opencode-go
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path
from typing import Any

USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
)

# scope (byok-profiles.json convention) -> console surfaces + manifest provider id.
CONSOLE_PROVIDERS: dict[str, dict[str, Any]] = {
    "opencode-go": {
        "manifest_id": "opencodego",
        "go_url": "https://opencode.ai/console/go",
        "payg_url": "https://opencode.ai/console/models",
        "login_url": "https://opencode.ai/console/login",
        "auth_required_for_plan": False,
    },
    # "commandcode": {
    #     "manifest_id": "commandcode",
    #     "go_url": "<Command Code Studio plan URL>",
    #     "payg_url": None,
    #     "login_url": "<Studio login URL>",
    #     "auth_required_for_plan": True,
    # },
}

ROW_RE = re.compile(
    r'<tr[^>]*data-model="([^"]+)"[^>]*data-layer="model-row"(.*?)</tr>',
    re.DOTALL,
)
NAME_RE = re.compile(r'data-layer="model-name">([^<]+)</span>')
SCOPE_ROW_RE = re.compile(r'<th[^>]*scope="row"[^>]*>(.*?)</th>', re.DOTALL)
TAG_RE = re.compile(r"<[^>]+>")
WS_RE = re.compile(r"\s+")


def default_state_root() -> Path:
    home = os.environ.get("COPILOT_HOME") or os.path.join(
        os.path.expanduser("~"), ".copilot"
    )
    return Path(home)


def profile_dir(scope: str, environ: dict[str, str] | None = None) -> Path:
    """Persistent Chromium user-data-dir for one provider scope."""
    env = os.environ if environ is None else environ
    home = env.get("COPILOT_HOME") or os.path.join(env.get("USERPROFILE", "~"), ".copilot")
    return Path(home) / "browser-profiles" / scope


def http_get(url: str, timeout: float = 30.0) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", "replace")


def extract_plan_rows(html: str) -> list[tuple[str, str]]:
    """Console plan rows as (api-id, display-name) from server-rendered HTML."""
    rows: list[tuple[str, str]] = []
    for match in ROW_RE.finditer(html):
        model_id = match.group(1)
        name_match = NAME_RE.search(match.group(2))
        name = name_match.group(1).strip() if name_match else model_id
        rows.append((model_id, name))
    return rows


def extract_scope_rows(html: str) -> list[str]:
    """Fallback: first-cell names of scope=row headers (no embedded ids)."""
    names: list[str] = []
    for match in SCOPE_ROW_RE.finditer(html):
        name = WS_RE.sub(" ", TAG_RE.sub("", match.group(1))).strip()
        if name:
            names.append(name)
    return names


def gateway_map(payload: str) -> dict[str, str]:
    """Gateway /models payload -> {id: display-name}."""
    data = json.loads(payload)
    entries = data.get("data") or data.get("models") or []
    return {
        str(e["id"]): str(e.get("name") or e["id"])
        for e in entries
        if isinstance(e, dict) and e.get("id")
    }


def evaluate(
    manifest_ids: list[str],
    gateway: dict[str, str],
    console_rows: list[tuple[str, str]],
) -> dict[str, Any]:
    """Join the three surfaces; findings are the only exit-1 verdicts."""
    console_ids = {mid for mid, _ in console_rows}
    console_names = dict(console_rows)
    findings: list[dict[str, str]] = []
    info: list[dict[str, str]] = []

    for mid in manifest_ids:
        if mid not in gateway:
            findings.append(
                {"verdict": "missing_from_gateway", "model": mid}
            )
        if mid not in console_ids:
            findings.append({"verdict": "missing_from_console", "model": mid})
        elif mid in gateway and console_names[mid] != gateway[mid]:
            info.append(
                {
                    "verdict": "name_drift",
                    "model": mid,
                    "console": console_names[mid],
                    "gateway": gateway[mid],
                }
            )
    for mid in sorted(console_ids - set(gateway)):
        findings.append({"verdict": "console_only", "model": mid})
    for mid in sorted(set(gateway) - console_ids):
        info.append(
            {"verdict": "not_in_plan", "model": mid, "gateway_name": gateway[mid]}
        )
    for mid in sorted((set(gateway) & console_ids) - set(manifest_ids)):
        info.append(
            {
                "verdict": "available_not_offered",
                "model": mid,
                "gateway_name": gateway[mid],
            }
        )
    ok = [
        mid
        for mid in manifest_ids
        if mid in gateway and mid in console_ids
    ]
    return {"ok": ok, "findings": findings, "info": info}


def _playwright_cmd(args: list[str]) -> list[str]:
    """Resolve playwright-cli to an executable subprocess can actually launch.

    On Windows shutil.which finds playwright-cli.cmd via PATHEXT, but a bare
    subprocess name only resolves .exe - so pass the full path and route .cmd
    / .bat through cmd.exe.
    """
    resolved = shutil.which("playwright-cli")
    if resolved is None:
        raise FileNotFoundError("playwright-cli not on PATH")
    if resolved.lower().endswith((".cmd", ".bat")):
        return ["cmd", "/c", resolved, *args]
    return [resolved, *args]


def run_playwright(args: list[str], timeout: float = 60.0) -> tuple[int, str]:
    try:
        cmd = _playwright_cmd(args)
    except FileNotFoundError as err:
        return 127, str(err)
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return 124, f"playwright-cli timed out after {timeout}s"
    return proc.returncode, (proc.stdout or "") + (proc.stderr or "")


def _result_value(out: str) -> str:
    """Extract the value from playwright-cli's '### Result' block."""
    match = re.search(r"### Result\r?\n\s*(.+)", out)
    if not match:
        return ""
    raw = match.group(1).strip()
    try:
        return str(json.loads(raw))
    except ValueError:
        return raw


def is_login_complete(target: str) -> str:
    """True only when the browser is back on the opencode console, off auth pages.

    The OAuth flow passes through hosts like github.com and
    login.microsoftonline.com whose paths never contain '/login', so host
    matching is mandatory - a path-only check fires while the user is still
    signing in.
    """
    target = target.strip()
    if "://" in target:
        target = target.split("://", 1)[1]
    host, _, path = target.partition("/")
    if not host.endswith("opencode.ai"):
        return False
    return path.startswith("console/") and "/login" not in path and "/signup" not in path


def do_login(scope: str, cfg: dict[str, Any], wait_sec: int = 300) -> int:
    """One-time headed login into the persistent profile; waits for completion."""
    if shutil.which("playwright-cli") is None:
        print("error: playwright-cli not on PATH (npm install -g @playwright/cli)", file=sys.stderr)
        return 2
    profile = profile_dir(scope)
    profile.mkdir(parents=True, exist_ok=True)
    print(f"launching headed browser for scope '{scope}'")
    print(f"  profile : {profile}")
    print(f"  login   : {cfg['login_url']}")
    print("complete the sign-in in the window; cookies persist in the profile dir")
    code, _ = run_playwright(
        ["-s=" + scope, "open", "--headed", "--profile", str(profile), cfg["login_url"]],
        timeout=90,
    )
    if code != 0:
        print("error: failed to launch browser", file=sys.stderr)
        return 2
    deadline = time.time() + wait_sec
    while time.time() < deadline:
        time.sleep(3)
        code, out = run_playwright(
            ["-s=" + scope, "eval", "() => location.host + location.pathname"]
        )
        where = _result_value(out) if code == 0 else ""
        if code == 0 and is_login_complete(where):
            print(f"login complete (now at {where})")
            print(f"state persists in {profile} - future audits need no login")
            return 0
    print(f"error: login not completed within {wait_sec}s", file=sys.stderr)
    return 2


def audit_provider(
    scope: str, cfg: dict[str, Any], manifest: dict, fetch=http_get
) -> dict[str, Any]:
    providers = manifest.get("model", {}).get("providers", [])
    provider = next(
        (p for p in providers if p.get("id") == cfg["manifest_id"]), None
    )
    if provider is None:
        raise ValueError(f"manifest has no provider id '{cfg['manifest_id']}'")
    manifest_ids = [
        str(m["id"]).split("/", 1)[1]
        for m in provider.get("models", [])
        if str(m.get("id", "")).startswith(cfg["manifest_id"] + "/")
    ]
    base_url = str(provider.get("url") or "").rstrip("/")
    if not base_url:
        raise ValueError(f"provider '{cfg['manifest_id']}' has no url")

    plan_html = fetch(cfg["go_url"])
    console_rows = extract_plan_rows(plan_html)
    if not console_rows:
        names = extract_scope_rows(plan_html)
        if not names:
            raise ValueError("no model rows found in console plan HTML")
        console_rows = [(n, n) for n in names]

    gateway = gateway_map(fetch(base_url + "/models"))

    result = evaluate(manifest_ids, gateway, console_rows)
    result.update(
        {
            "scope": scope,
            "plan_url": cfg["go_url"],
            "gateway_url": base_url,
            "plan_rows": len(console_rows),
            "gateway_models": len(gateway),
            "manifest_models": len(manifest_ids),
        }
    )
    return result


def print_report(result: dict[str, Any]) -> None:
    print(
        f"console audit [{result['scope']}]: plan={result['plan_rows']} rows, "
        f"gateway={result['gateway_models']} ids, manifest={result['manifest_models']} ids"
    )
    print(f"  plan   : {result['plan_url']}")
    print(f"  gateway: {result['gateway_url']}")
    for entry in result["findings"]:
        extra = ""
        if entry["verdict"] == "name_drift":
            extra = f" (console '{entry['console']}' vs gateway '{entry['gateway']}')"
        print(f"  FINDING {entry['verdict']}: {entry['model']}{extra}")
    for entry in result["info"]:
        if entry["verdict"] == "name_drift":
            print(
                f"  info name_drift: {entry['model']} "
                f"(console '{entry['console']}' vs gateway '{entry['gateway']}')"
            )
    available = [e for e in result["info"] if e["verdict"] == "available_not_offered"]
    if available:
        sample = ", ".join(e["model"] for e in available[:5])
        more = f", +{len(available) - 5} more" if len(available) > 5 else ""
        print(
            f"  info available_not_offered: {len(available)} models served and in-plan "
            f"but not in manifest ({sample}{more}; --json for all)"
        )
    not_in_plan = [e for e in result["info"] if e["verdict"] == "not_in_plan"]
    if not_in_plan:
        print(
            f"  info not_in_plan: {len(not_in_plan)} gateway ids outside the plan "
            "(free/payg extras, expected)"
        )
    print(
        f"summary: {len(result['ok'])} ok, {len(result['findings'])} finding(s), "
        f"{len(result['info'])} info"
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Audit the console subscription plan against the gateway and manifest.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("Usage", 1)[-1],
    )
    parser.add_argument(
        "--provider",
        choices=sorted(CONSOLE_PROVIDERS),
        default="opencode-go",
        help="console scope to audit (default: opencode-go)",
    )
    parser.add_argument(
        "--manifest", type=Path, default=None, help="path to model-allowlist.json"
    )
    parser.add_argument("--json", action="store_true", help="machine-readable report")
    parser.add_argument(
        "--login",
        metavar="SCOPE",
        choices=sorted(CONSOLE_PROVIDERS),
        help="one-time headed login into the persistent profile, then exit",
    )
    parser.add_argument(
        "--login-wait", type=int, default=300, help="seconds to wait for login"
    )
    return parser


def _default_manifest_path() -> Path:
    base = default_state_root()
    candidate = base / "model-allowlist.json"
    if candidate.exists():
        return candidate
    legacy = base / "llm-providers.json"  # pre-2026-12-29 name; read-only fallback
    return legacy if legacy.exists() else candidate


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.login:
        return do_login(args.login, CONSOLE_PROVIDERS[args.login], args.login_wait)

    cfg = CONSOLE_PROVIDERS[args.provider]
    manifest_path = args.manifest or _default_manifest_path()
    if not manifest_path.is_file():
        print(f"error: manifest not found: {manifest_path}", file=sys.stderr)
        return 2
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except ValueError as err:
        print(f"error: manifest not parseable: {err}", file=sys.stderr)
        return 2

    try:
        result = audit_provider(args.provider, cfg, manifest)
    except Exception as err:  # noqa: BLE001 - operational failures report cleanly
        print(f"error: {err}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print_report(result)
    return 1 if result["findings"] else 0


if __name__ == "__main__":
    sys.exit(main())
