"""Focused tests for repair_session_model on synthetic VS Code / CLI state."""

from __future__ import annotations

import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import repair_session_model as rsm  # noqa: E402

OLD = "opencodego/subq-savant-1.4-free"
NEW = "opencodego/hy4-flash"
UID = "df4150bf-72d2-4a13-ad44-99fe811be3fb"
SDK = "98ba5018-6be6-49ac-8a24-8b11e4a2424d"
CHAT_URI = f"ahp-chat://default/Y29waWxvdGNsaTov{UID}"


def selected_model(model_id: str) -> dict:
    return {
        "identifier": "agent-host-copilotcli:" + model_id,
        "metadata": {
            "name": "Hy4.1 flash" if model_id == NEW else "SubQ Savant 1.4 Free",
            "id": model_id,
            "family": model_id,
            "byokModelIdentifier": model_id,
            "vendor": "agent-host-copilotcli",
            "configurationSchema": {"type": "object"},
        },
    }


class RepairSessionModelTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.copilot = self.root / "copilot"
        self.vscode = self.root / "Code - Insiders" / "User"
        self.backups = []
        self._seed()

    def tearDown(self) -> None:
        import shutil

        self.tmp.cleanup()

    def _seed(self) -> None:
        (self.vscode / "globalStorage").mkdir(parents=True)
        (self.vscode / "workspaceStorage" / "3ab8f8c6").mkdir(parents=True)
        (self.copilot / "session-state" / SDK).mkdir(parents=True)

        ah = self.vscode / "globalStorage" / "agent-host.db"
        c = sqlite3.connect(ah)
        c.execute(
            "create table chats_v2 (chat_uri text primary key, owner_session_uri text, "
            "provider_data text, metadata_hash text)"
        )
        c.execute(
            "insert into chats_v2 values (?, ?, ?, ?)",
            (
                CHAT_URI,
                f"copilotcli:/{UID}",
                json.dumps({"sdkSessionId": SDK, "model": {"id": OLD, "config": {"thinkingLevel": "high"}}}, separators=(",", ":")),
                "deadbeef",
            ),
        )
        other_uid = "11111111-1111-1111-1111-111111111111"
        c.execute(
            "insert into chats_v2 values (?, ?, ?, ?)",
            (
                f"ahp-chat://default/Y29waWxvdGNsaTov{other_uid}",
                f"copilotcli:/{other_uid}",
                json.dumps({"sdkSessionId": "22222222-2222-2222-2222-222222222222", "model": {"id": OLD, "config": {"thinkingLevel": "high"}}}, separators=(",", ":")),
                "cafebabe",
            ),
        )
        c.commit()
        c.close()

        events = self.copilot / "session-state" / SDK / "events.jsonl"
        rows = [
            {"type": "session.start", "data": {"sessionId": SDK}},
            {"type": "session.resume", "data": {"selectedModel": OLD, "providerRouting": {"registeredModel": OLD}}},
            {"type": "session.model_change", "data": {"newModel": OLD, "previousModel": OLD}},
            {"type": "tool.execution_complete", "data": {"toolCallId": "t1", "model": "subq-savant-1.4-free"}},
        ]
        events.write_text("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows), encoding="utf-8")

        global_db = self.vscode / "globalStorage" / "state.vscdb"
        c = sqlite3.connect(global_db)
        c.execute("create table ItemTable (key text unique, value blob)")
        c.execute(
            "insert into ItemTable values (?, ?)",
            (rsm.GLOBAL_CONFIG_KEY, json.dumps({"agent-host-copilotcli:" + OLD: {"thinkingLevel": "high"}})),
        )
        c.commit()
        c.close()

        active_key = f"copilot:local-agent-host:agent-host-copilotcli:/{UID}"
        index_key = f"agent-host-copilotcli:/{UID}"
        healthy_key = "agent-host-copilotcli:/11111111-1111-1111-1111-111111111111"
        state = {
            "$id": "root",
            active_key: [
                {"inputText": "Continue WIP", "selectedModel": selected_model(OLD), "modelConfiguration": {"thinkingLevel": "high"}},
                {"inputText": "/feature-loop-coding", "selectedModel": selected_model(OLD)},
            ],
        }
        index = {
            "version": 1,
            "entries": {
                index_key: {"title": "Broken", "inputState": {"selectedModel": selected_model(OLD)}},
                index_key + "#f57899c0": {"title": "Nested", "inputState": {"selectedModel": selected_model(OLD)}},
                healthy_key: {"title": "Healthy", "inputState": {"selectedModel": selected_model(NEW)}},
            },
        }
        ws_db = self.vscode / "workspaceStorage" / "3ab8f8c6" / "state.vscdb"
        c = sqlite3.connect(ws_db)
        c.execute("create table ItemTable (key text unique, value blob)")
        for key, obj in (("memento/interactive-session", state), ("chat.ChatSessionStore.index", index)):
            c.execute("insert into ItemTable values (?, ?)", (key, json.dumps(obj, separators=(",", ":"))))
        c.commit()
        c.close()

        clm = self.vscode / "chatLanguageModels.json"
        clm.write_text(
            json.dumps([{"name": "Copilot", "vendor": "agent-host-copilotcli", "settings": {OLD: {"thinkingLevel": "high"}}}], indent="\t"),
            encoding="utf-8",
        )

    def _run(self, dry_run: bool = False) -> str:
        import io
        from contextlib import redirect_stdout

        out = io.StringIO()
        with redirect_stdout(out):
            rsm.repair(
                copilot_home=self.copilot,
                vscode_user_dir=self.vscode,
                old_model=OLD,
                new_model=NEW,
                session_args=[UID],
                thinking_level="high",
                dry_run=dry_run,
            )
        return out.getvalue()

    def _db_value(self, db: Path, key: str) -> str:
        c = sqlite3.connect(db)
        try:
            raw = c.execute("select value from ItemTable where key=?", (key,)).fetchone()[0]
            return raw if isinstance(raw, str) else raw.decode("utf-8")
        finally:
            c.close()

    def test_dry_run_leaves_state_untouched(self) -> None:
        events = self.copilot / "session-state" / SDK / "events.jsonl"
        before = events.read_bytes()
        out = self._run(dry_run=True)
        self.assertIn("DRY RUN (no writes)", out)
        self.assertEqual(before, events.read_bytes())
        c = sqlite3.connect(self.vscode / "globalStorage" / "agent-host.db")
        try:
            pd = c.execute("select provider_data from chats_v2").fetchone()[0]
        finally:
            c.close()
        self.assertIn(OLD, pd)

    def test_repair_updates_authoritative_state_and_preserves_history(self) -> None:
        out = self._run()
        self.assertIn("VERDICT GREEN", out)
        self.assertIn("BACKUP_DIR", out)
        self.assertIn("integrity agent-host.db ok", out.lower())

        c = sqlite3.connect(self.vscode / "globalStorage" / "agent-host.db")
        try:
            pd, h = c.execute("select provider_data, metadata_hash from chats_v2 where chat_uri=?", (CHAT_URI,)).fetchone()
            untouched = c.execute(
                "select provider_data from chats_v2 where owner_session_uri like '%11111111-1111-1111-1111-111111111111%'"
            ).fetchone()[0]
        finally:
            c.close()
        self.assertEqual(json.loads(pd)["model"]["id"], NEW)
        self.assertEqual(h, "deadbeef")
        self.assertEqual(json.loads(untouched)["model"]["id"], OLD)

        events = (self.copilot / "session-state" / SDK / "events.jsonl").read_text(encoding="utf-8")
        parsed = [json.loads(line) for line in events.splitlines()]
        self.assertEqual(parsed[1]["data"]["selectedModel"], NEW)
        self.assertEqual(parsed[1]["data"]["providerRouting"]["registeredModel"], NEW)
        self.assertEqual(parsed[2]["data"]["newModel"], NEW)
        self.assertEqual(parsed[2]["data"]["previousModel"], NEW)
        self.assertEqual(parsed[3]["data"]["model"], "subq-savant-1.4-free")

        ws = self.vscode / "workspaceStorage" / "3ab8f8c6" / "state.vscdb"
        memento = json.loads(self._db_value(ws, "memento/interactive-session"))
        entry = memento[f"copilot:local-agent-host:agent-host-copilotcli:/{UID}"]
        self.assertEqual(entry[0]["selectedModel"]["identifier"], "agent-host-copilotcli:" + NEW)
        self.assertEqual(entry[0]["selectedModel"]["metadata"]["name"], "Hy4.1 flash")
        self.assertEqual(entry[1]["selectedModel"]["identifier"], "agent-host-copilotcli:" + NEW)

        index = json.loads(self._db_value(ws, "chat.ChatSessionStore.index"))
        for key in index["entries"]:
            if UID in key:
                self.assertEqual(index["entries"][key]["inputState"]["selectedModel"]["identifier"], "agent-host-copilotcli:" + NEW)

        glob = json.loads(self._db_value(self.vscode / "globalStorage" / "state.vscdb", rsm.GLOBAL_CONFIG_KEY))
        self.assertNotIn("agent-host-copilotcli:" + OLD, glob)
        self.assertEqual(glob["agent-host-copilotcli:" + NEW], {"thinkingLevel": "high"})

        clm = json.loads((self.vscode / "chatLanguageModels.json").read_text(encoding="utf-8"))
        settings = clm[0]["settings"]
        self.assertNotIn(OLD, settings)
        self.assertEqual(settings[NEW], {"thinkingLevel": "high"})


if __name__ == "__main__":
    unittest.main()
