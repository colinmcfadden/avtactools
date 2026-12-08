"""What an upload becomes: a PDF, its page text, the original it was made from, and the JSON that describes them (docs/DOCUMENTS.md
§2, §4, §8, §16).

An upload comes from whoever sends it, so it is hostile input: its type is read from its content (the name only settles a legacy
Office file whose streams say nothing, and a text file, which has no mark of its own), its size is bounded before anything reads it,
an office file is converted by LibreOffice in Gotenberg (never here), a picture is opened by Pillow within a pixel limit and laid on a
page here, and the PDF is opened by pypdf with its pages counted before their text is read. Nothing in a PDF is run.

The original is kept beside its PDF for download (the owner, 2026-12-02, reversing 2026-11-22's PDF only), except where opening it
could run or fetch something: a file with macros, one with an embedded object or ActiveX control or that fetches a template or object
from elsewhere, and every legacy (.doc, .xls, .ppt) file, whose macros and objects cannot be ruled out without reading its streams,
keep their PDF only, and say why (``source.pdf_only``). A picture's original is the picture as kept, with
its metadata gone (a phone's GPS position with it), not the bytes sent.
"""

from __future__ import annotations

import hashlib
import io
import json
import zlib
import logging
import os
import re
import struct
import threading
import time
import zipfile
from dataclasses import dataclass
from datetime import datetime, timezone

from brief import gotenberg
from survey import assets as pictures

# The limits of docs/DOCUMENTS.md §5.4, the owner's to change.
MAX_UPLOAD_BYTES = 25 * 1024 * 1024
MAX_PDF_BYTES = 50 * 1024 * 1024
MAX_PAGES = 500
MAX_TEXT_CHARS = 2_000_000
# Reading the text stops here and keeps what it has (``truncated``): a page can be slow to read, never a reason to refuse the PDF.
TEXT_SECONDS = 60
LIBRARY_MAX_DOCUMENTS = 200
LIBRARY_MAX_BYTES = 1024 * 1024 * 1024
PACK_MAX_DOCUMENTS = 100
PACK_MAX_BYTES = 1024 * 1024 * 1024

# What is taken (docs/DOCUMENTS.md §16.2): the PDF itself; what LibreOffice turns into one; and pictures, laid on a page here.
OOXML_KINDS = ('docx', 'xlsx', 'pptx', 'docm', 'xlsm', 'pptm')
OLE_KINDS = ('doc', 'xls', 'ppt')
ODF_KINDS = ('odt', 'ods', 'odp')
TEXT_KINDS = ('txt', 'csv')
IMAGE_KINDS = ('jpeg', 'png')
OFFICE_KINDS = OOXML_KINDS + OLE_KINDS + ODF_KINDS + ('rtf',) + TEXT_KINDS
KINDS = ('pdf',) + OFFICE_KINDS + IMAGE_KINDS
# Why an original is not kept beside its PDF: opening it could run something.
PDF_ONLY_REASONS = ('macros', 'objects', 'legacy')
# The original as it is served for download.
MEDIA_TYPES = {
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'doc': 'application/msword',
    'xls': 'application/vnd.ms-excel',
    'odt': 'application/vnd.oasis.opendocument.text',
    'ods': 'application/vnd.oasis.opendocument.spreadsheet',
    'odp': 'application/vnd.oasis.opendocument.presentation',
    'rtf': 'application/rtf',
    'txt': 'text/plain',
    'csv': 'text/csv',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
}
EXTENSIONS = {'jpeg': 'jpg'}
# A text file has no mark of its own, so it is taken only by its name, and smaller: a CSV of a few thousand rows is a few hundred KB.
TEXT_MAX_BYTES = 5 * 1024 * 1024
# A picture keeps more than a survey photo (a phone's 4032 × 3024 photo of an annex, a screenshot of a sync matrix).
IMAGE_MAX_EDGE_PX = 4000
# A picture's pixels at most: a 48-megapixel phone photo, and well under what one worker can decode beside SAM (a JPEG is decoded
# reduced, a PNG whole).
IMAGE_MAX_PIXELS = 50_000_000
_ODF_TYPES = {
    b'application/vnd.oasis.opendocument.text': 'odt',
    b'application/vnd.oasis.opendocument.spreadsheet': 'ods',
    b'application/vnd.oasis.opendocument.presentation': 'odp',
}
_JPEG_MAGIC = b'\xff\xd8\xff'
_PNG_MAGIC = b'\x89PNG\r\n\x1a\n'
_RTF_MAGIC = b'{\\rtf'
_UNSUPPORTED = 'EZ/PZ takes PDFs, Word, Excel, PowerPoint and OpenDocument files, RTF, text, CSV, and JPEG and PNG pictures.'

