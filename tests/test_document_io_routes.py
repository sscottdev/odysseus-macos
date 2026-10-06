"""Server-side document import/export (routes/document_io_routes.py) used by the
native macOS app, which has no browser-side mammoth/SheetJS/docx.js/html2pdf."""

import io
import tempfile
import uuid
import zipfile
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import NullPool
from starlette.datastructures import Headers, UploadFile

from tests.helpers.import_state import clear_fake_database_modules

clear_fake_database_modules()

import core.database as cdb
import routes.document_routes as droutes
import routes.document_io_routes as io_routes
from core.database import Document

_TMPDB = tempfile.NamedTemporaryFile(suffix=".db", delete=False)
_ENGINE = create_engine(f"sqlite:///{_TMPDB.name}", connect_args={"check_same_thread": False}, poolclass=NullPool)
cdb.Base.metadata.create_all(_ENGINE)
_TS = sessionmaker(bind=_ENGINE, autoflush=False, autocommit=False)


def _req(user="alice"):
    return SimpleNamespace(
        state=SimpleNamespace(current_user=user),
        app=SimpleNamespace(state=SimpleNamespace(auth_manager=None)),
        headers={}, client=None,
    )


@pytest.fixture
def routes(monkeypatch):
    monkeypatch.setattr(droutes, "SessionLocal", _TS)
    monkeypatch.setattr(io_routes, "SessionLocal", _TS)
    router = io_routes.setup_document_io_routes(droutes.setup_document_routes(MagicMock(), None))
    eps = {(m, r.path): r.endpoint for r in router.routes for m in r.methods}
    return eps[("POST", "/api/documents/import")], eps[("GET", "/api/documents/{doc_id}/export")]


def _upload(name, data):
    return UploadFile(io.BytesIO(data), filename=name, headers=Headers({}))


def _seed(content, language="markdown", owner="alice", title="Report"):
    doc_id = str(uuid.uuid4())
    db = _TS()
    db.add(Document(id=doc_id, title=title, language=language, current_content=content,
                    version_count=1, is_active=True, owner=owner))
    db.commit()
    db.close()
    return doc_id


# ------------------------------------------------------------ converters

def test_docx_roundtrip_keeps_headings_and_inline_marks():
    md = "# Title\n\nSome **bold** and *italic* text.\n\n## Section\n\nplain"
    back = io_routes.docx_to_markdown(io_routes.markdown_to_docx(md))
    assert "# Title" in back and "## Section" in back
    assert "**bold**" in back and "*italic*" in back and "plain" in back


def test_xlsx_roundtrip_keeps_cells():
    rows = [["name", "qty"], ["apple", "3"], ["pear, green", "10"]]
    sheets = io_routes.xlsx_to_csv_sheets(io_routes.rows_to_xlsx(rows, "Fruit"))
    assert sheets == [("Fruit", 'name,qty\napple,3\n"pear, green",10\n')]


def test_pdf_writer_produces_readable_pdf():
    from pypdf import PdfReader
    text = "# Heading\n" + "\n".join(f"line {i}" for i in range(120))
    reader = PdfReader(io.BytesIO(io_routes.text_to_pdf(text)))
    assert len(reader.pages) == 3
    first = reader.pages[0].extract_text()
    assert "Heading" in first and "line 0" in first
    assert "line 119" in reader.pages[2].extract_text()


def test_oversized_zip_member_is_rejected(monkeypatch):
    monkeypatch.setattr(io_routes, "MAX_XML_BYTES", 10)
    with pytest.raises(HTTPException) as e:
        io_routes.docx_to_markdown(io_routes.markdown_to_docx("hello world, long enough"))
    assert e.value.status_code == 413


# ------------------------------------------------------------ routes

@pytest.mark.asyncio
async def test_import_docx_creates_markdown_doc(routes):
    import_doc, _ = routes
    data = io_routes.markdown_to_docx("# Plan\n\nShip it")
    doc = await import_doc(_req(), file=_upload("plan.docx", data), session_id=None)
    assert doc["title"] == "plan" and doc["language"] == "markdown"
    assert doc["current_content"].startswith("# Plan") and "Ship it" in doc["current_content"]


