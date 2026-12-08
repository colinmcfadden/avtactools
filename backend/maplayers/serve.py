"""Serving a layer's tiles and its file to a browser that sends no token of its own: signed links (docs/MAP_LAYERS.md §6.3).

Leaflet's tile requests carry no bearer token, and Safari keeps no cookie for an API on another site, so a tile's address carries a
token: ``<end>.<user>.<signature>``, the signature an HMAC (under a key made from ``JWT_SECRET_KEY``) of the file, the person and when
the token ends. Who may see a file is decided when a link is made (``routes/map_layer_routes.links``); a tile's request is checked by
its signature alone and answered from the file, with no database. A token ends at the second 6-hour boundary from when it was made, so
it lives 6 to 12 hours and is the same all through a window: a tile's address is stable, and the browser's cache holds it.

The browser reads a layer's PMTiles itself, by a signed URL (``pmtiles_link``: a presigned GET in the bucket, or the storage route's
own link on this machine; docs/STORAGE.md §2.2). ``tile`` is for a page loaded before that, and for work the server draws itself: it
reads the PMTiles by byte range, its header and directories held in memory, and an MBTiles kept before PMTiles (one not yet moved)
through one read-only connection per file (``immutable``: a file never changes under its hash). One not used for 10 minutes is let go.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import io
import sqlite3
import threading
import time

from . import core, files, pmtiles_file

WINDOW_S = 6 * 3600
IDLE_S = 600

_registry_lock = threading.Lock()
_open = {}                     # digest -> [connection, lock, last used]
_archives = {}                 # digest -> [pmtiles_file.Archive, last used]


def _key(secret: str) -> bytes:
    return hmac.new(secret.encode('utf-8'), b'ezpz map layer tiles', hashlib.sha256).digest()


def _signature(secret: str, digest: str, user_id: int, ends: int) -> str:
    mac = hmac.new(_key(secret), f'{digest}|{user_id}|{ends}'.encode('ascii'), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(mac[:24]).decode('ascii')


def ends_for(now: float | None = None) -> int:
    """When a token made now ends: the second 6-hour boundary from now."""
    now = time.time() if now is None else now
    return (int(now) // WINDOW_S + 2) * WINDOW_S


def token(secret: str, digest: str, user_id: int, now: float | None = None) -> tuple[str, int]:
    ends = ends_for(now)
    return f'{ends:x}.{int(user_id)}.{_signature(secret, digest, int(user_id), ends)}', ends


def check(secret: str, digest: str, value: str, now: float | None = None) -> bool:
    """Whether ``value`` is a token for ``digest`` that has not ended."""
    now = time.time() if now is None else now
    try:
        ends_text, user_text, signature = value.split('.', 2)
        ends, user_id = int(ends_text, 16), int(user_text)
    except (ValueError, AttributeError):
        return False
    if ends <= now or ends > now + 2 * WINDOW_S + 60 or not core.is_sha256(digest):
        return False
    return hmac.compare_digest(signature, _signature(secret, digest, user_id, ends))


def _archive(digest: str):
    """The layer's PMTiles, its header and root directory read once; None where it has none."""
    with _registry_lock:
        entry = _archives.get(digest)
        if entry is not None:
            entry[1] = time.monotonic()
            return entry[0]
    kept = files.store()
    name = files.pmtiles_name(digest)
    if not kept.exists(name):
        return None
    archive = pmtiles_file.Archive(lambda start, length: kept.read_range(name, start, length))
    with _registry_lock:
        _archives[digest] = [archive, time.monotonic()]
        for other, (_a, used) in list(_archives.items()):
            if time.monotonic() - used > IDLE_S:
                _archives.pop(other, None)
    return archive


def _connection(digest: str):
    path = files.path_of(digest)
    if path is None:
        return None
    with _registry_lock:
        entry = _open.get(digest)
        if entry is None:
            db = sqlite3.connect(f'file:{path}?mode=ro&immutable=1', uri=True, check_same_thread=False)
            entry = _open[digest] = [db, threading.Lock(), time.monotonic()]
        entry[2] = time.monotonic()
        _close_idle()
        return entry


def _close_idle():
    now = time.monotonic()
    for digest, entry in list(_open.items()):
        if now - entry[2] > IDLE_S and entry[1].acquire(blocking=False):
            try:
                entry[0].close()
            finally:
                entry[1].release()
            _open.pop(digest, None)