_PDF_MAGIC = b'%PDF-'
_ZIP_MAGIC = b'PK\x03\x04'
_OLE_MAGIC = bytes.fromhex('D0CF11E0A1B11AE1')
# An Office zip with more entries than this, or a directory of them larger than this, is not a document anyone wrote. Both are read
# from the zip's end record before ZipFile, which builds an object for every entry first: half a million empty entries fit in an
# upload and cost hundreds of MB (a real .pptx's directory is tens of KB).
_MAX_ZIP_ENTRIES = 20_000
_MAX_ZIP_DIRECTORY = 2 * 1024 * 1024
_EOCD = b'PK\x05\x06'
_ZIP64_LOCATOR = b'PK\x06\x07'
_ZIP64_EOCD = b'PK\x06\x06'
# Uploads read (and converted) at once. A PDF's streams inflate as they are read, a few hundred MB for a hostile one, in the one
# worker that also holds SAM (AGENTS.md §9): more wait their turn, and past READ_WAIT_S are told the server is busy.
READING_AT_ONCE = 2
READ_WAIT_S = 60
_reading = threading.BoundedSemaphore(READING_AT_ONCE)
# One picture made into a document at a time, within that: a 48-megapixel picture takes about half a GB while it is decoded and
# made smaller, beside SAM's gigabyte in the one worker.
_picturing = threading.Lock()
# The name of a stream in a legacy (OLE) Office file, as its directory writes it: UTF-16, little-endian.
_OLE_STREAMS = (
    ('doc', 'WordDocument'),
    ('ppt', 'PowerPoint Document'),
    ('xls', 'Workbook'),
    ('xls', 'Book'),
)
# A password-protected .docx, .xlsx or .pptx is not a zip: it is an OLE file holding the encrypted package.
_OLE_ENCRYPTED = 'EncryptedPackage'.encode('utf-16-le')
# Where a legacy Office file keeps its macros (a storage of its own, named in the file's directory, in any case: a compound file's
# names are matched without it), looked for in the file made lower case. A false find costs only the original, never the document.
_OLE_MACROS = tuple(name.lower().encode('utf-16-le') for name in ('Macros', '_VBA_PROJECT_CUR', '_VBA_PROJECT', 'VBA'))
# An OOXML file's relationships (`*.rels`), read for what would run or fetch something when the original is opened: a macro project
# however its part is named, and an object, template, frame or subdocument fetched from elsewhere (the "Follina" pattern).
_RELATIONSHIP = re.compile(rb'<(?:[A-Za-z_][\w.-]*:)?Relationship\b[^>]*>', re.IGNORECASE)
_RELATIONSHIP_TYPE = re.compile(rb'\bType\s*=\s*["\']([^"\']*)["\']', re.IGNORECASE)
_EXTERNAL = re.compile(rb'\bTargetMode\s*=\s*["\']External["\']', re.IGNORECASE)
_FETCHED = (b'/oleobject', b'/attachedtemplate', b'/frame', b'/subdocument')
_RELATIONSHIPS_MAX_BYTES = 16 * 1024 * 1024          # every `.rels` part of an Office file together: a few KB in a real one
# What may be embedded in an OOXML file and its original still kept: Office's own files and pictures. Anything else under
# `embeddings/` (an OLE object, a package, a macro-enabled file) and every ActiveX control could run when the original is opened.
_EMBEDDED_KEPT = ('.docx', '.xlsx', '.pptx', '.vsdx', '.sldx', '.png', '.jpg', '.jpeg', '.gif', '.emf', '.wmf', '.rels', '.xml')
_SPACE = re.compile(r'\s+')
# Every control character but a tab, a line's end, a form feed and DOS's end-of-file mark: one in a "text" file means it is not text.
_CONTROL = re.compile('[\x00-\x08\x0b\x0e-\x19\x1b-\x1f\x7f-\x9f]')

