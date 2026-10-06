"""Server-side document import/export for clients without the web's JS libs.

The web app converts files in the browser (mammoth + SheetJS on import,
docx.js + html2pdf on export). The native app needs the same conversions
server-side:

  POST /api/documents/import            multipart `file` (+ optional `session_id`)
  GET  /api/documents/{doc_id}/export   ?format=md|docx|pdf|xlsx

Conversions are stdlib-only (zipfile + ElementTree): DOCX/XLSX are zipped XML,
and the PDF writer emits plain Helvetica text pages. Fidelity matches the web
(documentLibrary.js htmlToMarkdown / sheet_to_csv; document.js exportAsDocx).
"""

import csv
import io
import logging
import os
import re
import zipfile
from typing import Any, Dict, List, Optional
from xml.etree import ElementTree as ET
from xml.sax.saxutils import escape

from fastapi import APIRouter, File, Form, HTTPException, Query, Request, UploadFile
from fastapi.responses import Response

from core.database import Document, SessionLocal
from src.auth_helpers import get_current_user
from routes.document_helpers import DocumentCreate, _verify_doc_owner

logger = logging.getLogger(__name__)

MAX_IMPORT_BYTES = 25 * 1024 * 1024
MAX_XML_BYTES = 64 * 1024 * 1024  # per zip member, guards against zip bombs

# documentLibrary.js libraryImportFiles EXT_TO_LANG ('' = plain text)
EXT_TO_LANG = {
    ".py": "python", ".js": "javascript", ".ts": "typescript", ".html": "html", ".htm": "html",
    ".css": "css", ".md": "markdown", ".markdown": "markdown", ".json": "json", ".yml": "yaml",
    ".yaml": "yaml", ".sh": "bash", ".bash": "bash", ".sql": "sql", ".rs": "rust", ".go": "go",
    ".java": "java", ".c": "c", ".cpp": "cpp", ".h": "c", ".hpp": "cpp", ".rb": "ruby",
    ".php": "php", ".xml": "xml", ".toml": "toml", ".ini": "ini", ".txt": "", ".log": "",
    ".cfg": "ini", ".conf": "ini", ".env": "", ".jsx": "javascript", ".tsx": "typescript",
    ".vue": "html", ".svelte": "html", ".scss": "css", ".sass": "css", ".less": "css",
    ".csv": "csv", ".tsv": "csv",
}

# document.js exportDocument extMap
LANG_TO_EXT = {
    "javascript": ".js", "python": ".py", "html": ".html", "css": ".css", "markdown": ".md",
    "json": ".json", "yaml": ".yml", "bash": ".sh", "sql": ".sql", "rust": ".rs", "go": ".go",
    "java": ".java", "c": ".c", "cpp": ".cpp", "csharp": ".cs", "typescript": ".ts", "ruby": ".rb",
    "php": ".php", "text": ".txt", "xml": ".xml", "toml": ".toml", "ini": ".ini", "csv": ".csv",
}

W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
S = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
PR = "{http://schemas.openxmlformats.org/package/2006/relationships}"


def _zip_xml(zf: zipfile.ZipFile, name: str) -> Optional[ET.Element]:
    try:
        info = zf.getinfo(name)
    except KeyError:
        return None
    if info.file_size > MAX_XML_BYTES:
        raise HTTPException(413, f"{name} is too large")
    return ET.fromstring(zf.read(info))


# ---------------------------------------------------------------- DOCX -> markdown

def docx_to_markdown(data: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(data)) as zf:
        root = _zip_xml(zf, "word/document.xml")
    if root is None:
        raise HTTPException(400, "Not a Word document")
    body = root.find(f"{W}body")
    out: List[str] = []
    ordinal = 0
    for el in (body if body is not None else []):
        if el.tag == f"{W}p":
            line, ordinal = _docx_paragraph(el, ordinal)
            out.append(line)
        elif el.tag == f"{W}tbl":
            ordinal = 0
            rows = [["".join(t.text or "" for t in tc.iter(f"{W}t")).strip().replace("|", "\\|")
                     for tc in tr.findall(f"{W}tc")] for tr in el.findall(f"{W}tr")]
            for i, cells in enumerate(rows):
                out.append("| " + " | ".join(cells) + " |")
                if i == 0:
                    out.append("| " + " | ".join("---" for _ in cells) + " |")
            out.append("")
    md = "\n".join(out)
    return re.sub(r"\n{3,}", "\n\n", md).strip()


