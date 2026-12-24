#!/usr/bin/env python3
"""Repair Agents window sessions pinned to a withdrawn provider model.

Rewrites the retired model id to a registered replacement across:
  * Agent Host SQLite DB (chats_v2.provider_data)
  * Copilot CLI session events (session.resume / session.model_change)
  * VS Code chat state (memento/interactive-session, chat.ChatSessionStore.index)
  * VS Code global model configuration and chatLanguageModels.json

Historical tool, usage, and assistant message events are never rewritten.
"""

from __future__ import annotations

import argparse
import copy
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

UUID_RE = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)
CHAT_STATE_KEYS = ("memento/interactive-session", "chat.ChatSessionStore.index")
GLOBAL_CONFIG_KEY = "chat.modelConfiguration.panel.agent-host-copilotcli"
EVENT_TYPES = {"session.resume", "session.model_change"}


def make_backup_dir(tag: str = "repare-agent-host-session") -> Path:
    path = Path(tempfile.gettempdir()) / f"{tag}-{time.strftime('%Y%m%d-%H%M%S')}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def backup_file(path: Path, backups: Path, label: str) -> None:
    name = re.sub(r"[^A-Za-z0-9_.-]", "_", label)
    dest = backups / name
    shutil.copy2(path, dest)
    print(f"BACKUP {dest}")


def read_json(raw: Any) -> Any:
    return json.loads(raw if isinstance(raw, str) else raw.decode("utf-8"))


def as_stored(value: Any, original: Any) -> Any:
    return value.encode("utf-8") if isinstance(original, (bytes, bytearray)) else value


def dump_compact(obj: Any) -> str:
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def full_model_id(model: str, detected_provider: str | None = None) -> str:
    if "/" in model:
        return model
    provider = detected_provider or "opencodego"
    return f"{provider.rstrip('/')}/{model}"


def find_healthy_template(obj: Any, new_model: str) -> dict | None:
    found: dict | None = None

    def walk(node: Any) -> None:
        nonlocal found
        if found is not None:
            return
        if isinstance(node, dict):
            sm = node.get("selectedModel")
            if isinstance(sm, dict) and isinstance(sm.get("metadata"), dict):
                ident = str(sm.get("identifier") or "")
                mid = str(sm.get("metadata", {}).get("id") or "")
                if ident.endswith(":" + new_model) or mid == new_model or ident == new_model:
                    found = sm
                    return
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(obj)
    return found


def render_template(template: dict, old_model: str, new_model: str) -> dict:
    if template is None:
        return None
    result = copy.deepcopy(template)
    text = dump_compact(result)
    text = text.replace(old_model, new_model)
    return json.loads(text)


def matches_old_model(selected: dict, old_model: str) -> bool:
    values = [
        str(selected.get("identifier") or ""),
        str(selected.get("id") or ""),
        str(selected.get("family") or ""),
        str(selected.get("byokModelIdentifier") or ""),
    ]
    return any(v == old_model or v.endswith(":" + old_model) for v in values)


def update_chat_state(
    obj: Any,
    session_ids: set[str],
    old_model: str,
    new_model: str,
    thinking_level: str,
    template: dict | None = None,
) -> tuple[Any, int]:
    if template is None:
        template = find_healthy_template(obj, new_model)
    count = 0

    def walk(node: Any, key_path: str) -> None:
        nonlocal count
        hit = any(uid in key_path for uid in session_ids)
        if isinstance(node, dict):
            sm = node.get("selectedModel")
            if hit and isinstance(sm, dict) and matches_old_model(sm, old_model):
                replacement = render_template(template, old_model, new_model)
                if replacement is None:
                    replacement = json.loads(dump_compact(sm).replace(old_model, new_model))
                node["selectedModel"] = replacement
                if "modelConfiguration" in node:
                    node["modelConfiguration"] = {"thinkingLevel": thinking_level}
                count += 1
            for k, v in node.items():
                walk(v, key_path + "/" + str(k))
        elif isinstance(node, list):
            for i, v in enumerate(node):
                walk(v, key_path + "/" + str(i))

    walk(obj, "")
    return obj, count