logging.getLogger('pypdf').setLevel(logging.ERROR)


class DocumentError(ValueError):
    """An upload that cannot be kept, with the words to say, the API's ``code`` and the status to answer with."""

    def __init__(self, message, code, status):
        super().__init__(message)
        self.code = code
        self.status = status


def _refuse(message, code, status=422):
    raise DocumentError(message, code, status)


@dataclass(frozen=True)
class Prepared:
    """What is kept of one upload: the PDF, its page text as stored (None for a PDF with no text, a scan), the original it was made from
    (None for a PDF, which is its own, and for one kept as a PDF only, ``pdf_only`` saying why), and what describes them."""

    pdf: bytes
    text: bytes | None
    kind: str
    pages: int
    chars: int
    original: bytes | None = None
    pdf_only: str | None = None

    @property
    def original_sha256(self) -> str | None:
        return hashlib.sha256(self.original).hexdigest() if self.original is not None else None

    @property
    def pdf_sha256(self) -> str:
        return hashlib.sha256(self.pdf).hexdigest()

    @property
    def text_sha256(self) -> str | None:
        return hashlib.sha256(self.text).hexdigest() if self.text is not None else None


def kind_of(data: bytes, filename: str | None = None) -> str:
    """The upload's type, from its content: one of ``KINDS``. A text file, which has no mark, is taken by its name (``.txt``, ``.csv``)
    only once it reads as text."""
    if _PDF_MAGIC in data[:1024]:
        return 'pdf'                                   # PDF readers allow a little before the header, and so does this
    if data.startswith(_ZIP_MAGIC):
        return _zip_kind(data)
    if data.startswith(_OLE_MAGIC):
        return _ole_kind(data, filename)
    if data.startswith(_RTF_MAGIC):
        return 'rtf'
    if data.startswith(_JPEG_MAGIC):
        return 'jpeg'
    if data.startswith(_PNG_MAGIC):
        return 'png'
    extension = os.path.splitext(filename or '')[1].lower().lstrip('.')
    if extension in TEXT_KINDS:
        if len(data) > TEXT_MAX_BYTES:
            _refuse('A text or CSV file can be at most 5 MB.', 'file_too_large', 413)
        if text_of(data) is None:
            _refuse('That file is not text that can be read.', 'unreadable')
        return extension
    _refuse(_UNSUPPORTED, 'unsupported_type', 415)


def text_of(data: bytes) -> str | None:
    """A text file's words, or None if it is not text: UTF-8 (with or without its mark), UTF-16 with its mark, or Windows' own code
    page, which Excel writes a CSV in, with no control character but a tab, a line's end and a form feed."""
    if data.startswith(b'\xef\xbb\xbf'):
        encodings = ('utf-8-sig',)
    elif data.startswith((b'\xff\xfe', b'\xfe\xff')):
        encodings = ('utf-16',)
    else:
        encodings = ('utf-8', 'cp1252')
    for encoding in encodings:
        try:
            text = data.decode(encoding)
        except UnicodeDecodeError:
            continue
        if _CONTROL.search(text):
            return None
        return text
    return None


def _zip_directory(data):
    """``(entries, bytes)`` of a zip's central directory as its end record says, or None where there is no end record to read."""
    at = data.rfind(_EOCD, max(0, len(data) - 22 - 65535))
    if at < 0 or len(data) < at + 22:
        return None
    entries, size = struct.unpack('<HI', data[at + 10:at + 16])
    if entries == 0xFFFF or size == 0xFFFFFFFF:
        # Zip64: the counts are in its own end record, which the locator just before this one names.
        locator = at - 20
        if locator < 0 or data[locator:locator + 4] != _ZIP64_LOCATOR:
            return None
        (offset,) = struct.unpack('<Q', data[locator + 8:locator + 16])
        if offset + 56 > len(data) or data[offset:offset + 4] != _ZIP64_EOCD:
            return None
        entries, size = struct.unpack('<QQ', data[offset + 32:offset + 48])
    return entries, size


