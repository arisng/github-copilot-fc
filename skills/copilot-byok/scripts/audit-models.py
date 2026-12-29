#!/usr/bin/env python3
"""Empirical stale/withdrawn-model audit for the machine-level model-allowlist.json.

Two independent live signals decide a model's fate - never the manifest's own
notes and never the catalog alone:

  1. catalog  GET  <url>/models            is the native id still listed?
  2. probe    POST <url>/chat/completions   does a tiny ping still answer?

Verdicts
  healthy         listed + probe alive
  withdrawn       probe says deprecated / model-not-found - authoritative even
                  when the catalog still lists the id; removable with --apply
  unlisted-alive  absent from catalog + probe alive          (review only)
  unverified      listed + probe skipped or inconclusive      (review only)
  suspect         absent + probe skipped or inconclusive      (review only)
  unknown         catalog failed and probe skipped            (review only)

Only `withdrawn` is ever removed, only under --apply, and never when removal
would dangle model.default (exit 3). Catalog absence alone never removes a
model: catalogs lag in both directions. Observed 2026-12-25 on OpenCode Go -
opencodego/hy4-flash was listed and answering 200 while opencodego/
subq-savant-1.4-free answered 410 ModelDeprecated (replacement
subq-savant-1.5) and had already vanished from the catalog.

Exit codes
  0  clean, nothing to do, or --apply wrote the manifest
  1  withdrawn models found in report mode (run again with --apply)
  2  nothing verifiable (catalog failed and probes skipped) or auth failed
  3  --apply refused: model.default would dangle

Usage
  python3 audit-models.py
  python3 audit-models.py --provider opencodego --apply
  python3 audit-models.py --provider commandcode --key-env COMMANDCODE_API_KEY
  python3 audit-models.py --all --key-env opencodego=OPENCODE_API_KEY_WORK \
      --key-env commandcode=COMMANDCODE_API_KEY
  python3 audit-models.py --manifest path/to/model-allowlist.json --all --json
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from typing import Any

USER_AGENT = "copilot-byok-audit/1.0"
MODEL_NOT_FOUND_RE = re.compile(
    r"model_not_found|does not exist|unknown model|invalid model|no such model|"
    r"has been deprecated|isn't included|not included in|"
    r"model[^\"']{0,40}not found|not found[^\"']{0,40}model",
    re.IGNORECASE,
)
REPLACEMENT_RE = re.compile(r"Use\s+(\S+)\s+instead", re.IGNORECASE)

OK_VERDICTS = ("healthy", "alive")
REVIEW_VERDICTS = ("unlisted-alive", "unverified", "suspect", "unknown")


class DefaultAtRisk(Exception):
    """Raised when a removal would dangle model.default."""


class ProbeResult:
    """Outcome of one live inference probe."""

    def __init__(
        self,
        kind: str,
        detail: str = "",
        replacement: str | None = None,
        auth_failed: bool = False,
    ) -> None:
        self.kind = kind  # alive | withdrawn | inconclusive | skipped
        self.detail = detail
        self.replacement = replacement
        self.auth_failed = auth_failed


class ModelResult:
    """Audit outcome for one manifest model."""

    def __init__(
        self,
        model_id: str,
        native_id: str,
        in_catalog: bool | None,
        probe: ProbeResult | None,
        verdict: str,
        removable: bool,
    ) -> None:
        self.model_id = model_id
        self.native_id = native_id
        self.in_catalog = in_catalog
        self.probe = probe
        self.verdict = verdict
        self.removable = removable


def default_manifest_path() -> Path:
    home = os.environ.get("COPILOT_HOME") or os.path.join(os.path.expanduser("~"), ".copilot")
    base = Path(home)
    candidate = base / "model-allowlist.json"
    if candidate.exists():
        return candidate
    legacy = base / "llm-providers.json"  # pre-2026-12-29 name; read-only fallback
    return legacy if legacy.exists() else candidate


def resolve_key_env(
    entries: list[str] | None, provider_id: str, environ: dict[str, str] | None = None
) -> str | None:
    """Resolve the API key env var for one provider.

    Entries are either a bare NAME (all providers) or ID=NAME (that provider
    only, so one --all run can use each provider's own key). An explicitly
    named variable that is unset stays None - it never silently falls back to
    another provider's key. COPILOT_PROVIDER_API_KEY is the fallback only when
    no name was given at all.
    """
    env = os.environ if environ is None else environ
    global_name: str | None = None
    per_provider: dict[str, str] = {}
    for entry in entries or []:
        if "=" in entry:
            pid, name = entry.split("=", 1)
            per_provider[pid.strip()] = name.strip()
        else:
            global_name = entry.strip()
    if provider_id in per_provider:
        return env.get(per_provider[provider_id])
    if global_name:
        return env.get(global_name)
    return env.get("COPILOT_PROVIDER_API_KEY")


def parse_catalog(text: str) -> set[str] | None:
    """Extract model ids from an OpenAI-style list payload; None if unparseable."""
    try:
        payload = json.loads(text)
    except ValueError:
        return None
    if not isinstance(payload, dict):
        return None
    entries = payload.get("data")
    if not isinstance(entries, list):
        entries = payload.get("models")
    if not isinstance(entries, list):
        return None
    ids = {e.get("id") for e in entries if isinstance(e, dict) and e.get("id")}
    return ids or None


def _short(text: str, limit: int = 160) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 3] + "..."


def _replacement(text: str) -> str | None:
    try:
        payload = json.loads(text)
        if isinstance(payload, dict):
            meta = payload.get("metadata")
            if isinstance(meta, dict) and isinstance(meta.get("replacement"), str):
                rep = meta["replacement"]
                if rep:
                    return rep
    except ValueError:
        pass
    match = REPLACEMENT_RE.search(text)
    return match.group(1) if match else None


def classify_probe(status: int, text: str) -> ProbeResult:
    """Map one probe response to alive / withdrawn / inconclusive."""
    if status == 200:
        try:
            payload = json.loads(text)
        except ValueError:
            return ProbeResult("alive", "HTTP 200")
        if isinstance(payload, dict) and payload.get("error") and not payload.get(
            "choices"
        ):
            return ProbeResult("inconclusive", f"HTTP 200 with error body: {_short(text)}")
        return ProbeResult("alive", "HTTP 200")
    if status == 410 or "modeldeprecated" in text.lower() or "has been deprecated" in text.lower():
        return ProbeResult(
            "withdrawn",
            f"HTTP {status} deprecated",
            replacement=_replacement(text),
        )
    if MODEL_NOT_FOUND_RE.search(text):
        return ProbeResult(
            "withdrawn",
            f"HTTP {status} model-not-found",
            replacement=_replacement(text),
        )
    if status in (401, 403):
        return ProbeResult("inconclusive", f"HTTP {status} auth", auth_failed=True)
    if status == 429:
        return ProbeResult("inconclusive", "HTTP 429 rate-limited")
    if status == 404:
        return ProbeResult("inconclusive", "HTTP 404 (route, not model)")
    if status >= 500:
        return ProbeResult("inconclusive", f"HTTP {status} server error")
    return ProbeResult("inconclusive", f"HTTP {status}: {_short(text)}")


def classify_model(
    in_catalog: bool | None, probe: ProbeResult | None
) -> tuple[str, bool]:
    """Combine both signals into a verdict; removable is True only for withdrawn."""
    if probe is not None and probe.kind == "withdrawn":
        return "withdrawn", True
    if probe is not None and probe.kind == "alive":
        if in_catalog is True:
            return "healthy", False
        if in_catalog is False:
            return "unlisted-alive", False
        return "alive", False
    if in_catalog is True:
        return "unverified", False
    if in_catalog is False:
        return "suspect", False
    return "unknown", False


def remove_models(manifest: dict, provider_id: str, model_ids: list[str]) -> list[str]:
    """Drop model ids from one provider; raise DefaultAtRisk if default would dangle."""
    default = manifest.get("model", {}).get("default")
    removing = set(model_ids)
    if default in removing:
        raise DefaultAtRisk(str(default))
    removed: list[str] = []
    for provider in manifest.get("model", {}).get("providers", []):
        if provider.get("id") != provider_id:
            continue
        kept = []
        for model in provider.get("models", []):
            if model.get("id") in removing:
                removed.append(model.get("id", ""))
            else:
                kept.append(model)
        provider["models"] = kept
    return removed


def _request(
    url: str,
    headers: dict[str, str],
    timeout: float,
    data: bytes | None = None,
) -> tuple[int, str]:
    req = urllib.request.Request(
        url, data=data, headers=headers, method="POST" if data is not None else "GET"
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode("utf-8", "replace")


def fetch_catalog(
    base_url: str, headers: dict[str, str], timeout: float, request=_request
) -> tuple[set[str] | None, str]:
    """Return (ids, note). ids is None when the catalog could not be read."""
    url = base_url.rstrip("/") + "/models"
    try:
        status, text = request(url, headers, timeout)
    except Exception as err:  # noqa: BLE001 - network errors become a note
        return None, f"catalog request failed: {err}"
    if status in (401, 403):
        return None, f"catalog requires auth (HTTP {status})"
    if status != 200:
        return None, f"catalog HTTP {status}"
    ids = parse_catalog(text)
    if ids is None:
        return None, "catalog response not parseable"
    return ids, ""


def probe_model(
    base_url: str,
    native_id: str,
    headers: dict[str, str],
    timeout: float,
    request=_request,
) -> ProbeResult:
    """POST a tiny chat-completions ping and classify the response."""
    url = base_url.rstrip("/") + "/chat/completions"
    payload = {
        "model": native_id,
        "messages": [{"role": "user", "content": "ping"}],
        "max_tokens": 8,
    }
    try:
        status, text = request(
            url, headers, timeout, data=json.dumps(payload).encode("utf-8")
        )
    except Exception as err:  # noqa: BLE001 - network errors become inconclusive
        return ProbeResult("inconclusive", f"probe request failed: {err}")
    result = classify_probe(status, text)
    if status == 400 and "max_tokens" in text:
        payload.pop("max_tokens")
        payload["max_completion_tokens"] = 8
        try:
            status, text = request(
                url, headers, timeout, data=json.dumps(payload).encode("utf-8")
            )
        except Exception as err:  # noqa: BLE001
            return ProbeResult("inconclusive", f"probe request failed: {err}")
        result = classify_probe(status, text)
    return result


def audit_provider(
    provider: dict,
    *,
    key: str | None,
    session_header: bool,
    timeout: float,
    probe_enabled: bool = True,
    request=_request,
) -> tuple[list[ModelResult], str, str]:
    """Audit one provider; returns (results, catalog_note, operational_note)."""
    base_url = provider.get("url")
    models = provider.get("models", [])
    if not base_url:
        return [], "no url configured", ""
    base_headers = {"User-Agent": USER_AGENT}
    catalog, catalog_note = fetch_catalog(base_url, base_headers, timeout, request)
    if catalog is None and key:
        catalog, catalog_note = fetch_catalog(
            base_url,
            {**base_headers, "Authorization": f"Bearer {key}"},
            timeout,
            request,
        )

    probe_headers = dict(base_headers)
    if key:
        probe_headers["Authorization"] = f"Bearer {key}"
    if session_header:
        probe_headers["x-opencode-session"] = str(uuid.uuid4())

    operational = ""
    auth_failed = False
    results: list[ModelResult] = []
    for model in models:
        model_id = str(model.get("id", ""))
        prefix = str(provider.get("id", "")) + "/"
        native_id = model_id[len(prefix):] if model_id.startswith(prefix) else model_id
        in_catalog = None if catalog is None else native_id in catalog

        probe: ProbeResult | None = None
        if not probe_enabled:
            probe = ProbeResult("skipped", "probe disabled")
        elif not key:
            probe = ProbeResult("skipped", "no API key")
        elif auth_failed:
            probe = ProbeResult("skipped", "aborted after auth failure")
        else:
            probe = probe_model(base_url, native_id, probe_headers, timeout, request)
            if probe.auth_failed:
                auth_failed = True
                operational = f"probe auth failed ({probe.detail})"
        verdict, removable = classify_model(in_catalog, probe)
        results.append(ModelResult(model_id, native_id, in_catalog, probe, verdict, removable))
    if catalog is None and not results:
        operational = operational or catalog_note
    if catalog is None and results and all(r.in_catalog is None for r in results):
        operational = operational or f"catalog unavailable: {catalog_note}"
    return results, catalog_note, operational


def select_providers(manifest: dict, args: argparse.Namespace) -> tuple[list[dict], str]:
    providers = manifest.get("model", {}).get("providers", [])
    if args.provider:
        wanted = list(dict.fromkeys(args.provider))
        by_id = {p.get("id"): p for p in providers}
        missing = [pid for pid in wanted if pid not in by_id]
        if missing:
            return [], f"unknown provider id(s): {', '.join(missing)}"
        return [by_id[pid] for pid in wanted], ""
    if args.all:
        return [p for p in providers if p.get("url")], ""
    return [p for p in providers if p.get("active") and p.get("url")], ""


def summarize(all_results: list[ModelResult]) -> dict[str, int]:
    summary = {"healthy": 0, "withdrawn": 0, "review": 0}
    for result in all_results:
        if result.verdict in OK_VERDICTS:
            summary["healthy"] += 1
        elif result.verdict == "withdrawn":
            summary["withdrawn"] += 1
        else:
            summary["review"] += 1
    return summary


def print_report(
    manifest_path: Path,
    audited: list[tuple[dict, list[ModelResult], str, str]],
    summary: dict[str, int],
    applied: dict[str, list[str]],
) -> None:
    print(f"audit: {manifest_path}")
    for provider, results, catalog_note, operational in audited:
        print(f"\nprovider {provider.get('id')} - {provider.get('url', '(no url)')}")
        if catalog_note:
            print(f"  catalog: {catalog_note}")
        if operational:
            print(f"  note: {operational}")
        for result in results:
            catalog_col = (
                "listed"
                if result.in_catalog is True
                else "absent"
                if result.in_catalog is False
                else "unknown"
            )
            if result.probe is None:
                probe_col = "-"
            elif result.probe.kind == "skipped":
                probe_col = f"skipped ({result.probe.detail})"
            else:
                probe_col = f"{result.probe.kind} ({result.probe.detail})"
            verdict_col = result.verdict.upper() if result.removable else result.verdict
            line = (
                f"  {result.model_id:<44} {catalog_col:<8} {probe_col:<44} {verdict_col}"
            )
            if result.probe and result.probe.replacement:
                line += f" -> use {result.probe.replacement}"
            print(line)
    print(
        f"\nsummary: {summary['healthy']} healthy, "
        f"{summary['withdrawn']} withdrawn, {summary['review']} review"
    )
    if applied:
        for provider_id, model_ids in applied.items():
            print(f"applied: removed {len(model_ids)} model(s) from {provider_id}:")
            for model_id in model_ids:
                print(f"  - {model_id}")
    elif summary["withdrawn"]:
        print("next: re-run with --apply to remove the withdrawn model(s)")


def build_json_report(
    manifest_path: Path,
    audited: list[tuple[dict, list[ModelResult], str, str]],
    summary: dict[str, int],
    applied: dict[str, list[str]],
) -> dict[str, Any]:
    return {
        "manifest": str(manifest_path),
        "providers": [
            {
                "id": provider.get("id"),
                "url": provider.get("url"),
                "catalogNote": catalog_note,
                "operationalNote": operational,
                "models": [
                    {
                        "id": result.model_id,
                        "nativeId": result.native_id,
                        "inCatalog": result.in_catalog,
                        "probe": (
                            None
                            if result.probe is None
                            else {
                                "kind": result.probe.kind,
                                "detail": result.probe.detail,
                                "replacement": result.probe.replacement,
                            }
                        ),
                        "verdict": result.verdict,
                        "removable": result.removable,
                    }
                    for result in results
                ],
            }
            for provider, results, catalog_note, operational in audited
        ],
        "summary": summary,
        "applied": applied,
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Empirically audit model-allowlist.json for stale/withdrawn models.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("Usage", 1)[-1],
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=None,
        help="path to model-allowlist.json (default: $COPILOT_HOME/model-allowlist.json)",
    )
    parser.add_argument(
        "--provider",
        action="append",
        default=[],
        metavar="ID",
        help="audit only this provider id (repeatable; may name an inactive provider)",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="audit every provider that declares a url, active or not",
    )
    parser.add_argument(
        "--key-env",
        action="append",
        metavar="NAME|ID=NAME",
        help="env var holding the API key; ID=NAME scopes it to one provider "
        "so --all can use each provider's own key (default: COPILOT_PROVIDER_API_KEY)",
    )
    parser.add_argument(
        "--no-probe",
        action="store_true",
        help="catalog check only (absence then stays review-only, never removable)",
    )
    parser.add_argument(
        "--no-session-header",
        action="store_true",
        help="do not send x-opencode-session (OpenCode Go probes will fail MissingSessionID)",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="remove confirmed-withdrawn models from the manifest",
    )
    parser.add_argument("--json", action="store_true", help="machine-readable report")
    parser.add_argument("--timeout", type=float, default=30.0, help="per-request seconds")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    manifest_path = args.manifest or default_manifest_path()
    if not manifest_path.is_file():
        print(f"error: manifest not found: {manifest_path}", file=sys.stderr)
        return 2
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except ValueError as err:
        print(f"error: manifest not parseable: {err}", file=sys.stderr)
        return 2

    providers, selection_error = select_providers(manifest, args)
    if selection_error:
        print(f"error: {selection_error}", file=sys.stderr)
        return 2
    if not providers:
        print("error: no providers selected (need a url; use --provider/--all)", file=sys.stderr)
        return 2

    audited: list[tuple[dict, list[ModelResult], str, str]] = []
    all_results: list[ModelResult] = []
    auth_failed = False
    for provider in providers:
        provider_id = str(provider.get("id", ""))
        key = resolve_key_env(args.key_env, provider_id)
        results, catalog_note, operational = audit_provider(
            provider,
            key=key,
            session_header=not args.no_session_header,
            timeout=args.timeout,
            probe_enabled=not args.no_probe,
        )
        if "auth failed" in operational:
            auth_failed = True
        audited.append((provider, results, catalog_note, operational))
        all_results.extend(results)

    summary = summarize(all_results)
    applied: dict[str, list[str]] = {}

    if args.apply:
        to_remove: dict[str, list[str]] = {}
        for provider, results, _, _ in audited:
            ids = [r.model_id for r in results if r.removable]
            if ids:
                to_remove[str(provider.get("id"))] = ids
        try:
            for provider_id, model_ids in to_remove.items():
                removed = remove_models(manifest, provider_id, model_ids)
                if removed:
                    applied[provider_id] = removed
        except DefaultAtRisk as err:
            print(
                f"error: refusing to apply - model.default ({err}) is among the "
                "withdrawn models; re-point model.default first",
                file=sys.stderr,
            )
            return 3
        if applied:
            manifest_path.write_text(
                json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )

    if args.json:
        print(json.dumps(build_json_report(manifest_path, audited, summary, applied), indent=2))
    else:
        print_report(manifest_path, audited, summary, applied)

    nothing_verifiable = bool(all_results) and all(
        r.verdict == "unknown" for r in all_results
    )
    if auth_failed or nothing_verifiable:
        return 2
    if summary["withdrawn"] and not applied:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