@pytest.mark.asyncio
async def test_import_text_and_code_pick_language(routes):
    import_doc, _ = routes
    md = await import_doc(_req(), file=_upload("notes.md", b"# hi"), session_id=None)
    py = await import_doc(_req(), file=_upload("tool.py", b"print(1)\n"), session_id=None)
    txt = await import_doc(_req(), file=_upload("a.txt", "café".encode()), session_id=None)
    assert (md["language"], py["language"], txt["language"]) == ("markdown", "python", "text")
    assert txt["current_content"] == "café"


@pytest.mark.asyncio
async def test_import_xlsx_returns_first_sheet_and_all_ids(routes):
    import_doc, _ = routes
    doc = await import_doc(_req(), file=_upload("t.xlsx", io_routes.rows_to_xlsx([["a", "1"]])), session_id=None)
    assert doc["language"] == "csv" and doc["current_content"] == "a,1\n"
    assert doc["imported_ids"] == [doc["id"]]


@pytest.mark.asyncio
async def test_import_rejects_binary_and_legacy_formats(routes):
    import_doc, _ = routes
    for name, data in (("x.bin", b"\x00\x01\x02"), ("old.doc", b"whatever"), ("bad.docx", b"not a zip")):
        with pytest.raises(HTTPException) as e:
            await import_doc(_req(), file=_upload(name, data), session_id=None)
        assert e.value.status_code in (400, 415)


@pytest.mark.asyncio
async def test_export_formats_and_content_types(routes):
    _, export = routes
    doc_id = _seed("# Report\n\nBody **bold**")
    md = await export(_req(), doc_id, format="md")
    assert md.body == b"# Report\n\nBody **bold**"
    assert md.headers["content-disposition"] == 'attachment; filename="Report.md"'
    docx = await export(_req(), doc_id, format="docx")
    assert docx.media_type.endswith("wordprocessingml.document")
    assert "word/document.xml" in zipfile.ZipFile(io.BytesIO(docx.body)).namelist()
    pdf = await export(_req(), doc_id, format="pdf")
    assert pdf.body.startswith(b"%PDF") and pdf.media_type == "application/pdf"
    xlsx = await export(_req(), _seed("a,b\n1,2", language="csv", title="T"), format="xlsx")
    assert io_routes.xlsx_to_csv_sheets(xlsx.body)[0][1] == "a,b\n1,2\n"
    with pytest.raises(HTTPException) as e:
        await export(_req(), doc_id, format="exe")
    assert e.value.status_code == 400


@pytest.mark.asyncio
async def test_export_is_owner_scoped(routes):
    _, export = routes
    doc_id = _seed("secret", owner="bob")
    with pytest.raises(HTTPException) as e:
        await export(_req("alice"), doc_id, format="md")
    assert e.value.status_code == 404


@pytest.mark.asyncio
async def test_pdf_import_works_with_auth_disabled(monkeypatch, tmp_path):
    """require_privilege returns "" with auth off; the upload must still be found
    again by the import-pdf owner check (it 500'd with 'Saved PDF could not be located')."""
    import src.database as sdb
    from src.upload_handler import UploadHandler

    monkeypatch.setenv("AUTH_ENABLED", "false")
    monkeypatch.setattr(droutes, "SessionLocal", _TS)
    monkeypatch.setattr(io_routes, "SessionLocal", _TS)
    monkeypatch.setattr(sdb, "SessionLocal", _TS)
    handler = UploadHandler(str(tmp_path), str(tmp_path / "uploads"))
    router = io_routes.setup_document_io_routes(droutes.setup_document_routes(MagicMock(), handler))
    import_doc = next(r.endpoint for r in router.routes if r.path == "/api/documents/import")
    req = _req(None)
    req.client = SimpleNamespace(host="127.0.0.1")
    pdf = io_routes.text_to_pdf("# Brochure\n\nhello pdf")
    doc = await import_doc(req, file=_upload("brochure.pdf", pdf), session_id=None)
    assert doc["title"] == "brochure"
    assert 'pdf_source upload_id="' in doc["current_content"]