def update_global_config(obj: dict, old_model: str, new_model: str, thinking_level: str) -> int:
    changes = 0
    old_key = "agent-host-copilotcli:" + old_model
    new_key = "agent-host-copilotcli:" + new_model
    if old_key in obj:
        del obj[old_key]
        changes += 1
    if new_key not in obj:
        obj[new_key] = {"thinkingLevel": thinking_level}
        changes += 1
    return changes


def update_chat_language_models(obj: Any, old_model: str, new_model: str, thinking_level: str) -> int:
    changes = 0
    for provider in obj if isinstance(obj, list) else []:
        if not isinstance(provider, dict) or provider.get("vendor") != "agent-host-copilotcli":
            continue
        settings = provider.setdefault("settings", {})
        if old_model in settings:
            del settings[old_model]
            changes += 1
        settings[new_model] = {"thinkingLevel": thinking_level}
        changes += 1
    return changes


def update_events(events_path: Path, old_model: str, new_model: str, backups: Path, dry_run: bool) -> int:
    changes = 0
    lines = events_path.read_text(encoding="utf-8", errors="surrogateescape").splitlines(keepends=True)
    updated: list[str] = []
    for line in lines:
        if old_model in line and EVENT_TYPES.intersection(re.findall(r'"type"\s*:\s*"([^"]+)"', line)):
            try:
                event = json.loads(line)
                if event.get("type") in EVENT_TYPES:
                    data = event.get("data") or {}
                    line_changed = 0
                    for field in ("selectedModel", "newModel", "previousModel"):
                        if data.get(field) == old_model:
                            data[field] = new_model
                            line_changed += 1
                    routing = data.get("providerRouting")
                    if isinstance(routing, dict) and routing.get("registeredModel") == old_model:
                        routing["registeredModel"] = new_model
                        line_changed += 1
                    if line_changed:
                        line = dump_compact(event) + ("\n" if line.endswith("\n") else "")
                        changes += line_changed
            except (json.JSONDecodeError, UnicodeError):
                pass
        updated.append(line)
    if changes and not dry_run:
        backup_file(events_path, backups, f"events__{events_path.parent.name}__events.jsonl")
        tmp = events_path.with_suffix(".jsonl.repair-tmp")
        with tmp.open("w", encoding="utf-8", newline="", errors="surrogateescape") as out:
            out.writelines(updated)
        os.replace(tmp, events_path)
    return changes


def discover_sessions(
    agent_host_db: Path,
    session_args: list[str],
    old_model: str,
) -> tuple[dict[str, dict[str, Any]], str | None]:
    """Return {session_uuid: {sdk_session_id, chat_uri, provider_data}} across all matching rows."""
    sessions: dict[str, dict[str, Any]] = {}
    detected_provider: str | None = None
    conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
    try:
        rows = conn.execute(
            "select owner_session_uri, chat_uri, provider_data from chats_v2 where provider_data like ?",
            (f"%{old_model}%",),
        ).fetchall()
        for owner, chat_uri, provider_data in rows:
            if not provider_data:
                continue
            try:
                pd = json.loads(provider_data)
            except json.JSONDecodeError:
                continue
            model_id = str((pd.get("model") or {}).get("id") or "")
            if model_id != old_model and not model_id.endswith("/" + old_model):
                continue
            if "/" in old_model:
                detected_provider = old_model.split("/", 1)[0]
            uid_match = UUID_RE.search(owner or "") or UUID_RE.search(chat_uri or "")
            if not uid_match:
                continue
            uid = uid_match.group(0).lower()
            sessions.setdefault(uid, {})
            if pd.get("sdkSessionId"):
                sessions[uid]["sdk_session_id"] = pd["sdkSessionId"]
                sessions[uid]["chat_uri"] = chat_uri
                sessions[uid]["provider_data"] = pd
    finally:
        conn.close()

    if session_args:
        requested = {UUID_RE.search(s).group(0).lower() for s in session_args if UUID_RE.search(s)}
        missing = requested - sessions.keys()
        if missing:
            raise SystemExit(f"No chats_v2 registration for session(s) with old model: {', '.join(sorted(missing))}")
        sessions = {uid: data for uid, data in sessions.items() if uid in requested}
    if not sessions:
        raise SystemExit(f"No sessions register the withdrawn model {old_model}")
    return sessions, detected_provider


