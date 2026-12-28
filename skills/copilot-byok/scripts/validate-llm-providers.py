#!/usr/bin/env python3
"""Validate the machine-level LLM provider manifest.

Default target: $COPILOT_HOME/llm-providers.json (default ~/.copilot/llm-providers.json).
The manifest is owned by the copilot-byok skill; this script is the machine-side
validator, while scripts/workspace/validate-manifests.py validates the schema and
the shipped template.

Checks:
  1. JSON parses and validates against schemas/llm-providers.schema.json when
     the schema and the jsonschema package are available.
  2. Cross-field rules the schema cannot express:
     - model.default names a model listed under an ACTIVE provider
     - provider ids are unique
     - every model id starts with its provider id plus '/'
     - model ids are unique across the manifest

Usage:
  python3 validate-llm-providers.py [--path <file>] [--schema <file>] [--state-dir <dir>]

Exit 0 when valid, 1 on any validation failure, 2 when the file is missing.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import sys
from pathlib import Path

SKILL = Path(__file__).resolve().parents[1]
REPO = SKILL.parents[2]


def copilot_home() -> Path:
    return Path(os.environ.get("COPILOT_HOME") or (Path.home() / ".copilot"))


def default_manifest() -> Path:
    return copilot_home() / "llm-providers.json"


def schema_candidates(explicit: str | None) -> list[Path]:
    if explicit:
        return [Path(explicit)]
    candidates = [
        REPO / "schemas" / "llm-providers.schema.json",
        SKILL / "assets" / "llm-providers.schema.json",
    ]
    env_repo = os.environ.get("COPILOT_FC_REPO")
    if env_repo:
        candidates.insert(0, Path(env_repo) / "schemas" / "llm-providers.schema.json")
    return candidates


def load_schema(path: Path):
    try:
        import jsonschema
    except ImportError:
        return None, None
    try:
        schema = json.loads(path.read_text(encoding="utf-8-sig"))
        jsonschema.Draft202012Validator.check_schema(schema)
        return jsonschema.Draft202012Validator(schema), None
    except Exception as exc:  # noqa: BLE001 - report any schema load failure
        return None, str(exc)


def cross_field_errors(data: dict) -> list[str]:
    errors: list[str] = []
    model = data.get("model") or {}
    providers = model.get("providers") or []

    provider_ids = [p.get("id") for p in providers]
    duplicates = sorted({pid for pid in provider_ids if provider_ids.count(pid) > 1})
    if duplicates:
        errors.append(f"duplicate provider id(s): {', '.join(str(x) for x in duplicates)}")

    seen_models: dict[str, str] = {}
    active_models: set[str] = set()
    for provider in providers:
        pid = provider.get("id")
        active = provider.get("active") is True
        for entry in provider.get("models") or []:
            mid = entry.get("id")
            if not isinstance(mid, str):
                continue
            if not isinstance(pid, str) or not mid.startswith(f"{pid}/"):
                errors.append(f"model '{mid}' does not start with provider id '{pid}/'")
            if mid in seen_models:
                errors.append(f"duplicate model id '{mid}' in providers '{seen_models[mid]}' and '{pid}'")
            else:
                seen_models[mid] = str(pid)
            if active:
                active_models.add(mid)
            provider_api_type = provider.get("apiType")
            if provider_api_type is not None and entry.get("apiType") == provider_api_type:
                errors.append(
                    f"model '{mid}' repeats provider apiType '{provider_api_type}'; "
                    "omit the per-model override"
                )

    default = model.get("default")
    if default not in seen_models:
        errors.append(f"model.default '{default}' is not listed under any provider's models[]")
    elif default not in active_models:
        errors.append(f"model.default '{default}' points at an inactive provider")

    if not any(p.get("active") is True for p in providers):
        errors.append("no provider is active; set at least one provider active")

    return errors


def resolve_provider_id(selected: str, display_name: str | None, providers: list[dict]) -> str:
    """Map a harness-reported model id onto a declared active provider id.

    The harness emits `<provider>/<model>` for single-segment providers but
    `<vendor>/<provider display name>/<model>` for customendpoint providers
    (for example `customendpoint/Xiaomi MiMo Token Plan/mimo-v2.6-flash`), so
    the first segment is not always the manifest provider id. Resolution order:
    a declared active id that prefixes the model id, the slug the harness
    appends in parentheses to the display name, then the first segment.
    """
    active_ids = [
        p.get("id") for p in providers if p.get("active") is True and isinstance(p.get("id"), str)
    ]
    for pid in sorted(active_ids, key=len, reverse=True):
        if selected.startswith(f"{pid}/"):
            return pid
    if isinstance(display_name, str):
        match = re.search(r"\(([a-z0-9]+(?:-[a-z0-9]+)*)\)", display_name)
        if match is not None and match.group(1) in active_ids:
            return match.group(1)
    return selected.partition("/")[0]


def current_model_errors(data: dict, state_dir: Path) -> list[str]:
    """Warn when the current session's model is absent from an active provider."""
    errors: list[str] = []
    if not state_dir.is_dir():
        return errors
    helper = Path(__file__).resolve().parent / "current-session-model.py"
    if not helper.exists():
        return errors
    spec = importlib.util.spec_from_file_location("current_session_model", helper)
    if spec is None or spec.loader is None:
        return errors
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    try:
        latest_events_file = module.latest_events_file
        read_events = module.read_events
        session_model = module.session_model
    except AttributeError:
        return errors
    try:
        info = session_model(read_events(latest_events_file(state_dir)))
    except (FileNotFoundError, OSError):
        return errors
    selected = info.get("selectedModel")
    if not isinstance(selected, str) or "/" not in selected:
        return errors
    providers = (data.get("model") or {}).get("providers") or []
    provider_id = resolve_provider_id(selected, info.get("modelDisplayName"), providers)
    models = {
        entry.get("id")
        for provider in providers
        if provider.get("id") == provider_id and provider.get("active") is True
        for entry in (provider.get("models") or [])
    }
    tail = (
        selected[len(provider_id) + 1 :]
        if selected.startswith(f"{provider_id}/")
        else selected.rsplit("/", 1)[-1]
    )
    if f"{provider_id}/{tail}" not in models:
        errors.append(
            f"current session model '{selected}' is not listed under active provider '{provider_id}'"
        )
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--path", default=None, help="manifest path (default $COPILOT_HOME/llm-providers.json)")
    parser.add_argument("--schema", default=None, help="schema path (default repo schema when available)")
    parser.add_argument("--state-dir", default=None, help="session-state directory for current-model drift checks")
    args = parser.parse_args()

    manifest = Path(args.path) if args.path else default_manifest()
    if not manifest.exists():
        print(f"[FAIL] manifest not found: {manifest}")
        return 2

    try:
        data = json.loads(manifest.read_text(encoding="utf-8-sig"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"[FAIL] {manifest}: unreadable JSON: {exc}")
        return 1

    failures: list[str] = []
    schema_path = next((p for p in schema_candidates(args.schema) if p.exists()), None)
    validator = None
    if schema_path is not None:
        validator, schema_err = load_schema(schema_path)
        if schema_err:
            failures.append(f"schema {schema_path}: {schema_err}")
        elif validator is None:
            print(f"[WARN] jsonschema unavailable; running structural checks only (schema: {schema_path})")
        else:
            for err in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
                loc = "/".join(str(x) for x in err.absolute_path) or "<root>"
                failures.append(f"[{loc}] {err.message}")
    else:
        print("[WARN] schema not found; running structural checks only")

    failures.extend(cross_field_errors(data))
    state_dir = Path(args.state_dir) if args.state_dir else copilot_home() / "session-state"
    failures.extend(current_model_errors(data, state_dir))

    if failures:
        for msg in failures:
            print(f"[FAIL] {manifest}: {msg}")
        return 1
    print(f"[PASS] {manifest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
