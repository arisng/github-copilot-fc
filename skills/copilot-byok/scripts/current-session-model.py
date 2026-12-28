#!/usr/bin/env python3
"""Print the model selected in the current Copilot Agents window session.

Reads the session's events.jsonl under $COPILOT_HOME/session-state (default
~/.copilot/session-state), preferring session.start.selectedModel and falling
back to the latest session.usage_record.usage.model. Telemetry fields such as
apiEndpoint and reasoningEffort are reported for identification only; they are
not manifest configuration values.

Usage
  python3 current-session-model.py
  python3 current-session-model.py --state-dir path/to/session-state
  python3 current-session-model.py --json
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Any


def default_state_dir() -> Path:
    home = os.environ.get("COPILOT_HOME") or str(Path.home() / ".copilot")
    return Path(home) / "session-state"


def read_events(path: Path) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8-sig") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(event, dict):
                events.append(event)
    return events


def latest_events_file(state_dir: Path) -> Path:
    files = list(state_dir.glob("*/events.jsonl"))
    if not files:
        raise FileNotFoundError(f"no events.jsonl under {state_dir}")
    return max(files, key=lambda p: p.stat().st_mtime)


def session_model(events: list[dict[str, Any]]) -> dict[str, Any]:
    selected: str | None = None
    registered: str | None = None
    usage: dict[str, Any] = {}

    for event in events:
        event_type = event.get("type")
        data = event.get("data")
        if not isinstance(data, dict):
            continue
        if event_type == "session.start":
            if isinstance(data.get("selectedModel"), str):
                selected = data["selectedModel"]
            routing = data.get("providerRouting")
            if isinstance(routing, dict) and isinstance(routing.get("registeredModel"), str):
                registered = routing["registeredModel"]
        elif event_type == "session.usage_record":
            record = data.get("usage")
            if isinstance(record, dict) and isinstance(record.get("model"), str):
                usage = record

    model_id = selected or registered or (usage.get("model") if isinstance(usage.get("model"), str) else None)
    if not model_id:
        return {}
    return {
        "selectedModel": model_id,
        "registeredModel": registered,
        "nativeModel": usage.get("model"),
        "modelDisplayName": usage.get("modelDisplayName"),
        "apiEndpoint": usage.get("apiEndpoint"),
        "reasoningEffort": usage.get("reasoningEffort"),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, default=None, help="session-state directory")
    parser.add_argument("--json", action="store_true", help="emit JSON instead of one line per field")
    args = parser.parse_args()

    state_dir = args.state_dir or default_state_dir()
    try:
        events_file = latest_events_file(state_dir)
    except FileNotFoundError as exc:
        print(f"[FAIL] {exc}", file=sys.stderr)
        return 2

    result = session_model(read_events(events_file))
    if not result:
        print(f"[FAIL] no model recorded in {events_file}", file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        for key, value in result.items():
            if value is not None:
                print(f"{key}: {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