def _zip_names(data):
    """The entries of a zip, read from its directory after its end record has been checked, or DocumentError."""
    directory = _zip_directory(data)
    if directory is None or directory[0] > _MAX_ZIP_ENTRIES or directory[1] > _MAX_ZIP_DIRECTORY:
        _refuse('That file could not be read.', 'unreadable')
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            infos = archive.infolist()
            if len(infos) > _MAX_ZIP_ENTRIES:
                _refuse('That file could not be read.', 'unreadable')
            names = {info.filename for info in infos}
    except zipfile.BadZipFile:
        _refuse('That file could not be read.', 'unreadable')
    return names


def _zip_kind(data):
    names = _zip_names(data)
    # Only the parts are looked at, never inflated (but for OpenDocument's few bytes of `mimetype`): LibreOffice reads the file.
    if '[Content_Types].xml' in names:
        # A macro-enabled file holds its project as a part of its own, whatever it is called: it is one, and kept as a PDF only.
        macros = any(name.lower().endswith('vbaproject.bin') for name in names)
        for main, kind in (('word/document.xml', 'docx'), ('xl/workbook.xml', 'xlsx'), ('ppt/presentation.xml', 'pptx')):
            if main in names:
                return kind[:-1] + 'm' if macros else kind
    if 'mimetype' in names:
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as archive, archive.open('mimetype') as part:
                mimetype = part.read(80).strip()
        except (zipfile.BadZipFile, OSError, RuntimeError, zlib.error, NotImplementedError):
            _refuse('That file could not be read.', 'unreadable')
        if mimetype in _ODF_TYPES:
            return _ODF_TYPES[mimetype]
    _refuse(_UNSUPPORTED, 'unsupported_type', 415)


def pdf_only_reason(data: bytes, kind: str) -> str | None:
    """Why the original of an upload is not kept beside its PDF (one of ``PDF_ONLY_REASONS``), or None. Opening the original, once
    downloaded, could run what it holds; the PDF LibreOffice makes of it runs nothing."""
    if kind in ('docm', 'xlsm', 'pptm'):
        return 'macros'
    if kind in OLE_KINDS:
        # A legacy file's macros need not be a storage of their own (a .ppt keeps them in its presentation's stream, an .xls its
        # Excel 4.0 macro sheets in its workbook's), nor its embedded objects be found by name: none is kept beside its PDF.
        lowered = data.lower()
        return 'macros' if any(name in lowered for name in _OLE_MACROS) else 'legacy'
    if kind in OOXML_KINDS:
        return _ooxml_risk(data)
    if kind in ODF_KINDS:
        names = _zip_names(data)
        if any(name.lower().startswith(('basic/', 'scripts/')) for name in names):
            return 'macros'
    if kind == 'rtf' and (b'\\object' in data or b'\\objdata' in data):
        return 'objects'
    return None


def _ooxml_risk(data):
    """'macros' or 'objects' for an OOXML file whose original could run or fetch something when opened, else None. A part that
    cannot be read, or relationships past their limit, cost the original, never the document."""
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            infos = archive.infolist()
            names = [info.filename.lower() for info in infos]
            if any(name.endswith('vbaproject.bin') for name in names):
                return 'macros'
            for name in names:
                if '/activex/' in name or ('/embeddings/' in name and not name.endswith(_EMBEDDED_KEPT)):
                    return 'objects'
            left = _RELATIONSHIPS_MAX_BYTES
            for info in infos:
                if not info.filename.lower().endswith('.rels'):
                    continue
                with archive.open(info) as part:
                    text = part.read(left + 1)
                left -= len(text)
                if left < 0:
                    return 'objects'
                for relationship in _RELATIONSHIP.findall(text):
                    found = _RELATIONSHIP_TYPE.search(relationship)
                    kind = found.group(1).lower().rstrip(b'/') if found else b''
                    if kind.endswith(b'/vbaproject'):
                        return 'macros'
                    if kind.endswith(_FETCHED) and _EXTERNAL.search(relationship):
                        return 'objects'
    except (zipfile.BadZipFile, OSError, RuntimeError, zlib.error, NotImplementedError, EOFError):
        return 'objects'
    return None


