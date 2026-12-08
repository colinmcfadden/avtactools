"""One kind of user file, kept on this machine's disk or in the bucket (docs/STORAGE.md §2.6).

A kind's files are named by their content: ``<sha256>`` for a document's PDF or text and a survey's photo or PDF,
``<sha256>.pmtiles`` and ``<sha256>.mbtiles`` for a map layer. A name is checked before it reaches a path or a key. ``LocalBlobs``
keeps them where each kind always has (``<root>/<aa>/<name>``); ``BucketBlobs`` keeps them in the bucket under the kind's prefix,
reading through the VM's cache where the kind has one, and from the old local folder while files are moved (D6).

What exists in the bucket is remembered for the process (a name's content never changes, and only this process deletes), so a signed
link asks the bucket nothing once a file has been seen. A delete in the bucket is a move to ``trash/<yyyy-mm-dd>/``, which the bucket's
lifecycle rule empties after 30 days: R2 keeps no versions, so this is how a deletion is taken back.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import shutil
import tempfile
import threading
import time
from datetime import datetime, timezone

from .s3 import StorageError

KINDS = ('documents', 'surveys', 'maplayers', 'uploads')
PREFIX = {'documents': 'documents/', 'surveys': 'surveys/', 'maplayers': 'maplayers/', 'uploads': 'uploads/'}
_NAMES = {
    'documents': re.compile(r'^[0-9a-f]{64}\Z'),
    'surveys': re.compile(r'^[0-9a-f]{64}\Z'),
    'maplayers': re.compile(r'^[0-9a-f]{64}\.(pmtiles|mbtiles)\Z'),
    'uploads': re.compile(r'^[A-Za-z0-9_-]{1,40}/source\Z'),
}
WINDOW_S = 6 * 3600            # a long link's date is the start of its 6-hour window, so it is the same all through the window
MISSING_FOR_S = 600            # how long a name the bucket did not have is taken as still missing


def check_name(kind: str, name) -> str:
    if kind not in _NAMES or not isinstance(name, str) or not _NAMES[kind].match(name):
        raise ValueError(f'not a {kind} name')
    return name


def window_start(now: float | None = None) -> float:
    now = time.time() if now is None else now
    return (int(now) // WINDOW_S) * WINDOW_S


# -- Signed links for files on this machine (local storage, and old folders while files move) ----------------------------

def _link_signature(secret: str, kind: str, name: str, ends: int) -> str:
    key = hmac.new(secret.encode('utf-8'), b'ezpz stored files', hashlib.sha256).digest()
    mac = hmac.new(key, f'{kind}|{name}|{ends}'.encode('ascii'), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(mac[:24]).decode('ascii')


def local_token(secret: str, kind: str, name: str, ends: int) -> str:
    return f'{ends:x}.{_link_signature(secret, kind, name, ends)}'


def check_local_token(secret: str, kind: str, name: str, value: str, now: float | None = None) -> bool:
    now = time.time() if now is None else now
    try:
        ends_text, signature = value.split('.', 1)
        ends = int(ends_text, 16)
    except (ValueError, AttributeError):
        return False
    if ends <= now or ends > now + 2 * WINDOW_S + 60:
        return False
    return hmac.compare_digest(signature, _link_signature(secret, kind, name, ends))


class LocalBlobs:
    """A kind's files under ``root``, as ``<aa>/<name>``, each written whole and renamed into place."""

    where = 'local'

    def __init__(self, kind: str, root: str):
        self.kind = kind
        self.root = os.path.abspath(root)

    def path(self, name: str) -> str:
        check_name(self.kind, name)
        return os.path.join(self.root, name[:2], name)

    def exists(self, name: str) -> bool:
        return os.path.isfile(self.path(name))

    def size(self, name: str) -> int | None:
        try:
            return os.path.getsize(self.path(name))
        except OSError:
            return None

    def put_bytes(self, name: str, data: bytes, content_type=None, disposition=None) -> None:
        path = self.path(name)
        if os.path.isfile(path):
            return  # the same bytes: a name says its content
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd, temporary = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.incoming-')
        try:
            with os.fdopen(fd, 'wb') as out:
                out.write(data)
                out.flush()
                os.fsync(out.fileno())
            os.replace(temporary, path)
        except BaseException:
            _unlink(temporary)
            raise

    def put_file(self, name: str, source: str, content_type=None, disposition=None, progress=None, move=False) -> None:
        path = self.path(name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if os.path.isfile(path):
            if move:
                _unlink(source)
            return
        if move:
            os.replace(source, path)
        else:
            fd, temporary = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.incoming-')
            os.close(fd)
            try:
                shutil.copyfile(source, temporary)
                os.replace(temporary, path)
            except BaseException:
                _unlink(temporary)
                raise

    def get_bytes(self, name: str) -> bytes | None:
        try:
            with open(self.path(name), 'rb') as source:
                return source.read()
        except FileNotFoundError:
            return None

    def read_range(self, name: str, start: int, length: int) -> bytes:
        try:
            with open(self.path(name), 'rb') as source:
                source.seek(start)
                return source.read(length)
        except FileNotFoundError:
            raise LookupError(name) from None

    def local_path(self, name: str) -> str | None:
        path = self.path(name)
        return path if os.path.isfile(path) else None

    def delete(self, name: str) -> bool:
        return _unlink(self.path(name))

    def list(self):
        """``(name, size, modified)`` of every file kept, and of any half-written one (``.incoming-…``, as its path's base)."""
        if not os.path.isdir(self.root):
            return
        for folder, _dirs, names in os.walk(self.root):
            for name in names:
                path = os.path.join(folder, name)
                try:
                    stat = os.stat(path)
                except OSError:
                    continue
                yield name, stat.st_size, stat.st_mtime

    def remove_stray(self, name: str) -> bool:
        """Delete a listed file that is not a kept one (a half-written ``.incoming-`` or a stray), by its base name."""
        if '/' in name or '\\' in name or name in ('', '.', '..'):
            return False
        for folder, _dirs, names in os.walk(self.root):
            if name in names:
                return _unlink(os.path.join(folder, name))
        return False

    def link(self, name: str, expires: int, *, secret: str, download_name=None, content_type=None, now=None) -> str:
        """An address under the API's base (``/storage-files/…``) good for 6 to 12 hours, answered with ranges by
        ``routes/storage_routes``. ``expires`` is taken as at least that long: a local link is only ever for development or the
        old folders, and a stable address keeps the browser's cache."""
        check_name(self.kind, name)
        ends = int(window_start(now) + 2 * WINDOW_S)
        url = f'/storage-files/{self.kind}/{name}/{local_token(secret, self.kind, name, ends)}'
        return url + (f'?download={_quote(download_name)}' if download_name else '')


_seen = set()                  # bucket keys known to exist
_missing = {}                  # bucket key -> when it was found missing
_memo_lock = threading.Lock()


def forget_all():
    """For tests: forget what exists."""
    with _memo_lock:
        _seen.clear()
        _missing.clear()


class BucketBlobs:
    """A kind's files in the bucket, under ``PREFIX[kind]``."""

    where = 'bucket'

    def __init__(self, kind: str, client, cache=None, legacy: LocalBlobs | None = None):
        self.kind = kind
        self.client = client
        self.cache = cache
        self.legacy = legacy
        self.prefix = PREFIX[kind]

    def key(self, name: str) -> str:
        return self.prefix + check_name(self.kind, name)

    def _ident(self, key):
        return (self.client.base, self.client.bucket, key)

    def _known(self, key, there: bool | None):
        ident = self._ident(key)
        with _memo_lock:
            if there is True:
                _seen.add(ident)
                _missing.pop(ident, None)
            elif there is False:
                _seen.discard(ident)
                _missing[ident] = time.monotonic()
            else:
                _seen.discard(ident)
                _missing.pop(ident, None)

    def in_bucket(self, name: str) -> bool:
        key = self.key(name)
        ident = self._ident(key)
        with _memo_lock:
            if ident in _seen:
                return True
            missed = _missing.get(ident)
            if missed is not None and time.monotonic() - missed < MISSING_FOR_S:
                return False
        there = self.client.head(key) is not None
        self._known(key, there)
        return there

    def exists(self, name: str) -> bool:
        return self.in_bucket(name) or bool(self.legacy and self.legacy.exists(name))

    def size(self, name: str) -> int | None:
        found = self.client.head(self.key(name))
        if found is not None:
            self._known(self.key(name), True)
            return found['size']
        return self.legacy.size(name) if self.legacy else None

    def put_bytes(self, name: str, data: bytes, content_type=None, disposition=None) -> None:
        key = self.key(name)
        self.client.put_bytes(key, data, content_type, disposition)
        self._known(key, True)
        if self.cache is not None:
            try:
                self.cache.put_bytes(key, data)
            except OSError:
                pass  # the cache is only ever a copy

    def put_file(self, name: str, source: str, content_type=None, disposition=None, progress=None, move=False) -> None:
        key = self.key(name)
        self.client.put_file(key, source, os.path.getsize(source), content_type, disposition, progress)
        self._known(key, True)
        if move:
            _unlink(source)

    def get_bytes(self, name: str) -> bytes | None:
        key = self.key(name)
        if self.cache is not None:
            cached = self.cache.get(key)
            if cached:
                try:
                    with open(cached, 'rb') as source:
                        return source.read()
                except OSError:
                    pass
        data = self.client.get(key)
        if data is not None:
            self._known(key, True)
            if self.cache is not None:
                try:
                    self.cache.put_bytes(key, data)
                except OSError:
                    pass
            return data
        return self.legacy.get_bytes(name) if self.legacy else None

    def read_range(self, name: str, start: int, length: int) -> bytes:
        data = self.client.get(self.key(name), start, length)
        if data is not None:
            return data
        if self.legacy:
            return self.legacy.read_range(name, start, length)
        raise LookupError(name)

    def local_path(self, name: str) -> str | None:
        """A path on this machine holding the file: the cache's (downloading it on a miss), else the old folder's; None when it is
        nowhere. Only for a kind with a cache."""
        key = self.key(name)
        if self.cache is not None:
            cached = self.cache.get(key)
            if cached:
                return cached
            temporary = self.cache.temporary(key)
            try:
                if self.client.download(key, temporary):
                    self._known(key, True)
                    return self.cache.keep(key, temporary)
            finally:
                _unlink(temporary)
        return self.legacy.local_path(name) if self.legacy else None

    def delete(self, name: str) -> bool:
        """Move the file to ``trash/<today>/`` (the copy first: an object whose copy failed is not deleted)."""
        key = self.key(name)
        gone = False
        if self.client.head(key) is not None:
            day = datetime.now(timezone.utc).strftime('%Y-%m-%d')
            self.client.copy(key, f'trash/{day}/{key}')
            self.client.delete(key)
            gone = True
        self._known(key, None)
        if self.cache is not None:
            try:
                self.cache.drop(key)
            except (OSError, ValueError):
                pass
        if self.legacy and self.legacy.delete(name):
            gone = True
        return gone

    def list(self):
        for item in self.client.list(self.prefix):
            yield item.key[len(self.prefix):], item.size, item.modified

    def link(self, name: str, expires: int, *, secret: str = '', download_name=None, content_type=None, now=None) -> str | None:
        """A presigned GET, or the old folder's local link while the file has not been moved; None when it is in neither.

        ``expires`` of an hour or more makes a link that lasts 6 to 12 hours and is the same all through a 6-hour window, as a map
        layer's tiles are read by many people; less makes one good for ``expires`` from now."""
        if not self.in_bucket(name):
            if self.legacy and self.legacy.exists(name):
                return self.legacy.link(name, expires, secret=secret, download_name=download_name, now=now)
            return None
        params = []
        if download_name:
            params.append(('response-content-disposition', attachment(download_name)))
        if content_type:
            params.append(('response-content-type', content_type))
        if expires >= 3600:
            at, expires = datetime.fromtimestamp(window_start(now), timezone.utc), 2 * WINDOW_S
        else:
            at = datetime.fromtimestamp(time.time() if now is None else now, timezone.utc)
        return self.client.presign('GET', self.key(name), expires, params=params, at=at)


def attachment(filename: str) -> str:
    """``Content-Disposition`` for a download saved as ``filename``: a plain ASCII name, and the whole name in UTF-8 beside it."""
    from urllib.parse import quote

    plain = ''.join(ch if 32 <= ord(ch) < 127 and ch not in '"\\' else '_' for ch in filename) or 'file'
    return f'attachment; filename="{plain}"; filename*=UTF-8\'\'{quote(filename, safe="")}'


def _quote(value: str) -> str:
    from urllib.parse import quote

    return quote(value, safe='')


def _unlink(path) -> bool:
    try:
        os.unlink(path)
        return True
    except OSError:
        return False


__all__ = ['KINDS', 'PREFIX', 'LocalBlobs', 'BucketBlobs', 'StorageError', 'check_name', 'attachment', 'local_token',
           'check_local_token', 'window_start', 'forget_all']
