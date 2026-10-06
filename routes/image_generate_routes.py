"""POST /api/images/generate — a REST front door to the agent's generate_image tool.

Generation, provider resolution and the gallery insert all stay in
``src.ai_interaction.do_generate_image``; this route only validates input,
applies the same gates as the chat image path, and returns gallery entries.
"""

import re
from typing import Optional

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

from core.database import GalleryImage, SessionLocal
from routes.gallery.gallery_helpers import _image_to_dict
from src.auth_helpers import require_privilege

_SIZE_RE = re.compile(r"^(auto|\d{2,5}x\d{2,5})$")
_QUALITIES = {"", "low", "medium", "high", "auto"}


class ImageGenerateRequest(BaseModel):
    prompt: str = Field(..., max_length=4000)
    model: str = Field("", max_length=300)  # "" = admin default / auto-detect
    size: str = ""                          # "" = 1024x1024
    quality: str = ""                       # "" = admin default
    n: int = Field(1, ge=1, le=4)


def _one_line(s: str) -> str:
    # The tool's input is line-based (prompt / model / size / quality), so a
    # newline inside a field would shift every field after it.
    return " ".join((s or "").split())


router = APIRouter()


@router.post("/api/images/generate")
async def generate_images(request: Request, req: ImageGenerateRequest):
    user = require_privilege(request, "can_generate_images")
    from src.settings import get_setting
    if not get_setting("image_gen_enabled", False):
        raise HTTPException(403, "Image generation is disabled by the administrator.")

    prompt, model = _one_line(req.prompt), _one_line(req.model)
    size, quality = _one_line(req.size).lower(), _one_line(req.quality).lower()
    if not prompt:
        raise HTTPException(400, "Prompt is required")
    if size and not _SIZE_RE.match(size):
        raise HTTPException(400, "Size must be WIDTHxHEIGHT or auto")
    if quality not in _QUALITIES:
        raise HTTPException(400, "Quality must be low, medium, high or auto")

    from src.ai_interaction import do_generate_image
    content = "\n".join([prompt, model, size, quality])
    results, error = [], None
    # ponytail: sequential, one provider call per image; batch n upstream if latency matters
    for _ in range(req.n):
        result = await do_generate_image(content, owner=user or None)
        if result.get("error"):
            error = result["error"]
            break  # the same failure would repeat n times
        results.append(result)
    if not results:
        raise HTTPException(502, error or "Image generation failed")

    ids = [r["image_id"] for r in results if r.get("image_id")]
    db = SessionLocal()
    try:
        rows = {img.id: img for img in db.query(GalleryImage).filter(GalleryImage.id.in_(ids)).all()} if ids else {}
    finally:
        db.close()

    images = []
    for r in results:
        row = rows.get(r.get("image_id") or "")
        # No row means the provider's URL could not be saved locally.
        images.append(_image_to_dict(row) if row else {
            "id": None, "url": r.get("image_url"), "prompt": r.get("image_prompt"),
            "model": r.get("image_model"), "size": r.get("image_size"), "quality": r.get("image_quality"),
        })
    return {"images": images, "error": error}
