"""How much users' files take, from the database (docs/STORAGE.md D9): for the admin's Storage page, the Users list's *Stored*
column, and the deployment's cap (``STORAGE_MAX_GB``).

Counted from the rows that name files, each hash once, which is what the store holds. A map layer counts twice its MBTiles' size, as
its PMTiles beside it is about as large. A document counts its PDF and its original (its page text is small, and not in a column). Survey files count
their photos', captures' and printed books' sizes, as their rows give them. The cap's figure is kept five minutes: an upload asks it,
and a sum over every table on each would be a cost for nothing.
"""

from __future__ import annotations

import threading
import time

import storage

FULL_WORDS = "The server's storage is full just now. Ask the administrator to make room."
CACHE_S = 300

_cached = {'at': 0.0, 'bytes': None}
_lock = threading.Lock()


def _layers():
    """``{sha256: bytes}`` of every live layer, Library and packs."""
    from maplayers import core as layer_core
    from models import MissionPackItem, SavedMapLayer

    found = {}
    for digest, size in (SavedMapLayer.query.filter(SavedMapLayer.deleted_at.is_(None))
                         .with_entities(SavedMapLayer.tiles_sha256, SavedMapLayer.tiles_bytes)):
        if digest:
            found[digest] = int(size or 0)
    items = MissionPackItem.query.filter(MissionPackItem.kind == 'maplayer', MissionPackItem.deleted_at.is_(None))
    for (data,) in items.with_entities(MissionPackItem.data):
        for digest in layer_core.hashes_of(data):
            found.setdefault(digest, layer_core.bytes_of(data))
    return found


def _documents():
    from documents import core as document_core
    from models import MissionPackItem, SavedDocument

    found = {}
    rows = (SavedDocument.query.filter(SavedDocument.deleted_at.is_(None))
            .with_entities(SavedDocument.pdf_sha256, SavedDocument.pdf_bytes, SavedDocument.original_sha256,
                           SavedDocument.original_bytes))
    for pdf, pdf_size, original, original_size in rows:
        if pdf:
            found[pdf] = int(pdf_size or 0)
        if original:
            found[original] = int(original_size or 0)
    items = MissionPackItem.query.filter(MissionPackItem.kind == 'document', MissionPackItem.deleted_at.is_(None))
    for (data,) in items.with_entities(MissionPackItem.data):
        for part, size_of in (('pdf', document_core.pdf_bytes_of), ('original', document_core.original_bytes_of)):
            kept = data.get(part) if isinstance(data, dict) else None
            digest = kept.get('sha256') if isinstance(kept, dict) else None
            if isinstance(digest, str):
                found.setdefault(digest, size_of(data))
    return found


def _surveys():
    from models import LzSurveyAsset, SurveyBookPrint

    found = {}
    for digest, size in LzSurveyAsset.query.with_entities(LzSurveyAsset.sha256, LzSurveyAsset.size_bytes):
        if digest:
            found[digest] = int(size or 0)
    for digest, size in SurveyBookPrint.query.with_entities(SurveyBookPrint.pdf_sha256, SurveyBookPrint.size_bytes):
        if digest:
            found.setdefault(digest, int(size or 0))
    return found


def by_kind() -> dict:
    """``{kind: {'files', 'bytes'}}``, each file once."""
    layers, documents, surveys = _layers(), _documents(), _surveys()
    return {
        'maplayers': {'files': 2 * len(layers), 'bytes': 2 * sum(layers.values())},
        'documents': {'files': len(documents), 'bytes': sum(documents.values())},
        'surveys': {'files': len(surveys), 'bytes': sum(surveys.values())},
    }


def stored_bytes(fresh=False) -> int:
    with _lock:
        if not fresh and _cached['bytes'] is not None and time.monotonic() - _cached['at'] < CACHE_S:
            return _cached['bytes']
    total = sum(kind['bytes'] for kind in by_kind().values())
    with _lock:
        _cached.update(at=time.monotonic(), bytes=total)
    return total


def full(adding: int = 0) -> bool:
    """Whether ``adding`` more bytes would pass the deployment's cap (never, with no cap)."""
    cap = storage.max_bytes()
    return cap is not None and stored_bytes() + max(int(adding), 0) > cap


def by_person() -> dict:
    """``{user_id: {'layers', 'documents', 'bytes'}}``: a person's live Library layers and documents, and the items of packs they
    own (a pack's files go with its owner's account)."""
    from documents import core as document_core
    from maplayers import core as layer_core
    from models import MissionPack, MissionPackItem, SavedDocument, SavedMapLayer
    from sqlalchemy import func

    people = {}

    def add(user_id, field, size):
        entry = people.setdefault(user_id, {'layers': 0, 'documents': 0, 'bytes': 0})
        entry[field] += int(size or 0)
        entry['bytes'] += int(size or 0)

    for user_id, size in (SavedMapLayer.query.filter(SavedMapLayer.deleted_at.is_(None))
                          .with_entities(SavedMapLayer.user_id, func.sum(SavedMapLayer.tiles_bytes))
                          .group_by(SavedMapLayer.user_id)):
        add(user_id, 'layers', 2 * int(size or 0))
    for user_id, size in (SavedDocument.query.filter(SavedDocument.deleted_at.is_(None))
                          .with_entities(SavedDocument.user_id,
                                         func.sum(SavedDocument.pdf_bytes + func.coalesce(SavedDocument.original_bytes, 0)))
                          .group_by(SavedDocument.user_id)):
        add(user_id, 'documents', size)
    items = (MissionPackItem.query.join(MissionPack, MissionPack.id == MissionPackItem.pack_id)
             .filter(MissionPackItem.kind.in_(('maplayer', 'document')), MissionPackItem.deleted_at.is_(None),
                     MissionPack.deleted_at.is_(None))
             .with_entities(MissionPack.owner_id, MissionPackItem.kind, MissionPackItem.data))
    for owner_id, kind, data in items:
        if kind == 'maplayer':
            add(owner_id, 'layers', 2 * layer_core.bytes_of(data))
        else:
            add(owner_id, 'documents', document_core.kept_bytes_of(data))
    return people


def forget():
    """For tests."""
    with _lock:
        _cached.update(at=0.0, bytes=None)