def _docx_paragraph(p: ET.Element, ordinal: int):
    style = ""
    ps = p.find(f"{W}pPr/{W}pStyle")
    if ps is not None:
        style = ps.get(f"{W}val", "")
    is_list = p.find(f"{W}pPr/{W}numPr") is not None or style.lower().startswith("list")
    text = ""
    for node in p:
        if node.tag == f"{W}r":
            text += _docx_run(node)
        elif node.tag == f"{W}hyperlink":
            inner = "".join(_docx_run(r) for r in node.findall(f"{W}r"))
            text += inner  # link targets live in rels; keep the text like mammoth's plain runs
    m = re.match(r"(?i)heading\s*([1-6])$", style)
    level = int(m.group(1)) if m else (1 if style.lower() == "title" else 0)
    if level and text.strip():
        return "\n" + "#" * level + " " + text.strip() + "\n", 0
    if is_list and text.strip():
        numbered = "number" in style.lower()
        ordinal = ordinal + 1 if numbered else 0
        return (f"{ordinal}. " if numbered else "- ") + text.strip(), ordinal
    return "\n" + text + "\n", 0


def _docx_run(r: ET.Element) -> str:
    text = ""
    for node in r:
        if node.tag == f"{W}t":
            text += node.text or ""
        elif node.tag == f"{W}tab":
            text += "\t"
        elif node.tag in (f"{W}br", f"{W}cr"):
            text += "\n"
    if not text.strip():
        return text
    bold = r.find(f"{W}rPr/{W}b") is not None and r.find(f"{W}rPr/{W}b").get(f"{W}val", "true") not in ("0", "false")
    ital = r.find(f"{W}rPr/{W}i") is not None and r.find(f"{W}rPr/{W}i").get(f"{W}val", "true") not in ("0", "false")
    if bold:
        text = f"**{text}**"
    if ital:
        text = f"*{text}*"
    return text


# ---------------------------------------------------------------- XLSX -> CSV sheets

def _col_index(ref: str) -> int:
    n = 0
    for ch in re.match(r"[A-Z]+", ref or "A").group(0):
        n = n * 26 + ord(ch) - 64
    return n - 1


def xlsx_to_csv_sheets(data: bytes) -> List[tuple]:
    """[(sheet name, csv text)] in workbook order."""
    with zipfile.ZipFile(io.BytesIO(data)) as zf:
        wb = _zip_xml(zf, "xl/workbook.xml")
        if wb is None:
            raise HTTPException(400, "Not an Excel workbook")
        rels = _zip_xml(zf, "xl/_rels/workbook.xml.rels")
        targets = {r.get("Id"): r.get("Target", "") for r in (rels if rels is not None else [])}
        shared: List[str] = []
        sst = _zip_xml(zf, "xl/sharedStrings.xml")
        if sst is not None:
            shared = ["".join(t.text or "" for t in si.iter(f"{S}t")) for si in sst.findall(f"{S}si")]
        out = []
        for sheet in wb.iter(f"{S}sheet"):
            target = targets.get(sheet.get(f"{R}id"), "")
            path = target.lstrip("/") if target.startswith("/") else "xl/" + target
            root = _zip_xml(zf, path)
            if root is None:
                continue
            rows: List[List[str]] = []
            for row in root.iter(f"{S}row"):
                cells: Dict[int, str] = {}
                for c in row.findall(f"{S}c"):
                    t = c.get("t", "")
                    v = c.find(f"{S}v")
                    if t == "s" and v is not None:
                        val = shared[int(v.text)] if v.text and int(v.text) < len(shared) else ""
                    elif t == "inlineStr":
                        val = "".join(x.text or "" for x in c.iter(f"{S}t"))
                    elif t == "b" and v is not None:
                        val = "TRUE" if v.text == "1" else "FALSE"
                    else:
                        val = (v.text or "") if v is not None else ""
                    cells[_col_index(c.get("r", ""))] = val
                if cells:
                    rows.append([cells.get(i, "") for i in range(max(cells) + 1)])
            buf = io.StringIO()
            csv.writer(buf, lineterminator="\n").writerows(rows)
            out.append((sheet.get("name", "Sheet"), buf.getvalue()))
        return out


# ---------------------------------------------------------------- export writers

_INLINE = re.compile(r"(\*\*[^*]+\*\*|\*[^*]+\*)")