def same_version(prepared: 'Prepared', data) -> bool:
    """Whether an upload is the version a document already is (a new version asked again after a lost answer): its original is
    the one the document keeps, or, where no original is kept, its PDF is and the document keeps none. LibreOffice's PDF differs
    each time, so a converted file kept as a PDF only is never the same."""
    data = data or {}
    kept = (data.get('original') or {}).get('sha256')
    if prepared.original_sha256:
        return kept == prepared.original_sha256
    return not kept and (data.get('pdf') or {}).get('sha256') == prepared.pdf_sha256


def _ole_kind(data, filename):
    if _OLE_ENCRYPTED in data:
        _refuse('That file has a password: save it without one and upload it again.', 'password_protected')
    for kind, stream in _OLE_STREAMS:
        if stream.encode('utf-16-le') in data:
            return kind
    extension = os.path.splitext(filename or '')[1].lower().lstrip('.')
    if extension in OLE_KINDS:
        return extension                               # a stream named in a sector this did not find; LibreOffice reads the rest
    _refuse(_UNSUPPORTED, 'unsupported_type', 415)


def _for_libreoffice(data, kind):
    """What LibreOffice is sent: the upload, but a text file as UTF-8 with its mark, so it reads Excel's own code page right."""
    if kind in TEXT_KINDS:
        return text_of(data).encode('utf-8-sig')
    return data


def _convert(data, kind):
    try:
        return gotenberg.convert_office(_for_libreoffice(data, kind), kind, max_bytes=MAX_PDF_BYTES)
    except gotenberg.Unavailable:
        _refuse('This server cannot turn Office files into PDFs. Save it as a PDF and upload that.', 'conversion_unavailable', 503)
    except gotenberg.Busy:
        _refuse('The converter is busy: try again in a minute.', 'converter_busy', 503)
    except gotenberg.TooLarge:
        _refuse('The PDF made from that file is larger than 50 MB.', 'pdf_too_large', 413)
    except gotenberg.Refused:
        # Gotenberg's 400: the file needs a password, or LibreOffice cannot read it. Its words name neither for certain.
        _refuse('That file could not be turned into a PDF. If it has a password, save it without one and upload it again.',
                'conversion_refused')
    except gotenberg.Failed:
        _refuse('The converter did not answer: try again.', 'conversion_failed', 502)


def _picture(data):
    """``(kept, pdf)`` of a JPEG or a PNG: the picture as kept (upright, at most IMAGE_MAX_EDGE_PX a side, no metadata) and a
    one-page PDF of it, made here: no Gotenberg needed."""
    try:
        if not _picturing.acquire(timeout=READ_WAIT_S):
            _refuse('The server is busy reading other documents: try again in a minute.', 'converter_busy', 503)
        try:
            kept = pictures.prepare_photo(data, max_edge=IMAGE_MAX_EDGE_PX, max_bytes=MAX_UPLOAD_BYTES, max_pixels=IMAGE_MAX_PIXELS)
        finally:
            _picturing.release()
    except pictures.AssetError as error:
        if error.code == 'image_too_large':
            _refuse('That picture is too large to read.', 'image_too_large', 413)
        _refuse('That picture could not be read.', 'unreadable')
    if kept.content_type == 'image/jpeg':
        stream, filters = kept.data, '/DCTDecode'      # the JPEG as kept, in the PDF as it is
    else:
        from PIL import Image                           # the PNG's pixels, flattened onto white (a PDF image has no alpha here)
        with Image.open(io.BytesIO(kept.data)) as image:
            image.load()
            if image.mode in ('RGBA', 'LA', 'P'):
                image = image.convert('RGBA')
                flat = Image.new('RGB', image.size, (255, 255, 255))
                flat.paste(image, mask=image.getchannel('A'))
            else:
                flat = image.convert('RGB')
            stream, filters = zlib.compress(flat.tobytes(), 6), '/FlateDecode'
    return kept.data, picture_pdf(stream, filters, kept.width, kept.height)


