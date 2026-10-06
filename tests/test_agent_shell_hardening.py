"""Agent shell env/path hardening and chat_stream JSON parity."""

import asyncio
import os
import sys
import time

import pytest

from routes.chat_routes import _json_form_fields
from src import tool_execution
from src.agent_tools import subprocess_tools


def test_agent_env_drops_secrets_and_overrides_home(monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "sk-secret")
    monkeypatch.setenv("ODYSSEUS_APP_KEY", "app-secret")
    monkeypatch.setenv("LC_ALL", "en_US.UTF-8")
    env = tool_execution.agent_subprocess_env()
    assert "OPENAI_API_KEY" not in env and "ODYSSEUS_APP_KEY" not in env
    assert env["LC_ALL"] == "en_US.UTF-8"
    assert env["PATH"] == os.environ["PATH"]
    assert env["HOME"] == tool_execution._AGENT_WORKDIR


@pytest.mark.asyncio
async def test_tmux_uses_private_socket_sandboxed_env_and_follows_cwd(monkeypatch):
    calls, sessions = [], set()

    async def fake_exec(*args, timeout=10, env=None):
        calls.append((args, env))
        if "new-session" in args:
            sessions.add(args[args.index("-s") + 1])
        if "has-session" in args:
            return "", "", 0 if args[-1] in sessions else 1
        return "", "", 0

    monkeypatch.setattr(subprocess_tools, "_run_exec", fake_exec)
    env = {"PATH": "/usr/bin", "HOME": "/ws/home"}
    await subprocess_tools._ensure_tmux_session("ody-agent-t", "/ws/a", env)

    new = next(a for a, _ in calls if "new-session" in a)
    assert new[:5] == ("tmux", "-L", "odysseus", "-f", "/dev/null")
    assert new[new.index("-c") + 1] == "/ws/a"
    assert "env" in new and "-i" in new and "HOME=/ws/home" in new
    assert next(e for a, e in calls if "new-session" in a) == env
    assert all(a[:3] == ("tmux", "-L", "odysseus") for a, _ in calls)

    calls.clear()
    await subprocess_tools._ensure_tmux_session("ody-agent-t", "/ws/b", env)
    assert any("cd -- /ws/b" in a for a, _ in calls)


@pytest.mark.asyncio
@pytest.mark.skipif(sys.platform == "win32", reason="process groups are POSIX")
async def test_bash_timeout_kills_child_processes(monkeypatch, tmp_path):
    pidfile = tmp_path / "child.pid"
    monkeypatch.setattr(subprocess_tools, "DEFAULT_BASH_TIMEOUT", 1)
    monkeypatch.setattr("src.tool_execution.agent_cwd", lambda: str(tmp_path))
    result = await subprocess_tools.BashTool().execute(
        f"sleep 30 & echo $! > {pidfile}; wait",
        {"subproc_env": tool_execution.agent_subprocess_env(), "session_id": None},
    )
    assert result["exit_code"] == 124
    child = int(pidfile.read_text())
    deadline = time.time() + 3
    while time.time() < deadline:
        try:
            os.kill(child, 0)
        except ProcessLookupError:
            break
        await asyncio.sleep(0.05)
    else:
        os.kill(child, 9)
        pytest.fail("timed-out bash left its child running")


@pytest.mark.parametrize("path", [
    "/Users/u/Library/Keychains/login.keychain-db",
    "/Users/u/Library/Cookies/Cookies.binarycookies",
    "/Users/u/Library/Mail/V10",
    "/Users/u/Library/Messages/chat.db",
    "/Users/u/Library/Safari/History.db",
    "/Users/u/.aws/credentials",
    "/Users/u/.kube/config",
    "/Users/u/.config/gh/hosts.yml",
    "/Users/u/.docker/config.json",
    "/Users/u/.npmrc",
    "/Users/u/.pypirc",
])
def test_macos_credential_paths_are_sensitive(path):
    assert tool_execution._is_sensitive_path(path)


def test_similar_but_harmless_paths_are_not_sensitive():
    assert not tool_execution._is_sensitive_path("/Users/u/Projects/mail/config.json")
    assert not tool_execution._is_sensitive_path("/Users/u/Library/Mobile Documents/notes.txt")


def test_vet_workspace_refuses_home_and_library(monkeypatch, tmp_path):
    (tmp_path / "Library").mkdir()
    (tmp_path / "proj").mkdir()
    monkeypatch.setenv("HOME", str(tmp_path))
    assert tool_execution.vet_workspace(str(tmp_path)) is None
    assert tool_execution.vet_workspace(str(tmp_path / "Library")) is None
    assert tool_execution.vet_workspace(str(tmp_path / "proj")) == os.path.realpath(tmp_path / "proj")


def test_chat_stream_json_fields_read_like_form_fields():
    fields = _json_form_fields({
        "mode": "agent", "use_web": True, "incognito": False, "preset_id": 7,
        "workspace": "/w", "active_doc_id": "d1", "attachments": ["a"],
    })
    assert fields == {
        "mode": "agent", "use_web": "true", "incognito": "false", "preset_id": "7",
        "workspace": "/w", "active_doc_id": "d1",
    }