def forget(digest: str) -> None:
    """Close a file's connection (it was deleted)."""
    with _registry_lock:
        entry = _open.pop(digest, None)
        _archives.pop(digest, None)
    if entry is not None:
        with entry[1]:
            entry[0].close()


def tile(digest: str, z: int, x: int, y: int) -> bytes | None:
    """A tile's bytes (rows from the north in the address, from the south in the file), or None. Raises ``LookupError`` for a file
    that is not here."""
    if not (0 <= z <= 24 and 0 <= x < (1 << z) and 0 <= y < (1 << z)):
        return None
    if core.is_sha256(digest):
        archive = _archive(digest)
        if archive is not None:
            return archive.tile(z, x, y)
    entry = _connection(digest)
    if entry is None:
        raise LookupError(digest)
    with entry[1]:
        row = entry[0].execute('SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?',
                               (z, x, (1 << z) - 1 - y)).fetchone()
    return bytes(row[0]) if row else None


_described = {}                # digest -> (min zoom, max zoom, tile px), or None: a file never changes under its hash


def describe(digest: str) -> tuple[int, int, int] | None:
    """A file's levels and its tiles' size in pixels, ``(min zoom, max zoom, tile px)``, read from the file itself (never what a client
    says of it); None for a file with no tile that can be read. Raises ``LookupError`` for a file that is not here. For work drawn on
    the server from a layer (the strip charts), which tiles it asks for."""
    if digest in _described:
        return _described[digest]
    archive = _archive(digest) if core.is_sha256(digest) else None
    if archive is not None:
        # The PMTiles, where the layer has one (with a bucket, the only copy the server reads: docs/STORAGE.md §2.2).
        low, high = archive.header['min_zoom'], archive.header['max_zoom']
        data = archive.first_tile(high)
        row = (data,) if data is not None else None
    else:
        entry = _connection(digest)
        if entry is None:
            raise LookupError(digest)
        with entry[1]:
            low, high = entry[0].execute('SELECT MIN(zoom_level), MAX(zoom_level) FROM tiles').fetchone()
            row = entry[0].execute('SELECT tile_data FROM tiles WHERE zoom_level=? LIMIT 1', (high,)).fetchone() if high is not None else None
    found = None
    if row is not None and isinstance(low, int) and isinstance(high, int):
        try:
            from PIL import Image
            width, height = Image.open(io.BytesIO(bytes(row[0]))).size
            if width == height and core.MIN_TILE_PX <= width <= core.MAX_TILE_PX:
                found = (low, high, width)
        except Exception:  # noqa: BLE001 - a file whose tiles cannot be read is drawn as nothing
            found = None
    _described[digest] = found
    return found


def content_type(data: bytes) -> str:
    if data[:8] == b'\x89PNG\r\n\x1a\n':
        return 'image/png'
    if data[:3] == b'\xff\xd8\xff':
        return 'image/jpeg'
    if data[:4] == b'RIFF' and data[8:12] == b'WEBP':
        return 'image/webp'
    return 'application/octet-stream'


def reset():
    """For tests: close every connection."""
    with _registry_lock:
        entries = list(_open.values())
        _open.clear()
        _archives.clear()
        _described.clear()
    for db, lock, _used in entries:
        with lock:
            db.close()


def pmtiles_link(digest: str, secret: str, now=None) -> str | None:
    """Where a browser reads the layer's PMTiles by range, good for 6 to 12 hours and the same all through a 6-hour window; None for
    a layer that has none yet (kept before PMTiles, and not moved)."""
    kept = files.store()
    name = files.pmtiles_name(digest)
    if kept.where == 'local' and not kept.exists(name):
        return None
    return kept.link(name, WINDOW_S, secret=secret, now=now)


def download_link(digest: str, file_name: str, secret: str) -> str | None:
    """A presigned GET of the layer's MBTiles saved as ``file_name`` (the bucket only), or None."""
    kept = files.store()
    if kept.where != 'bucket' or not kept.in_bucket(files.mbtiles_name(digest)):
        return None
    return kept.link(files.mbtiles_name(digest), 600, secret=secret, download_name=file_name,
                     content_type='application/octet-stream')
