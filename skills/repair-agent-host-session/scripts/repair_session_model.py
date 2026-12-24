#!/usr/bin/env python3
"""Repair Agents window sessions pinned to a withdrawn provider model.

Rewrites the retired model id to a registered replacement across every chat and
mirror of the target sessions:
  * Agent Host SQLite DB (chats_v2, session_chats, chat_row_mirror,
    session_state_values, and legacy metadata mirrors)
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
MIRROR_TABLES = (
    ("session_chats", "provider_data", "session_uri"),
    ("chat_row_mirror", "base", "session_uri"),
    ("session_state_values", "value", "session_uri"),
)


def make_backup_dir(tag: str = "repair-agent-host-session") -> Path:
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


def bare_model_id(model: str) -> str:
    return model.rsplit("/", 1)[-1]


def has_table(conn: sqlite3.Connection, table: str) -> bool:
    return (
        conn.execute(
            "select 1 from sqlite_master where type='table' and name=?", (table,)
        ).fetchone()
        is not None
    )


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


def render_template(template: dict, old_model: str, new_model: str) -> dict | None:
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


def stale_authoritative_events(events_path: Path, old_model: str) -> int:
    stale = 0
    for line in events_path.read_text(encoding="utf-8", errors="surrogateescape").splitlines():
        if old_model not in line:
            continue
        try:
            event = json.loads(line)
        except (json.JSONDecodeError, UnicodeError):
            continue
        if event.get("type") not in EVENT_TYPES:
            continue
        data = event.get("data") or {}
        for field in ("selectedModel", "newModel", "previousModel"):
            if data.get(field) == old_model:
                stale += 1
        routing = data.get("providerRouting")
        if isinstance(routing, dict) and routing.get("registeredModel") == old_model:
            stale += 1
    return stale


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
    """Return {session_uuid: {"chats": [...]}} for every chat registering old_model."""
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
            sessions.setdefault(uid, {"chats": []})["chats"].append(
                {
                    "chat_uri": chat_uri,
                    "sdk_session_id": pd.get("sdkSessionId"),
                    "provider_data": pd,
                }
            )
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


def update_chats_v2(conn: sqlite3.Connection, sessions: dict[str, dict[str, Any]], old_model: str, new_model: str, dry_run: bool) -> int:
    changed = 0
    for uid, info in sessions.items():
        for chat in info["chats"]:
            chat_uri = chat["chat_uri"]
            row = conn.execute("select provider_data from chats_v2 where chat_uri=?", (chat_uri,)).fetchone()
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
    return changed


def primary_key_columns(conn: sqlite3.Connection, table: str) -> list[str]:
    return [
        row[1]
        for row in sorted(
            (r for r in conn.execute(f"pragma table_info({table})") if r[5]),
            key=lambda r: r[5],
        )
    ]


def update_mirrors(
    conn: sqlite3.Connection,
    session_ids: set[str],
    old_model: str,
    new_model: str,
    dry_run: bool,
) -> int:
    """Rewrite target-scoped mirror/draft rows that cache the retired model id."""
    if not session_ids:
        return 0
    uid_params = [f"%{uid}%" for uid in sorted(session_ids)]
    stale = "%" + old_model + "%"
    bare = bare_model_id(old_model)
    bare_like = "%" + bare + "%"
    changed = 0

    def write_row(table: str, pk_cols: list[str], row: tuple[Any, ...], col: str, value: Any) -> None:
        if not dry_run:
            where = " and ".join(f"{name}=?" for name in pk_cols)
            conn.execute(
                f"update {table} set {col}=? where {where}",
                [value, *row[:len(pk_cols)]],
            )

    for table, col, owner_col in (MIRROR_TABLES[:2]):
        if not has_table(conn, table):
            continue
        pk_cols = primary_key_columns(conn, table)
        owner_like = "(" + " or ".join(f"{owner_col} like ?" for _ in session_ids) + ")"
        rows = conn.execute(
            f"select {', '.join(pk_cols)}, {owner_col}, {col} from {table} where {owner_like} "
            + f"and ({col} like ? or {col} like ?)",
            [*uid_params, stale, bare_like],
        ).fetchall()
        for row in rows:
            owner, raw = row[len(pk_cols)], row[len(pk_cols) + 1]
            try:
                obj = read_json(raw)
            except (json.JSONDecodeError, UnicodeError):
                continue
            model = obj.get("model") if isinstance(obj, dict) else None
            if not isinstance(model, dict) or model.get("id") not in (old_model, bare):
                continue
            model["id"] = new_model
            write_row(table, pk_cols, row, col, dump_compact(obj))
            changed += 1
            print(f"MIRROR {table} {owner} updated=1")

    table, col, owner_col = MIRROR_TABLES[2]
    if has_table(conn, table):
        pk_cols = primary_key_columns(conn, table)
        owner_like = "(" + " or ".join(f"{owner_col} like ?" for _ in session_ids) + ")"
        rows = conn.execute(
            f"select {', '.join(pk_cols)}, {owner_col}, {col} from {table} where {owner_like} and {col} like ?",
            [*uid_params, stale],
        ).fetchall()
        for row in rows:
            owner, raw = row[len(pk_cols)], row[len(pk_cols) + 1]
            original = read_json(raw)
            text = raw.decode("utf-8") if isinstance(raw, (bytes, bytearray)) else raw
            updated = text.replace(old_model, new_model)
            if updated == text:
                continue
            write_row(table, pk_cols, row, col, as_stored(updated, original))
            changed += 1
            print(f"MIRROR {table} {owner} updated=1")

    if has_table(conn, "metadata"):
        pk_cols = primary_key_columns(conn, "metadata")
        key_like = "(" + " or ".join("key like ?" for _ in session_ids) + ")"
        rows = conn.execute(
            f"select {', '.join(pk_cols)}, value from metadata where {key_like} and value like ?",
            [*uid_params, stale],
        ).fetchall()
        for row in rows:
            key, raw = row[0], row[len(pk_cols)]
            original = read_json(raw)
            text = raw.decode("utf-8") if isinstance(raw, (bytes, bytearray)) else raw
            updated = text.replace(old_model, new_model)
            if updated == text:
                continue
            write_row("metadata", pk_cols, row, "value", as_stored(updated, original))
            changed += 1
            print(f"MIRROR metadata {key} updated=1")
    return changed


def stale_counts(conn: sqlite3.Connection, session_ids: set[str], old_model: str) -> dict[str, int]:
    """Count remaining old-model registrations for target sessions across every store."""
    counts: dict[str, int] = {}
    if not session_ids:
        return counts
    uid_like = " or ".join("?" for _ in session_ids)
    uid_params = [f"%{uid}%" for uid in sorted(session_ids)]
    stale = "%" + old_model + "%"
    bare_like = "%" + bare_model_id(old_model) + "%"

    def count(table: str, where: str, params: list[Any]) -> int:
        if not has_table(conn, table):
            return 0
        return conn.execute(f"select count(*) from {table} where {where}", params).fetchone()[0]

    counts["chats_v2"] = count(
        "chats_v2", f"(owner_session_uri like {uid_like}) and provider_data like ?", [*uid_params, stale]
    )
    for table, col, owner_col in MIRROR_TABLES:
        pattern = f"({col} like ? or {col} like ?)" if table == "chat_row_mirror" else f"{col} like ?"
        params = [*uid_params, stale] + ([bare_like] if table == "chat_row_mirror" else [])
        counts[table] = count(table, f"({owner_col} like {uid_like}) and {pattern}", params)
    counts["metadata"] = count(
        "metadata", f"(key like {uid_like}) and value like ?", [*uid_params, stale]
    )
    return counts


def target_sdk_paths(copilot_home: Path, agent_host_db: Path, session_ids: set[str]) -> dict[str, Path]:
    conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
    sdks: set[str] = set()
    try:
        owner_like = " or ".join("?" for _ in sorted(session_ids))
        params = [f"%{uid}%" for uid in sorted(session_ids)]
        for (pd,) in conn.execute(
            f"select provider_data from chats_v2 where (owner_session_uri like {owner_like}) "
            "and provider_data is not null",
            params,
        ):
            sdk = json.loads(pd).get("sdkSessionId")
            if sdk:
                sdks.add(sdk)
    finally:
        conn.close()
    return {
        sdk: copilot_home / "session-state" / sdk / "events.jsonl"
        for sdk in sorted(sdks)
    }


def repair(
    copilot_home: Path,
    vscode_user_dir: Path,
    old_model: str,
    new_model: str,
    session_args: list[str],
    thinking_level: str = "high",
    dry_run: bool = False,
    all_sessions: bool = False,
) -> None:
    agent_host_db = vscode_user_dir / "globalStorage" / "agent-host.db"
    if not agent_host_db.exists():
        raise SystemExit(f"Agent Host DB not found: {agent_host_db}")

    sessions, detected_provider = discover_sessions(
        agent_host_db, [] if all_sessions else session_args, old_model
    )
    old_model = full_model_id(old_model, detected_provider)
    new_model = full_model_id(new_model, detected_provider)
    session_ids = set(sessions)
    backups = make_backup_dir()
    print("DRY RUN (no writes)" if dry_run else f"BACKUP_DIR {backups}")
    print(f"OLD_MODEL {old_model} -> NEW_MODEL {new_model} (thinkingLevel={thinking_level})")
    for uid, info in sorted(sessions.items()):
        sdks = sorted({c.get("sdk_session_id") for c in info["chats"] if c.get("sdk_session_id")})
        print(f"TARGET session={uid} chats={len(info['chats'])} sdks={','.join(sdks)}")

    # 1. agent-host.db chats_v2.provider_data and mirror/draft caches
    if not dry_run:
        for suffix in ("", "-wal", "-shm"):
            src = Path(str(agent_host_db) + suffix)
            if src.exists():
                backup_file(src, backups, f"agent-host__agent-host.db{suffix}")
    conn = sqlite3.connect(agent_host_db, isolation_level=None)
    try:
        conn.execute("BEGIN IMMEDIATE")
        changed = update_chats_v2(conn, sessions, old_model, new_model, dry_run)
        mirrors_changed = update_mirrors(conn, session_ids, old_model, new_model, dry_run)
        if not dry_run:
            conn.execute("COMMIT")
        else:
            conn.execute("ROLLBACK")
    finally:
        conn.close()
    print(f"CHATS_V2 sessions={len(sessions)} updated={changed} MIRRORS updated={mirrors_changed}")

    # 2. CLI session events for every SDK owned by the target sessions
    events_total = 0
    for sdk, events in target_sdk_paths(copilot_home, agent_host_db, session_ids).items():
        if events.exists():
            n = update_events(events, old_model, new_model, backups, dry_run)
            events_total += n
            print(f"EVENTS sdk={sdk} updated={n}")
    print(f"EVENTS total_updated={events_total}")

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

    # Verify integrity and that no target registration still carries old_model
    for db in (agent_host_db, global_db):
        conn = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True)
        result = conn.execute("pragma integrity_check").fetchone()[0]
        conn.close()
        print(f"INTEGRITY {db.name} {result}")
        if result != "ok":
            raise SystemExit(f"SQLite integrity check failed for {db}")

    conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
    remaining = stale_counts(conn, session_ids, old_model)
    other_sessions = conn.execute(
        "select count(distinct owner_session_uri) from chats_v2 where provider_data like ?",
        (f"%{old_model}%",),
    ).fetchone()[0]
    conn.close()
    for store, count in remaining.items():
        print(f"REMAINING {store} {count}")
        if count:
            raise SystemExit(f"{count} {store} row(s) for target session(s) still register {old_model}")
    for sdk, events in target_sdk_paths(copilot_home, agent_host_db, session_ids).items():
        if events.exists():
            stale = stale_authoritative_events(events, old_model)
            if stale:
                raise SystemExit(f"{stale} authoritative event field(s) in {sdk} still register {old_model}")
    if other_sessions:
        print(f"NOTE {other_sessions} other session(s) in agent-host.db still register {old_model} (out of scope)")
    print(
        f"VERDICT GREEN sessions={len(sessions)} chats_v2_updated={changed} "
        f"mirrors_updated={mirrors_changed} events_updated={events_total} chat_state_updated={ws_changed}"
    )


def inspect_mode(
    copilot_home: Path,
    vscode_user_dir: Path,
    old_model: str,
    session_args: list[str],
    all_sessions: bool,
) -> int:
    """Read-only diagnostic: report every chat, SDK, and mirror for target sessions."""
    agent_host_db = vscode_user_dir / "globalStorage" / "agent-host.db"
    if not agent_host_db.exists():
        raise SystemExit(f"Agent Host DB not found: {agent_host_db}")
    requested = {UUID_RE.search(s).group(0).lower() for s in session_args if UUID_RE.search(s)}
    if requested:
        session_ids = requested
    elif all_sessions:
        conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
        session_ids = {
            UUID_RE.search(row[0]).group(0).lower()
            for row in conn.execute("select distinct owner_session_uri from chats_v2")
            if UUID_RE.search(row[0] or "")
        }
        conn.close()
    else:
        raise SystemExit("pass --session <uuid> (repeatable) or --all")

    conn = sqlite3.connect(f"file:{agent_host_db.as_posix()}?mode=ro", uri=True)
    print(f"INSPECT old_model={old_model} sessions={len(session_ids)}")
    for uid in sorted(session_ids):
        chats = conn.execute(
            "select chat_uri, provider_data from chats_v2 where owner_session_uri like ?",
            (f"%{uid}%",),
        ).fetchall()
        sdks = set()
        for _, pd in chats:
            if pd:
                sdk = json.loads(pd).get("sdkSessionId")
                if sdk:
                    sdks.add(sdk)
        print(f"SESSION {uid} chats={len(chats)} sdks={','.join(sorted(sdks))}")
    counts = stale_counts(conn, session_ids, old_model)
    for store, count in counts.items():
        print(f"INSPECT {store} stale={count}")
    conn.close()
    total_stale = sum(counts.values())
    for sdk, events in target_sdk_paths(copilot_home, agent_host_db, session_ids).items():
        stale = stale_authoritative_events(events, old_model) if events.exists() else 0
        total_stale += stale
        print(f"INSPECT events {sdk} exists={events.exists()} stale={stale}")
    if total_stale:
        print(f"VERDICT RED stale={total_stale}")
        return 1
    print("VERDICT GREEN stale=0")
    return 0


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--session", action="append", default=[], help="AHP session UUID or link; repeatable. Omit with --all.")
    parser.add_argument("--all", action="store_true", help="Target every session registering --old-model (or every session with --inspect).")
    parser.add_argument("--old-model", required=True, help="Withdrawn model id, e.g. opencodego/subq-savant-1.4-free")
    parser.add_argument("--new-model", help="Registered replacement, e.g. opencodego/hy4-flash (required unless --inspect)")
    parser.add_argument("--thinking-level", default="high", help="Thinking/reasoning level for the replacement (default: high)")
    parser.add_argument("--dry-run", action="store_true", help="Report planned changes without writing")
    parser.add_argument("--inspect", action="store_true", help="Read-only report of target chats, SDKs, and remaining stale references")
    parser.add_argument("--copilot-home", type=Path, default=Path(os.environ.get("COPILOT_HOME", Path.home() / ".copilot")))
    parser.add_argument(
        "--vscode-user-dir",
        type=Path,
        default=Path(os.environ.get("APPDATA", "")) / "Code - Insiders" / "User",
    )
    args = parser.parse_args()
    if not args.session and not args.all:
        parser.error("pass --session <uuid> (repeatable) or --all")
    if args.inspect:
        raise SystemExit(
            inspect_mode(
                copilot_home=args.copilot_home,
                vscode_user_dir=args.vscode_user_dir,
                old_model=full_model_id(args.old_model),
                session_args=args.session,
                all_sessions=args.all,
            )
        )
    if not args.new_model:
        parser.error("--new-model is required unless --inspect")
    repair(
        copilot_home=args.copilot_home,
        vscode_user_dir=args.vscode_user_dir,
        old_model=args.old_model,
        new_model=args.new_model,
        session_args=args.session,
        thinking_level=args.thinking_level,
        dry_run=args.dry_run,
        all_sessions=args.all,
    )


if __name__ == "__main__":
    main()
