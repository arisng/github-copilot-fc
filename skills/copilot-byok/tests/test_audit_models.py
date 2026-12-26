"""Guardrails for the empirical stale/withdrawn-model audit.

The audit is the only thing standing between a provider retiring a model and a
manifest that still offers it, so its verdict matrix is pinned here: catalog
absence alone must never be removable, a probe's 410 must be removable even
when the catalog still lists the id, and model.default must never dangle.

Run with: python3 -m pytest skills/copilot-byok/tests -q
"""

from __future__ import annotations

import importlib.util
from pathlib import Path

import pytest

SKILL = Path(__file__).resolve().parents[1]
SCRIPT = SKILL / "scripts" / "audit-models.py"


def _load():
    spec = importlib.util.spec_from_file_location("audit_models", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


audit = _load()

DEPRECATION_410 = (
    '{"type":"error","error":{"type":"ModelDeprecated",'
    '"message":"Model subq-savant-1.4-free has been deprecated. '
    'Use subq-savant-1.5 instead."},'
    '"metadata":{"model":"subq-savant-1.4-free","replacement":"subq-savant-1.5"}}'
)


def test_parse_catalog_openai_shape() -> None:
    assert audit.parse_catalog('{"object":"list","data":[{"id":"a"},{"id":"b"}]}') == {
        "a",
        "b",
    }


def test_parse_catalog_models_shape_and_garbage() -> None:
    assert audit.parse_catalog('{"models":[{"id":"x"}]}') == {"x"}
    assert audit.parse_catalog("<html>login</html>") is None
    assert audit.parse_catalog('{"data":[]}') is None


def test_classify_probe_verdicts() -> None:
    alive = audit.classify_probe(200, '{"choices":[{"index":0}]}')
    assert alive.kind == "alive"
    deprecated = audit.classify_probe(410, DEPRECATION_410)
    assert deprecated.kind == "withdrawn"
    assert deprecated.replacement == "subq-savant-1.5"
    not_found = audit.classify_probe(
        404, '{"error":{"code":"model_not_found","message":"The model z does not exist"}}'
    )
    assert not_found.kind == "withdrawn"
    # OpenCode Go words a dead id as a 400 server_error, not a 404
    not_included = audit.classify_probe(
        400,
        '{"error":{"type":"server_error",'
        '"message":"Model deepseek-v4-flash isn\'t included in OpenCode Go."}}',
    )
    assert not_included.kind == "withdrawn"
    assert audit.classify_probe(404, "<html>no route</html>").kind == "inconclusive"
    session = audit.classify_probe(
        400, '{"error":{"type":"MissingSessionID","message":"missing x-opencode-session"}}'
    )
    assert session.kind == "inconclusive"
    assert audit.classify_probe(401, "{}").auth_failed is True
    assert audit.classify_probe(429, "{}").kind == "inconclusive"
    assert audit.classify_probe(503, "oops").kind == "inconclusive"


def test_classify_model_matrix() -> None:
    alive = audit.ProbeResult("alive", "HTTP 200")
    withdrawn = audit.ProbeResult("withdrawn", "HTTP 410 deprecated")
    inconclusive = audit.ProbeResult("inconclusive", "HTTP 429")
    skipped = audit.ProbeResult("skipped", "no API key")
    # listed + alive -> healthy; absent + alive -> review, never removable
    assert audit.classify_model(True, alive) == ("healthy", False)
    assert audit.classify_model(False, alive) == ("unlisted-alive", False)
    # probe withdrawal wins even when the catalog still lists the id
    assert audit.classify_model(True, withdrawn) == ("withdrawn", True)
    assert audit.classify_model(False, withdrawn) == ("withdrawn", True)
    # everything else is review-only
    assert audit.classify_model(True, inconclusive) == ("unverified", False)
    assert audit.classify_model(False, inconclusive) == ("suspect", False)
    assert audit.classify_model(False, skipped) == ("suspect", False)
    assert audit.classify_model(True, skipped) == ("unverified", False)
    assert audit.classify_model(None, None) == ("unknown", False)


def manifest() -> dict:
    return {
        "schemaVersion": 1,
        "model": {
            "default": "p/live",
            "rule": "test",
            "providers": [
                {
                    "id": "p",
                    "models": [{"id": "p/live"}, {"id": "p/dead"}],
                },
                {
                    "id": "q",
                    "models": [{"id": "q/other"}],
                },
            ],
        },
    }


def test_remove_models_targets_one_provider() -> None:
    data = manifest()
    removed = audit.remove_models(data, "p", ["p/dead"])
    assert removed == ["p/dead"]
    assert [m["id"] for m in data["model"]["providers"][0]["models"]] == ["p/live"]
    assert data["model"]["providers"][1]["models"] == [{"id": "q/other"}]
    assert data["model"]["default"] == "p/live"


def test_remove_models_refuses_to_dangle_default() -> None:
    with pytest.raises(audit.DefaultAtRisk, match="p/live"):
        audit.remove_models(manifest(), "p", ["p/live"])


def test_audit_provider_end_to_end_with_fake_transport() -> None:
    provider = {
        "id": "opencodego",
        "url": "https://example.test/v1",
        "models": [
            {"id": "opencodego/alive-model"},
            {"id": "opencodego/dead-model"},
        ],
    }

    def fake_request(url, headers, timeout, data=None):
        if url.endswith("/models"):
            return 200, '{"object":"list","data":[{"id":"alive-model"}]}'
        assert data is not None
        model = data.decode("utf-8")
        if "dead-model" in model:
            return 410, DEPRECATION_410
        return 200, '{"choices":[{"index":0,"message":{"content":"pong"}}]}'

    results, catalog_note, operational = audit.audit_provider(
        provider,
        key="test-key",
        session_header=True,
        timeout=5,
        request=fake_request,
    )
    assert catalog_note == "" and operational == ""
    by_id = {r.model_id: r for r in results}
    assert by_id["opencodego/alive-model"].verdict == "healthy"
    assert by_id["opencodego/dead-model"].verdict == "withdrawn"
    assert by_id["opencodego/dead-model"].removable is True
    assert by_id["opencodego/dead-model"].probe.replacement == "subq-savant-1.5"


def test_audit_provider_without_key_never_removes() -> None:
    provider = {
        "id": "opencodego",
        "url": "https://example.test/v1",
        "models": [{"id": "opencodego/absent-model"}],
    }

    def fake_request(url, headers, timeout, data=None):
        return 200, '{"object":"list","data":[{"id":"something-else"}]}'

    results, _, _ = audit.audit_provider(
        provider,
        key=None,
        session_header=True,
        timeout=5,
        request=fake_request,
    )
    assert results[0].verdict == "suspect"
    assert results[0].removable is False


def test_resolve_key_env_scopes_and_falls_back() -> None:
    env = {
        "OPENCODE_API_KEY_WORK": "opencode-key",
        "COMMANDCODE_API_KEY": "commandcode-key",
        "COPILOT_PROVIDER_API_KEY": "generic-key",
    }
    scoped = ["opencodego=OPENCODE_API_KEY_WORK", "commandcode=COMMANDCODE_API_KEY"]
    assert audit.resolve_key_env(scoped, "opencodego", env) == "opencode-key"
    assert audit.resolve_key_env(scoped, "commandcode", env) == "commandcode-key"
    assert audit.resolve_key_env(None, "opencodego", env) == "generic-key"
    # an explicitly named-but-unset variable never falls back to another key
    assert (
        audit.resolve_key_env(["opencodego=MISSING_VAR"], "opencodego", env) is None
    )
    assert audit.resolve_key_env(["GLOBAL_KEY_SET"], "opencodego", {"GLOBAL_KEY_SET": "v"}) == "v"