def picture_pdf(stream: bytes, filters: str, width: int, height: int) -> bytes:
    """A PDF of one page holding one RGB picture (``stream``, encoded as ``filters`` says), its longer side 11 inches."""
    scale = 792 / max(width, height)
    page_w, page_h = f'{width * scale:.2f}', f'{height * scale:.2f}'
    content = f'q {page_w} 0 0 {page_h} 0 0 cm /Im0 Do Q'.encode('ascii')
    objects = [
        b'<< /Type /Catalog /Pages 2 0 R >>',
        b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        (f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {page_w} {page_h}] /Resources << /XObject << /Im0 4 0 R >> >> '
         f'/Contents 5 0 R >>').encode('ascii'),
        (f'<< /Type /XObject /Subtype /Image /Width {width} /Height {height} /ColorSpace /DeviceRGB /BitsPerComponent 8 '
         f'/Filter {filters} /Length {len(stream)} >>\nstream\n').encode('ascii') + stream + b'\nendstream',
        f'<< /Length {len(content)} >>\nstream\n'.encode('ascii') + content + b'\nendstream',
    ]
    out = bytearray(b'%PDF-1.4\n%\xe2\xe3\xcf\xd3\n')
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f'{number} 0 obj\n'.encode('ascii') + body + b'\nendobj\n'
    xref = len(out)
    out += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode('ascii')
    for offset in offsets:
        out += f'{offset:010d} 00000 n \n'.encode('ascii')
    out += f'trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode('ascii')
    return bytes(out)


def _fold(text):
    return _SPACE.sub(' ', text.replace('\x00', ' ')).strip()


def read_pdf(data: bytes):
    """``(pages, texts, truncated)`` of a PDF that can be kept, or DocumentError. ``texts`` is each page's text with every run of
    white space one space; pages past the text's limit or its time are empty, and ``truncated`` says so."""
    if len(data) > MAX_PDF_BYTES:
        _refuse('The PDF is larger than 50 MB.', 'pdf_too_large', 413)
    if _PDF_MAGIC not in data[:1024]:
        _refuse('That file could not be read as a PDF.', 'unreadable')
    from pypdf import PdfReader                        # imported here so the rest of the API starts without it
    try:
        reader = PdfReader(io.BytesIO(data), strict=False)
        if reader.is_encrypted:
            # A PDF that only limits printing or copying opens with no password; one that needs a password cannot be shown.
            try:
                opened = reader.decrypt('')
            except Exception:  # noqa: BLE001 - pypdf raises what its cipher raises, or DependencyError for one it cannot do
                opened = 0
            if not opened:
                _refuse('That PDF has a password: save it without one and upload it again.', 'password_protected')
        pages = list(reader.pages)
    except DocumentError:
        raise
    except Exception:  # noqa: BLE001 - a damaged file can end in any of pypdf's errors, or Python's
        _refuse('That file could not be read as a PDF.', 'unreadable')
    if not pages:
        _refuse('That PDF has no pages.', 'no_pages')
    if len(pages) > MAX_PAGES:
        _refuse(f'A document can have at most {MAX_PAGES} pages; this one has {len(pages)}.', 'too_many_pages', 413)

    texts, chars, truncated = [], 0, False
    started = time.monotonic()
    for page in pages:
        if truncated or time.monotonic() - started > TEXT_SECONDS:
            truncated = True
            texts.append('')
            continue
        try:
            text = _fold(page.extract_text() or '')
        except Exception:  # noqa: BLE001 - a page whose text cannot be read is a page with no text, not a PDF refused
            text = ''
        if chars + len(text) > MAX_TEXT_CHARS:
            text = text[:MAX_TEXT_CHARS - chars]
            truncated = True
        chars += len(text)
        texts.append(text)
    return len(pages), texts, truncated


def text_file(texts, truncated):
    """The page text as it is stored and sent, or None when no page has any (a scan): there is nothing to search."""
    if not any(texts):
        return None
    body = {'version': 1, 'pages': texts, 'truncated': truncated}
    return json.dumps(body, ensure_ascii=False, separators=(',', ':')).encode('utf-8')


