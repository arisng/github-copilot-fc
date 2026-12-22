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
  python3 validate-llm-providers.py [--path <file>] [--schema <file>]

Exit 0 when valid, 1 on any validation failure, 2 when the file is missing.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]


def default_manifest() -> Path:
    home = os.environ.get("COPILOT_HOME") or str(Path.home() / ".copilot")
    return Path(home) / "llm-providers.json"


def schema_candidates(explicit: str | None) -> list[Path]:
    if explicit:
        return [Path(explicit)]
    return [
        REPO / "schemas" / "llm-providers.schema.json",
        Path(__file__).resolve().parents[1] / "assets" / "llm-providers.schema.json",
    ]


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

    default = model.get("default")
    if default not in seen_models:
        errors.append(f"model.default '{default}' is not listed under any provider's models[]")
    elif default not in active_models:
        errors.append(f"model.default '{default}' points at an inactive provider")

    if not any(p.get("active") is True for p in providers):
        errors.append("no provider is active; set at least one provider active")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--path", default=None, help="manifest path (default $COPILOT_HOME/llm-providers.json)")
    parser.add_argument("--schema", default=None, help="schema path (default repo schema when available)")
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

    if failures:
        for msg in failures:
            print(f"[FAIL] {manifest}: {msg}")
        return 1
    print(f"[PASS] {manifest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
