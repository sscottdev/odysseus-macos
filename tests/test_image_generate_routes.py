"""POST /api/images/generate: gates, tool-input building, gallery entries."""
import uuid

from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import NullPool

import core.database as cdb
from core.database import GalleryImage
import routes.image_generate_routes as image_routes
import src.ai_interaction as ai_interaction
import src.settings as settings


def _client(monkeypatch, tmp_path, *, enabled=True, fail=None):
    engine = create_engine(f"sqlite:///{tmp_path / 'g.db'}", connect_args={"check_same_thread": False},
                           poolclass=NullPool)
    cdb.Base.metadata.create_all(engine)
    factory = sessionmaker(bind=engine, autoflush=False, autocommit=False)
    monkeypatch.setattr(image_routes, "SessionLocal", factory)
    monkeypatch.setenv("AUTH_ENABLED", "false")
    monkeypatch.setattr(settings, "get_setting", lambda k, d=None: enabled if k == "image_gen_enabled" else d)
    calls = []

    async def fake_generate(content, session_id=None, owner=None):
        calls.append((content, owner))
        if fail:
            return {"error": fail}
        new_id = str(uuid.uuid4())
        db = factory()
        db.add(GalleryImage(id=new_id, filename=f"{new_id[:8]}.png", prompt=content.split("\n")[0],
                            model="flux-dev", size="512x512", quality="medium", owner=owner))
        db.commit()
        db.close()
        return {"image_url": f"/api/generated-image/{new_id[:8]}.png", "image_id": new_id}

    monkeypatch.setattr(ai_interaction, "do_generate_image", fake_generate)
    app = FastAPI()
    app.include_router(image_routes.router)
    return TestClient(app), calls


def test_generates_n_images_and_returns_gallery_entries(monkeypatch, tmp_path):
    client, calls = _client(monkeypatch, tmp_path)
    r = client.post("/api/images/generate", json={
        "prompt": "a red\nfox", "model": "flux-dev", "size": "512x512", "quality": "high", "n": 2})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["error"] is None
    assert [img["prompt"] for img in body["images"]] == ["a red fox", "a red fox"]
    assert all(img["id"] and img["url"].startswith("/api/generated-image/") for img in body["images"])
    # Prompt newlines are collapsed so they can't shift the tool's line-based fields.
    assert calls == [("a red fox\nflux-dev\n512x512\nhigh", None)] * 2


def test_defaults_leave_model_size_quality_to_the_tool(monkeypatch, tmp_path):
    client, calls = _client(monkeypatch, tmp_path)
    assert client.post("/api/images/generate", json={"prompt": "cat"}).status_code == 200
    assert calls == [("cat\n\n\n", None)]


def test_rejects_bad_input(monkeypatch, tmp_path):
    client, calls = _client(monkeypatch, tmp_path)
    assert client.post("/api/images/generate", json={"prompt": "  "}).status_code == 400
    assert client.post("/api/images/generate", json={"prompt": "x", "size": "big"}).status_code == 400
    assert client.post("/api/images/generate", json={"prompt": "x", "quality": "ultra"}).status_code == 400
    assert client.post("/api/images/generate", json={"prompt": "x", "n": 9}).status_code == 422
    assert calls == []


def test_disabled_by_admin(monkeypatch, tmp_path):
    client, calls = _client(monkeypatch, tmp_path, enabled=False)
    r = client.post("/api/images/generate", json={"prompt": "cat"})
    assert r.status_code == 403 and calls == []


def test_tool_error_stops_early_and_surfaces(monkeypatch, tmp_path):
    client, calls = _client(monkeypatch, tmp_path, fail="No image model found.")
    r = client.post("/api/images/generate", json={"prompt": "cat", "n": 3})
    assert r.status_code == 502
    assert r.json()["detail"] == "No image model found."
    assert len(calls) == 1


def test_privilege_gate_is_applied():
    import inspect
    src = inspect.getsource(image_routes.generate_images)
    assert 'require_privilege(request, "can_generate_images")' in src
    assert "owner=user or None" in src
