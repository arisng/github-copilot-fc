"""Tests for assets/serve.mjs: the prototype serve/stop helper contract.

Only the stop path runs here against a real python http.server on an ephemeral
port; the serve path is exercised by a repo's prototype workflow and sweep.
"""

import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

import pytest

HELPER = Path(__file__).resolve().parent.parent / "assets" / "serve.mjs"

pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is not on PATH")


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def _port_open(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.settimeout(0.5)
        return sock.connect_ex(("127.0.0.1", port)) == 0


def _run_helper(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["node", str(HELPER), *args],
        capture_output=True,
        text=True,
        timeout=60,
    )


def test_stop_on_a_free_port_is_idempotent():
    port = _free_port()
    result = _run_helper("--port", str(port), "--stop")
    assert result.returncode == 0, result.stderr
    assert f"No http.server is listening on port {port}." in result.stdout


def test_stop_kills_a_listening_http_server():
    port = _free_port()
    server = subprocess.Popen(
        [sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.time() + 15
        while time.time() < deadline and not _port_open(port):
            time.sleep(0.1)
        assert _port_open(port), "test http.server never started"

        result = _run_helper("--port", str(port), "--stop")
        assert result.returncode == 0, result.stderr
        assert f"Port {port} is free." in result.stdout
        assert not _port_open(port)
    finally:
        if server.poll() is None:
            server.kill()
        server.wait(timeout=10)
