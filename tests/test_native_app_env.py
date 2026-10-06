"""Env-var hooks the native macOS app relies on to run the backend from a
read-only bundle (data-dir .env, log dir, bundled site-packages, Keychain keys,
parent-death watchdog, unauthenticated /api/ready)."""

import ast
import os
import signal
import subprocess
import sys
import types
from pathlib import Path

import pytest
from cryptography.fernet import Fernet

ROOT = Path(__file__).resolve().parents[1]
APP_SRC = (ROOT / "app.py").read_text(encoding="utf-8")


def _run(code, env, cwd=ROOT):
    full_env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1", **env}
    return subprocess.run([sys.executable, "-c", code], env=full_env, cwd=cwd,
                          capture_output=True, text=True, check=True).stdout.strip()


def test_data_dir_env_file_loads_before_and_wins_over_default(tmp_path):
    data = tmp_path / "data"
    data.mkdir()
    (data / ".env").write_text("\ufeffWHO=data\n", encoding="utf-8")  # BOM tolerated
    (tmp_path / ".env").write_text("WHO=cwd\nONLY_CWD=yes\n", encoding="utf-8")
    marker = 'load_dotenv(encoding="utf-8-sig")\n'
    head = APP_SRC[: APP_SRC.index(marker) + len(marker)]
    code = f"import sys; sys.path.insert(0, {str(ROOT)!r})\n{head}\nprint(os.environ['WHO'], os.environ['ONLY_CWD'])"
    assert _run(code, {"ODYSSEUS_DATA_DIR": str(data)}, cwd=tmp_path) == "data yes"


def test_log_dir_override():
    code = "from src.constants import LOG_DIR, DATA_DIR; print(LOG_DIR); print(DATA_DIR)"
    assert _run(code, {"ODYSSEUS_LOG_DIR": "/tmp/ody-logs"}).splitlines()[0] == "/tmp/ody-logs"
    log_dir, data_dir = _run(code, {"ODYSSEUS_LOG_DIR": ""}).splitlines()
    assert log_dir == os.path.join(data_dir, "logs")


def test_bundled_site_packages_on_sys_path(tmp_path, monkeypatch):
    start = APP_SRC.index("# Bundled (read-only .app)")
    block = APP_SRC[start: APP_SRC.index("_root_logger = ", start)]
    monkeypatch.setattr(sys, "path", list(sys.path))
    monkeypatch.setenv("ODYSSEUS_BUNDLED", "1")
    exec(block, {"os": os, "sys": sys, "DATA_DIR": str(tmp_path)})
    assert sys.path[-1] == str(tmp_path / "site-packages")
    assert (tmp_path / "site-packages").is_dir()


async def test_pip_install_targets_data_dir_when_bundled(tmp_path, monkeypatch):
    from fastapi import FastAPI
    from starlette.testclient import TestClient
    import routes.shell_routes as shell_routes
    import src.constants

    calls = []

    async def fake_exec(*cmd, **_kw):
        calls.append(cmd)
        proc = types.SimpleNamespace(returncode=0)

        async def communicate():
            return b"ok", b""
        proc.communicate = communicate
        return proc

    monkeypatch.setattr(shell_routes, "_require_admin", lambda _r: None)
    monkeypatch.setattr(shell_routes.asyncio, "create_subprocess_exec", fake_exec)
    monkeypatch.setattr(src.constants, "DATA_DIR", str(tmp_path))
    app = FastAPI()
    app.include_router(shell_routes.setup_shell_routes())
    client = TestClient(app)

    monkeypatch.setenv("ODYSSEUS_BUNDLED", "1")
    assert client.post("/api/cookbook/packages/install", json={"pip": "hf_transfer"}).json()["ok"]
    monkeypatch.delenv("ODYSSEUS_BUNDLED")
    client.post("/api/cookbook/packages/install", json={"pip": "hf_transfer"})
    assert calls[0][-2:] == ("--target", str(tmp_path / "site-packages"))
    assert "--target" not in calls[1]


def test_app_key_env_override(tmp_path, monkeypatch):
    from src import secret_storage
    from src.api_key_manager import APIKeyManager

    key = Fernet.generate_key().decode()
    monkeypatch.setattr(secret_storage, "_KEY_PATH", tmp_path / ".app_key")
    monkeypatch.setattr(secret_storage, "_fernet", None)
    monkeypatch.setenv("ODYSSEUS_APP_KEY", key)
    monkeypatch.setenv("ODYSSEUS_API_KEY_KEY", key)
    assert secret_storage._load_or_create_key() == key.encode()
    mgr = APIKeyManager(str(tmp_path))
    assert mgr.decrypt_api_key(mgr.encrypt_api_key("sk-x")) == "sk-x"
    assert not (tmp_path / ".app_key").exists() and not (tmp_path / ".key").exists()

    monkeypatch.setenv("ODYSSEUS_APP_KEY", "not-a-fernet-key")
    monkeypatch.setenv("ODYSSEUS_API_KEY_KEY", "not-a-fernet-key")
    with pytest.raises(ValueError):
        secret_storage._load_or_create_key()
    with pytest.raises(ValueError):
        mgr.get_or_create_key()


async def test_parent_watchdog_sigterms_self_when_parent_dies():
    tree = ast.parse(APP_SRC)
    fn = next(n for n in tree.body if getattr(n, "name", "") == "_parent_watchdog")
    sent = []

    def kill(pid, sig):
        if sig == 0:
            raise ProcessLookupError
        sent.append((pid, sig))

    fake_os = types.SimpleNamespace(getppid=lambda: 42, getpid=lambda: 7, kill=kill)
    ns = {"os": fake_os, "asyncio": __import__("asyncio"), "signal": signal,
          "logger": types.SimpleNamespace(warning=lambda *a: None)}
    exec(compile(ast.Module(body=[fn], type_ignores=[]), "app.py", "exec"), ns)
    await ns["_parent_watchdog"](42, interval=0)
    assert sent == [(7, signal.SIGTERM)]


def test_ready_is_auth_exempt_and_leaks_no_paths_or_errors():
    from src.readiness import check_readiness

    block = APP_SRC[APP_SRC.index("AUTH_EXEMPT_EXACT = {"): APP_SRC.index("AUTH_EXEMPT_PREFIXES")]
    assert '"/api/ready"' in block
    checks = check_readiness()["checks"]
    assert all(set(c) <= {"ok", "local"} for c in checks.values()), checks