def markdown_to_docx(text: str) -> bytes:
    """document.js exportAsDocx: '#'..'###' headings, **bold** and *italic* runs."""
    paras = []
    for line in text.split("\n"):
        m = re.match(r"^(#{1,3}) (.+)", line)
        if m:
            paras.append(f'<w:p><w:pPr><w:pStyle w:val="Heading{len(m.group(1))}"/></w:pPr>'
                         f'<w:r><w:t xml:space="preserve">{escape(m.group(2))}</w:t></w:r></w:p>')
            continue
        runs = ""
        for part in _INLINE.split(line):
            if not part:
                continue
            props = ""
            if part.startswith("**") and part.endswith("**") and len(part) > 4:
                part, props = part[2:-2], "<w:rPr><w:b/></w:rPr>"
            elif part.startswith("*") and part.endswith("*") and len(part) > 2:
                part, props = part[1:-1], "<w:rPr><w:i/></w:rPr>"
            runs += f'<w:r>{props}<w:t xml:space="preserve">{escape(part)}</w:t></w:r>'
        paras.append(f"<w:p>{runs}</w:p>")
    wns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
    styles = "".join(
        f'<w:style w:type="paragraph" w:styleId="Heading{n}"><w:name w:val="heading {n}"/>'
        f'<w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="{n - 1}"/></w:pPr>'
        f'<w:rPr><w:b/><w:sz w:val="{sz}"/></w:rPr></w:style>'
        for n, sz in ((1, 32), (2, 28), (3, 24)))
    files = {
        "[Content_Types].xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
            '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
            '</Types>',
        "_rels/.rels":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
            '</Relationships>',
        "word/_rels/document.xml.rels":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
            '</Relationships>',
        "word/styles.xml":
            f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:styles {wns}>'
            '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
            f"{styles}</w:styles>",
        "word/document.xml":
            f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document {wns}><w:body>'
            + "".join(paras) + "</w:body></w:document>",
    }
    return _zip(files)


def rows_to_xlsx(rows: List[List[str]], sheet_name: str = "Sheet1") -> bytes:
    def cell(ref: str, val: str) -> str:
        if re.fullmatch(r"-?\d+(\.\d+)?", val.strip() or "x"):
            return f'<c r="{ref}"><v>{val.strip()}</v></c>'
        return f'<c r="{ref}" t="inlineStr"><is><t xml:space="preserve">{escape(val)}</t></is></c>'

    def col(i: int) -> str:
        s = ""
        i += 1
        while i:
            i, rem = divmod(i - 1, 26)
            s = chr(65 + rem) + s
        return s

    body = "".join(
        f'<row r="{r + 1}">' + "".join(cell(f"{col(c)}{r + 1}", v) for c, v in enumerate(row) if v != "") + "</row>"
        for r, row in enumerate(rows))
    name = escape(re.sub(r"[\[\]\*\?/\\:]", "", sheet_name)[:31] or "Sheet1", {'"': "&quot;"})
    files = {
        "[Content_Types].xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
            '</Types>',
        "_rels/.rels":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
            '</Relationships>',
        "xl/_rels/workbook.xml.rels":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
            '</Relationships>',
        "xl/workbook.xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            f'<sheets><sheet name="{name}" sheetId="1" r:id="rId1"/></sheets></workbook>',
        "xl/worksheets/sheet1.xml":
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            f"<sheetData>{body}</sheetData></worksheet>",
    }
    return _zip(files)