def repair(
    copilot_home: Path,
    vscode_user_dir: Path,
    old_model: str,
    new_model: str,
    session_args: list[str],
    thinking_level: str = "high",
    dry_run: bool = False,
) -> None:
    agent_host_db = vscode_user_dir / "globalStorage" / "agent-host.db"
    if not agent_host_db.exists():
        raise SystemExit(f"Agent Host DB not found: {agent_host_db}")

    sessions, detected_provider = discover_sessions(agent_host_db, session_args, old_model)
    old_model = full_model_id(old_model, detected_provider)
    new_model = full_model_id(new_model, detected_provider)
    session_ids = set(sessions)
    backups = make_backup_dir()
    print(f"DRY RUN (no writes)" if dry_run else f"BACKUP_DIR {backups}")
    print(f"OLD_MODEL {old_model} -> NEW_MODEL {new_model} (thinkingLevel={thinking_level})")
    for uid, info in sorted(sessions.items()):
        print(f"TARGET session={uid} sdkSessionId={info.get('sdk_session_id')}")

    # 1. agent-host.db chats_v2.provider_data
    if not dry_run:
        for suffix in ("", "-wal", "-shm"):
            src = Path(str(agent_host_db) + suffix)
            if src.exists():
                backup_file(src, backups, f"agent-host__agent-host.db{suffix}")
    conn = sqlite3.connect(agent_host_db, isolation_level=None)
    try:
        conn.execute("BEGIN IMMEDIATE")
        changed = 0
        for uid, info in sessions.items():
            chat_uri = info.get("chat_uri")
            if not chat_uri:
                continue
            row = conn.execute(
                "select provider_data from chats_v2 where chat_uri=?", (chat_uri,)
            ).fetchone()
            if not row or not row[0]:
                continue
            pd = json.loads(row[0])
            model = pd.get("model")
            if isinstance(model, dict) and (model.get("id") == old_model or model.get("id", "").endswith("/" + old_model)):
                model["id"] = new_model
                if not dry_run:
                    conn.execute(
                        "update chats_v2 set provider_data=? where chat_uri=?",
                        (dump_compact(pd), chat_uri),
                    )
                changed += 1
                print(f"CHATS_V2 {uid} {chat_uri}")
        if not dry_run:
            conn.execute("COMMIT")
        else:
            conn.execute("ROLLBACK")
    finally:
        conn.close()
    # 2. CLI session events (authoritative resume/model_change only)
    for uid, info in sorted(sessions.items()):
        sdk = info.get("sdk_session_id")
        if not sdk:
            continue
        events = copilot_home / "session-state" / sdk / "events.jsonl"
        if events.exists():
            n = update_events(events, old_model, new_model, backups, dry_run)
            print(f"EVENTS {uid} {sdk} updated={n}")

    # 3. VS Code workspace chat state
    ws_root = vscode_user_dir / "workspaceStorage"
    ws_dbs = sorted(ws_root.glob("*/state.vscdb")) if ws_root.exists() else []
    template: dict | None = None
    for db in ws_dbs:
        conn = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True)
        try:
            for key in CHAT_STATE_KEYS:
                row = conn.execute("select value from ItemTable where key=?", (key,)).fetchone()
                if row:
                    template = find_healthy_template(read_json(row[0]), new_model)
                    if template:
                        break
            if template:
                break
        finally:
            conn.close()

    ws_changed = 0
    for db in ws_dbs:
        conn = sqlite3.connect(db, isolation_level=None)
        try:
            conn.execute("BEGIN IMMEDIATE")
            db_changes = 0
            for key in CHAT_STATE_KEYS:
                row = conn.execute("select value from ItemTable where key=?", (key,)).fetchone()
                if not row or old_model not in str(row[0]):
                    continue
                original = row[0]
                obj = read_json(original)
                updated, count = update_chat_state(obj, session_ids, old_model, new_model, thinking_level, template)
                if count:
                    if not dry_run:
                        conn.execute(
                            "update ItemTable set value=? where key=?",
                            (as_stored(dump_compact(updated), original), key),
                        )
                    db_changes += count
                    print(f"CHAT_STATE {db.parent.name} {key} updated={count}")
            if db_changes and not dry_run:
                conn.execute("COMMIT")
            else:
                conn.execute("ROLLBACK")
            ws_changed += db_changes
        finally:
            conn.close()
        if db_changes and not dry_run:
            backup_file(db, backups, f"workspaceStorage_{db.parent.name}__state.vscdb")

    # 4. Global model configuration
    global_db = vscode_user_dir / "globalStorage" / "state.vscdb"
    conn = sqlite3.connect(global_db, isolation_level=None)
    try:
        conn.execute("BEGIN IMMEDIATE")
        row = conn.execute("select value from ItemTable where key=?", (GLOBAL_CONFIG_KEY,)).fetchone()
        if row:
            original = row[0]
            obj = read_json(original)
            n = update_global_config(obj, old_model, new_model, thinking_level)
            if n:
                if not dry_run:
                    conn.execute(
                        "update ItemTable set value=? where key=?",
                        (as_stored(dump_compact(obj), original), GLOBAL_CONFIG_KEY),
                    )
                print(f"GLOBAL_CONFIG updated={n}")
        if not dry_run:
            conn.execute("COMMIT")
        else:
            conn.execute("ROLLBACK")
    finally:
        conn.close()
    if not dry_run:
        backup_file(global_db, backups, "globalStorage__state.vscdb")

    # 5. chatLanguageModels.json
    clm = vscode_user_dir / "chatLanguageModels.json"
    if clm.exists():
        obj = json.loads(clm.read_text(encoding="utf-8-sig"))
        n = update_chat_language_models(obj, old_model, new_model, thinking_level)
        if n:
            if not dry_run:
                backup_file(clm, backups, "chatLanguageModels.json")
                clm.write_text(json.dumps(obj, indent="\t", ensure_ascii=False), encoding="utf-8", newline="\r\n")
            print(f"CHAT_LANGUAGE_MODELS updated={n}")

    if dry_run:
        return

    # Verify integrity and authoritative registrations
    for db in (agent_host_db, global_db):
        conn = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True)
        result = conn.execute("pragma integrity_check").fetchone()[0]
        conn.close()
        print(f"INTEGRITY {db.name} {result}")
        if result != "ok":
            raise SystemExit(f"SQLite integrity check failed for {db}")

    target_chat_uris = [info["chat_uri"] for info in sessions.values() if info.get("chat_uri")]
    conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
    if target_chat_uris:
        placeholders = ",".join("?" for _ in target_chat_uris)
        remaining = conn.execute(
            f"select count(*) from chats_v2 where provider_data like ? and chat_uri in ({placeholders})",
            [f"%{old_model}%", *target_chat_uris],
        ).fetchone()[0]
    else:
        remaining = 0
    other_sessions = conn.execute(
        "select count(distinct owner_session_uri) from chats_v2 where provider_data like ?",
        (f"%{old_model}%",),
    ).fetchone()[0]
    conn.close()
    if remaining:
        raise SystemExit(f"{remaining} target chats_v2 rows still register {old_model}")
    if other_sessions:
        print(f"NOTE {other_sessions} other session(s) in agent-host.db still register {old_model} (out of scope)")
    print(f"VERDICT GREEN sessions={len(sessions)} chats_v2_updated={changed} chat_state_updated={ws_changed}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--session", action="append", default=[], help="AHP session UUID or link; repeatable. Omit with --all.")
    parser.add_argument("--all", action="store_true", help="Repair every session registering --old-model.")
    parser.add_argument("--old-model", required=True, help="Withdrawn model id, e.g. opencodego/subq-savant-1.4-free")
    parser.add_argument("--new-model", required=True, help="Registered replacement, e.g. opencodego/hy4-flash")
    parser.add_argument("--thinking-level", default="high", help="Thinking/reasoning level for the replacement (default: high)")
    parser.add_argument("--dry-run", action="store_true", help="Report planned changes without writing")
    parser.add_argument("--copilot-home", type=Path, default=Path(os.environ.get("COPILOT_HOME", Path.home() / ".copilot")))
    parser.add_argument(
        "--vscode-user-dir",
        type=Path,
        default=Path(os.environ.get("APPDATA", "")) / "Code - Insiders" / "User",
    )
    args = parser.parse_args()
    if not args.session and not args.all:
        parser.error("pass --session <uuid> (repeatable) or --all")
    repair(
        copilot_home=args.copilot_home,
        vscode_user_dir=args.vscode_user_dir,
        old_model=args.old_model,
        new_model=args.new_model,
        session_args=[] if args.all else args.session,
        thinking_level=args.thinking_level,
        dry_run=args.dry_run,
    )


if __name__ == "__main__":
    main()
