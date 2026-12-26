"""Guardrails for the console-plan audit.

The console audit is what tells a plan removal apart from a gateway removal,
so its extractor and three-way join are pinned here against the real
server-rendered markup (including the data-model attribute that carries the
API id) and the verdict matrix that decides the exit code.

Run with: python3 -m pytest skills/copilot-byok/tests -q
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path

SKILL = Path(__file__).resolve().parents[1]
SCRIPT = SKILL / "scripts" / "audit-console.py"


def _load():
    spec = importlib.util.spec_from_file_location("audit_console", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


audit = _load()

# Verbatim server-rendered row from https://opencode.ai/console/go (2026-12-26).
REAL_ROW = (
    '<tr data-hk="0000000100000000000000000000a14a105b124" data-model="hy4-flash" '
    'data-layer="model-row" data-default-highlight="false" style=""><!--$-->'
    '<th data-hk="0000000100000000000000000000a14a105b1250" scope="row" tabindex="-1">'
    '<span class="console-go-models-name-line" style="">'
    '<span class="console-go-models-model-name" data-layer="model-name">Hy4.1 flash</span>'
    "<!--$--><!--/--></span></th><!--/--><td aria-hidden=\"true\"><div class=\"x\"></div></td></tr>"
)
REAL_ROW_HY4 = (
    '<tr data-model="hy4" data-layer="model-row"><th scope="row">'
    '<span data-layer="model-name">Hy4</span></th><td></td></tr>'
)


def test_extract_plan_rows_reads_data_model_id_and_name() -> None:
    rows = audit.extract_plan_rows(REAL_ROW + REAL_ROW_HY4)
    assert rows == [("hy4-flash", "Hy4.1 flash"), ("hy4", "Hy4")]


def test_extract_scope_rows_strips_tags_and_badges() -> None:
    html = (
        '<table><tr><th>Model</th></tr>'
        '<tr><th scope="row"><span>Grok 4.7</span><span>Limited regions</span></th></tr>'
        "</table>"
    )
    assert audit.extract_scope_rows(html) == ["Grok 4.7Limited regions"]


def test_gateway_map_extracts_ids_and_names() -> None:
    payload = json.dumps(
        {
            "object": "list",
            "data": [
                {"id": "hy4-flash", "name": "Hy4.1 flash"},
                {"id": "hy4", "name": "Hy4"},
            ],
        }
    )
    assert audit.gateway_map(payload) == {"hy4-flash": "Hy4.1 flash", "hy4": "Hy4"}


def test_evaluate_clean_three_way_join() -> None:
    result = audit.evaluate(
        ["hy4-flash"],
        {"hy4-flash": "Hy4.1 flash"},
        [("hy4-flash", "Hy4.1 flash")],
    )
    assert result["ok"] == ["hy4-flash"]
    assert result["findings"] == []
    assert result["info"] == []


def test_evaluate_flags_plan_and_gateway_gaps() -> None:
    result = audit.evaluate(
        ["a", "b", "c"],
        {"a": "A", "b": "B", "x": "X"},
        [("a", "A"), ("b", "B"), ("y", "Y")],
    )
    verdicts = {(f["verdict"], f["model"]) for f in result["findings"]}
    # c is in neither remote surface; y is promised by the plan but unserved
    assert ("missing_from_gateway", "c") in verdicts
    assert ("missing_from_console", "c") in verdicts
    assert ("console_only", "y") in verdicts
    assert ("missing_from_console", "b") not in verdicts
    # gateway extras are info, never findings
    assert {i["model"] for i in result["info"]} == {"x"}


def test_evaluate_name_drift_is_info_not_finding() -> None:
    result = audit.evaluate(
        ["hy4-flash"],
        {"hy4-flash": "Hy4.1 flash"},
        [("hy4-flash", "Hy4 flash")],
    )
    assert result["findings"] == []
    assert result["info"][0]["verdict"] == "name_drift"
    assert result["ok"] == ["hy4-flash"]


def test_evaluate_available_not_offered_is_info() -> None:
    result = audit.evaluate(
        ["hy4-flash"],
        {"hy4-flash": "Hy4.1 flash", "hy4": "Hy4"},
        [("hy4-flash", "Hy4.1 flash"), ("hy4", "Hy4")],
    )
    assert result["findings"] == []
    assert [(i["verdict"], i["model"]) for i in result["info"]] == [
        ("available_not_offered", "hy4")
    ]


def test_profile_dir_convention_uses_copilot_home(tmp_path) -> None:
    env = {"COPILOT_HOME": str(tmp_path), "USERPROFILE": str(tmp_path)}
    got = audit.profile_dir("commandcode", environ=env)
    assert got == tmp_path / "browser-profiles" / "commandcode"
    env.pop("COPILOT_HOME")
    got = audit.profile_dir("opencode-go", environ=env)
    assert got.parts[-2:] == ("browser-profiles", "opencode-go")


def test_playwright_cmd_wraps_windows_cmd_shims(monkeypatch) -> None:
    monkeypatch.setattr(
        audit.shutil, "which", lambda name: r"C:\npm\playwright-cli.cmd"
    )
    assert audit._playwright_cmd(["open"]) == [
        "cmd", "/c", r"C:\npm\playwright-cli.cmd", "open",
    ]
    monkeypatch.setattr(
        audit.shutil, "which", lambda name: "/usr/local/bin/playwright-cli"
    )
    assert audit._playwright_cmd(["open"]) == ["/usr/local/bin/playwright-cli", "open"]
    monkeypatch.setattr(audit.shutil, "which", lambda name: None)
    try:
        audit._playwright_cmd(["open"])
        raise AssertionError("expected FileNotFoundError")
    except FileNotFoundError:
        pass


def test_is_login_complete_requires_opencode_console_host() -> None:
    # back on the console -> done
    assert audit.is_login_complete("opencode.ai/console/go") is True
    assert audit.is_login_complete("https://opencode.ai/console/wrk_1/go") is True
    # mid-OAuth on other hosts -> wait (path has no '/login', host must decide)
    assert audit.is_login_complete("github.com/session") is False
    assert audit.is_login_complete("login.microsoftonline.com/common/oauth2") is False
    # still on opencode auth pages -> wait
    assert audit.is_login_complete("opencode.ai/console/login") is False
    assert audit.is_login_complete("opencode.ai/console/signup") is False
    assert audit.is_login_complete("opencode.ai/") is False


def test_result_value_extracts_playwright_cli_block() -> None:
    out = (
        '### Result\n'
        '"opencode.ai/console/go"\n'
        "### Ran Playwright code\n"
        "```js\nawait page.evaluate('...')\n```\n"
    )
    assert audit._result_value(out) == "opencode.ai/console/go"
    assert audit._result_value("no result block here") == ""


def test_audit_provider_end_to_end_with_fake_fetch() -> None:
    plan_html = REAL_ROW + REAL_ROW_HY4
    gateway_payload = json.dumps(
        {
            "data": [
                {"id": "hy4-flash", "name": "Hy4.1 flash"},
                {"id": "hy4", "name": "Hy4"},
            ]
        }
    )
    manifest = {
        "model": {
            "providers": [
                {
                    "id": "opencodego",
                    "url": "https://example.test/v1",
                    "models": [{"id": "opencodego/hy4-flash"}],
                }
            ]
        }
    }

    def fake_fetch(url: str) -> str:
        return gateway_payload if url.endswith("/models") else plan_html

    result = audit.audit_provider(
        "opencode-go", audit.CONSOLE_PROVIDERS["opencode-go"], manifest,
        fetch=fake_fetch,
    )
    assert result["plan_rows"] == 2
    assert result["gateway_models"] == 2
    assert result["ok"] == ["hy4-flash"]
    assert result["findings"] == []
    # hy4 is served and in-plan but unmanifested - info, not a finding
    assert [(i["verdict"], i["model"]) for i in result["info"]] == [
        ("available_not_offered", "hy4")
    ]