def _zip(files: Dict[str, str]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, xml in files.items():
            zf.writestr(name, xml)
    return buf.getvalue()


def text_to_pdf(text: str) -> bytes:
    """Plain-text PDF: Helvetica 10pt on US Letter, '#' headings in bold.

    ponytail: WinAnsi core fonts only (non-Latin glyphs become '?'); embed a
    TTF if non-Latin export matters.
    """
    width, height, margin, lead = 612, 792, 56, 14
    max_chars = 92
    lines: List[tuple] = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        m = re.match(r"^(#{1,6})\s+(.*)", raw)
        font, size, body = ("F2", 15 - min(len(m.group(1)), 4), m.group(2)) if m else ("F1", 10, raw)
        body = re.sub(r"(\*\*|__|~~|`)", "", body)
        chunks = [body[i:i + max_chars] for i in range(0, len(body), max_chars)] or [""]
        lines.extend((font, size, c) for c in chunks)
    per_page = (height - 2 * margin) // lead
    pages = [lines[i:i + per_page] for i in range(0, len(lines), per_page)] or [[]]

    def pdf_str(s: str) -> str:
        b = s.encode("cp1252", "replace").decode("latin-1")
        return b.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")

    objs: List[bytes] = []
    kids = []
    for page in pages:
        ops = ["BT"]
        y = height - margin
        for font, size, s in page:
            ops.append(f"/{font} {size} Tf 1 0 0 1 {margin} {y} Tm ({pdf_str(s)}) Tj")
            y -= lead
        ops.append("ET")
        stream = "\n".join(ops).encode("latin-1")
        # Objects 1-4 are catalog, pages and the two fonts; page objects follow in pairs.
        objs.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
        content_id = len(objs) + 4
        objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {width} {height}] "
                    f"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents {content_id} 0 R >>".encode())
        kids.append(content_id + 1)
    head = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Kids [{' '.join(f'{k} 0 R' for k in kids)}] /Count {len(kids)} >>".encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>",
    ]
    all_objs = head + objs
    out = io.BytesIO()
    out.write(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(all_objs, start=1):
        offsets.append(out.tell())
        out.write(f"{i} 0 obj\n".encode() + body + b"\nendobj\n")
    xref = out.tell()
    out.write(f"xref\n0 {len(all_objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets:
        out.write(f"{off:010d} 00000 n \n".encode())
    out.write(f"trailer\n<< /Size {len(all_objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    return out.getvalue()


def _content_rows(content: str, language: str) -> List[List[str]]:
    if language == "csv":
        return list(csv.reader(io.StringIO(content)))
    return [[line] for line in content.split("\n")]


def _safe_name(title: str) -> str:
    return re.sub(r"[^A-Za-z0-9_\-. ]", "_", title or "").strip() or "document"


# ---------------------------------------------------------------- routes

def setup_document_io_routes(document_router: APIRouter) -> APIRouter:
    """Reuses the document router's own create / import-pdf / export-pdf handlers
    so imported docs get exactly the same ownership, sniffing and events."""
    router = APIRouter(tags=["documents"])

    def _endpoint(method: str, path: str):
        for route in document_router.routes:
            if getattr(route, "path", None) == path and method in getattr(route, "methods", set()):
                return route.endpoint
        raise RuntimeError(f"{method} {path} missing from document router")

    create_document = _endpoint("POST", "/api/document")
    import_pdf = _endpoint("POST", "/api/documents/import-pdf")
    export_filled_pdf = _endpoint("GET", "/api/document/{doc_id}/export-pdf")

    @router.post("/api/documents/import")
    async def import_document(
        request: Request,
        file: UploadFile = File(...),
        session_id: Optional[str] = Form(None),
    ) -> Dict[str, Any]:
        name = file.filename or "document"
        base, ext = os.path.splitext(name)
        ext = ext.lower()
        title = base or name
        if ext == ".pdf":
            return await import_pdf(request, file=file, session_id=session_id)

        data = await file.read(MAX_IMPORT_BYTES + 1)
        if len(data) > MAX_IMPORT_BYTES:
            raise HTTPException(413, "File too large")

        async def create(t: str, lang: Optional[str], content: str) -> Dict[str, Any]:
            return await create_document(request, DocumentCreate(
                session_id=session_id or None, title=t, language=lang, content=content))

        try:
            if ext in (".xlsx", ".xlsm"):
                sheets = [(n, c) for n, c in xlsx_to_csv_sheets(data) if c.strip()]
                if not sheets:
                    raise HTTPException(400, "Workbook has no data")
                created = [await create(f"{title} - {n}" if len(sheets) > 1 else title, "csv", c)
                           for n, c in sheets]
                first = created[0]
                first["imported_ids"] = [d["id"] for d in created]
                return first
            if ext == ".docx":
                return await create(title, "markdown", docx_to_markdown(data))
        except (zipfile.BadZipFile, ET.ParseError) as e:
            raise HTTPException(400, f"Could not read {name}: {e}")

        if ext in (".doc", ".xls", ".ods", ".odt", ".pages", ".numbers", ".key"):
            raise HTTPException(415, f"Unsupported file type: {ext}")
        if b"\x00" in data[:4096]:
            raise HTTPException(415, "Binary files can't be imported as documents")
        content = data.decode("utf-8-sig", errors="replace")
        lang = EXT_TO_LANG.get(ext)
        return await create(title, lang if lang else ("text" if lang == "" else None), content)

    @router.get("/api/documents/{doc_id}/export")
    async def export_document(request: Request, doc_id: str, format: str = Query("md")):
        fmt = format.lower()
        if fmt not in ("md", "docx", "pdf", "xlsx"):
            raise HTTPException(400, "format must be md, docx, pdf or xlsx")
        user = get_current_user(request)
        db = SessionLocal()
        try:
            doc = db.query(Document).filter(Document.id == doc_id, Document.is_active == True).first()
            if not doc:
                raise HTTPException(404, "Document not found")
            _verify_doc_owner(db, doc, user)
            title, language, content = doc.title or "document", doc.language or "text", doc.current_content or ""
        finally:
            db.close()

        if fmt == "pdf" and re.search(r'<!--\s*pdf_(?:form_)?source\s+upload_id="', content):
            return await export_filled_pdf(doc_id, request)

        name = _safe_name(title)
        if fmt == "md":
            ext = LANG_TO_EXT.get(language, ".txt")
            body, mime = content.encode("utf-8"), ("text/csv" if language == "csv" else "text/markdown" if ext == ".md" else "text/plain")
        elif fmt == "docx":
            ext, body = ".docx", markdown_to_docx(content)
            mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        elif fmt == "xlsx":
            ext, body = ".xlsx", rows_to_xlsx(_content_rows(content, language), title)
            mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        else:
            ext, body, mime = ".pdf", text_to_pdf(content), "application/pdf"
        return Response(
            content=body, media_type=mime + ("; charset=utf-8" if mime.startswith("text/") else ""),
            headers={"Content-Disposition": f'attachment; filename="{name}{ext}"'},
        )

    return router
