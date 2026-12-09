"""Where users' files are kept: this machine's disk, or a bucket (docs/STORAGE.md).

``STORAGE_BACKEND`` chooses: ``local`` (the default) keeps each kind where it always was (``DOCUMENTS_DIR``, ``SURVEY_ASSETS_DIR``,
``MAP_LAYERS_DIR``), so a developer's machine and the tests need no bucket; ``s3`` keeps them in the bucket the ``S3_*`` settings
name, the VM keeping a cache (``STORAGE_CACHE_DIR``) and its conversions' scratch. Settings are read afresh on each call, so a test (or
a changed setting) is seen without a restart; the bucket's client is made once per setting.

Stdlib and ``requests`` only, so the conversion's own process and the migration command can use it without the app.
"""

from __future__ import annotations

import os
import tempfile
import threading

from .stores import KINDS, BucketBlobs, LocalBlobs, StorageError, check_name  # noqa: F401
from .cache import DiskCache
from .s3 import S3Client, StorageUnavailable  # noqa: F401

DEFAULT_CACHE_GB = 20

_clients = {}
_clients_lock = threading.Lock()


class NotConfigured(ValueError):
    pass


def backend() -> str:
    value = (os.environ.get('STORAGE_BACKEND') or 'local').strip().lower()
    return value if value in ('local', 's3') else 'local'


def in_bucket() -> bool:
    return backend() == 's3'


def local_root(kind: str) -> str:
    """Where a kind is kept on this machine: its own setting, else a folder in the system's temp directory (a bare local run)."""
    temp = tempfile.gettempdir()
    if kind == 'documents':
        return os.environ.get('DOCUMENTS_DIR') or os.path.join(temp, 'ezpz-documents')
    if kind == 'surveys':
        return os.environ.get('SURVEY_ASSETS_DIR') or os.path.join(temp, 'ezpz-survey-assets')
    if kind == 'maplayers':
        return os.path.join(os.environ.get('MAP_LAYERS_DIR') or os.path.join(temp, 'ezpz-map-layers'), 'files')
    raise ValueError(f'no local folder for {kind}')


_LEGACY_SETTING = {'documents': 'DOCUMENTS_DIR', 'surveys': 'SURVEY_ASSETS_DIR', 'maplayers': 'MAP_LAYERS_DIR'}


def legacy(kind: str) -> LocalBlobs | None:
    """With a bucket, the kind's old folder while files are moved (D6): only where its setting names one that is there."""
    setting = _LEGACY_SETTING.get(kind)
    if not setting or not os.environ.get(setting):
        return None
    root = local_root(kind)
    return LocalBlobs(kind, root) if os.path.isdir(root) else None


def settings() -> dict:
    return {
        'endpoint': (os.environ.get('S3_ENDPOINT') or '').strip(),
        'bucket': (os.environ.get('S3_BUCKET') or '').strip(),
        'region': (os.environ.get('S3_REGION') or 'auto').strip() or 'auto',
        'access_key': (os.environ.get('S3_ACCESS_KEY_ID') or '').strip(),
        'secret': (os.environ.get('S3_SECRET_ACCESS_KEY') or '').strip(),
    }


def problems() -> list[str]:
    """What is missing for the bucket, in words (never a secret's value); empty when it is set, or not asked for."""
    if not in_bucket():
        return []
    found = settings()
    named = {'endpoint': 'S3_ENDPOINT', 'bucket': 'S3_BUCKET', 'access_key': 'S3_ACCESS_KEY_ID', 'secret': 'S3_SECRET_ACCESS_KEY'}
    missing = [setting for field, setting in named.items() if not found[field]]
    if found['endpoint'] and not found['endpoint'].startswith(('https://', 'http://')):
        missing.append('S3_ENDPOINT (an https:// address)')
    return [f'{name} is not set' for name in missing]


def client() -> S3Client:
    """The bucket's client, made once for its settings."""
    found = settings()
    missing = problems()
    if missing:
        raise NotConfigured('; '.join(missing))
    ident = tuple(found.values())
    with _clients_lock:
        made = _clients.get(ident)
        if made is None:
            made = _clients[ident] = S3Client(found['endpoint'], found['bucket'], found['access_key'], found['secret'],
                                              found['region'])
        return made


def cache_root() -> str:
    return os.environ.get('STORAGE_CACHE_DIR') or os.path.join(tempfile.gettempdir(), 'ezpz-storage-cache')


def cache_bytes() -> int:
    try:
        gb = float(os.environ.get('STORAGE_CACHE_GB', DEFAULT_CACHE_GB))
    except ValueError:
        gb = DEFAULT_CACHE_GB
    return int(max(gb, 0) * 1024 ** 3)


_caches = {}


def cache() -> DiskCache:
    ident = (cache_root(), cache_bytes())
    with _clients_lock:
        made = _caches.get(ident)
        if made is None:
            made = _caches[ident] = DiskCache(*ident)
        return made


def blobs(kind: str):
    """The store of one kind of file, as the settings say now."""
    if kind not in KINDS:
        raise ValueError(f'no such kind: {kind}')
    if not in_bucket():
        if kind == 'uploads':
            raise ValueError('uploads are kept in the bucket only')
        return LocalBlobs(kind, local_root(kind))
    return BucketBlobs(kind, client(), cache=cache() if kind in ('documents', 'surveys') else None, legacy=legacy(kind))


def max_bytes() -> int | None:
    """``STORAGE_MAX_GB``: the deployment's cap (D9), or None."""
    value = (os.environ.get('STORAGE_MAX_GB') or '').strip()
    if not value:
        return None
    try:
        gb = float(value)
    except ValueError:
        return None
    return int(gb * 1024 ** 3) if gb > 0 else None


def reset():
    """For tests: forget the clients, the caches and what exists."""
    from .stores import forget_all

    with _clients_lock:
        _clients.clear()
        _caches.clear()
    forget_all()