def prepare(data: bytes, filename: str | None = None) -> Prepared:
    """What is kept of an upload: its PDF (an office file's made by LibreOffice, a picture's here), its page text, and its original
    unless that is kept as a PDF only (``pdf_only``). DocumentError when it cannot be kept."""
    if not data:
        _refuse('That file is empty.', 'empty_file', 400)
    if len(data) > MAX_UPLOAD_BYTES:
        _refuse('A document can be at most 25 MB.', 'file_too_large', 413)
    if not _reading.acquire(timeout=READ_WAIT_S):
        _refuse('The server is busy reading other documents: try again in a minute.', 'converter_busy', 503)
    try:
        kind = kind_of(data, filename)
        reason = pdf_only_reason(data, kind)
        original = None
        if kind == 'pdf':
            pdf = data
        elif kind in IMAGE_KINDS:
            original, pdf = _picture(data)
        else:
            pdf = _convert(data, kind)
            original = None if reason else data
        pages, texts, truncated = read_pdf(pdf)
        text = text_file(texts, truncated)
    finally:
        _reading.release()
    return Prepared(pdf=pdf, text=text, kind=kind, pages=pages, chars=sum(len(t) for t in texts), original=original,
                    pdf_only=reason)


def default_name(filename: str | None) -> str:
    """The title offered for a file: its name less its extension, at most 100 characters, else DOCUMENT."""
    stem = os.path.splitext(os.path.basename((filename or '').replace('\\', '/')))[0].strip()
    stem = ''.join(ch for ch in stem if ch.isprintable())
    return stem[:100].strip() or 'DOCUMENT'


def describe(prepared: Prepared, filename: str | None, source_bytes: int, now: datetime | None = None) -> dict:
    """The JSON a Library record and a pack item hold (docs/DOCUMENTS.md §2, §16.3): small, naming the files kept by their hashes.
    ``original`` is there only when one is kept; ``source.pdf_only`` only when an original was not kept for what it holds."""
    now = now or datetime.now(timezone.utc)
    name = os.path.basename((filename or '').replace('\\', '/'))
    name = ''.join(ch for ch in name if ch.isprintable())[:255]
    source = {'type': prepared.kind, 'name': name or None, 'bytes': source_bytes}
    if prepared.pdf_only:
        source['pdf_only'] = prepared.pdf_only
    described = {
        'version': 1,
        'pdf': {'sha256': prepared.pdf_sha256, 'bytes': len(prepared.pdf), 'pages': prepared.pages},
        'text': {'sha256': prepared.text_sha256, 'chars': prepared.chars} if prepared.text is not None else None,
        'source': source,
        'added_at': now.astimezone(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    }
    if prepared.original is not None:
        described['original'] = {'sha256': prepared.original_sha256, 'bytes': len(prepared.original)}
    return described


_HEX64 = re.compile(r'^[0-9a-f]{64}\Z')


def hashes_of(data) -> set[str]:
    """The files a document's JSON names: its PDF's, its text's and its original's hashes. Nothing for anything that is not one."""
    found = set()
    if not isinstance(data, dict):
        return found
    for part in ('pdf', 'text', 'original'):
        value = data.get(part)
        digest = value.get('sha256') if isinstance(value, dict) else None
        if isinstance(digest, str) and _HEX64.match(digest):
            found.add(digest)
    return found


def _bytes_of(data, part):
    value = data.get(part) if isinstance(data, dict) else None
    size = value.get('bytes') if isinstance(value, dict) else None
    return size if isinstance(size, int) and not isinstance(size, bool) and size > 0 else 0


def pdf_bytes_of(data) -> int:
    return _bytes_of(data, 'pdf')


def original_bytes_of(data) -> int:
    return _bytes_of(data, 'original')


def kept_bytes_of(data) -> int:
    """What a document counts against a Library's or a pack's room: its PDF and its original (§5.4, §16.3)."""
    return pdf_bytes_of(data) + original_bytes_of(data)


def original_of(data):
    """``(sha256, kind)`` of a document's original, or None where none is kept (a PDF, one kept as a PDF only, one from before D5)."""
    if not isinstance(data, dict):
        return None
    original, source = data.get('original'), data.get('source')
    digest = original.get('sha256') if isinstance(original, dict) else None
    kind = source.get('type') if isinstance(source, dict) else None
    if not isinstance(digest, str) or not _HEX64.match(digest) or kind not in MEDIA_TYPES:
        return None
    return digest, kind
