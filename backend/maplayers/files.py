"""Where map layers' files are kept, and when they go (docs/MAP_LAYERS.md §5, docs/STORAGE.md §2), as documents' are
(``documents/files.py``).

A layer is two files under the hash of the MBTiles we made: ``<sha256>.pmtiles``, which the browser reads by byte range, and
``<sha256>.mbtiles``, for *Download MBTiles*. They are kept in ``storage``'s map layer store: on this machine
(``<MAP_LAYERS_DIR>/files/<aa>/``) or in the bucket (``maplayers/``), never in the database. One pair however many Library records and
pack items name it, deleted once no live one does. A layer kept before PMTiles has only its MBTiles until ``python -m storage migrate``
makes the other.

Writing the files and committing the row that names them, and deciding they are named by nothing and deleting them, each happen under
one lock (``held``), so a delete can never take a file a new record is about to name. The lock is the process's, which holds while the
API runs one worker (AGENTS.md §9). A bucket upload of up to 2 GB is too long to hold it through, so a job ``stage``s its files first,
and ``keep``, under the lock, checks they are still there and sends again only what a release took meanwhile.

``MAP_LAYERS_DIR/incoming/`` is the conversions' scratch, on this machine whichever store keeps the files.
"""

from __future__ import annotations

import os
import shutil
import tempfile
import threading

import storage
from storage import sweep as storage_sweep

from . import core

SWEEP_MIN_AGE_S = 3600          # a file younger than this is never swept: a job keeps it a moment before its row commits
SWEEP_EVERY_S = 24 * 3600
_FIRST_SWEEP_AFTER_S = 600
PMTILES = 'application/vnd.pmtiles'

_lock = threading.RLock()


def held():
    """The lock a write of a file and its row, or a release, holds."""
    return _lock


def root() -> str:
    """``MAP_LAYERS_DIR``, else a folder in the system's temp directory (a bare local run: lost on reboot)."""
    return os.environ.get('MAP_LAYERS_DIR') or os.path.join(tempfile.gettempdir(), 'ezpz-map-layers')


def store_problem(environ=os.environ) -> str | None:
    """Why this server could not keep a layer past a redeploy, in an administrator's words, or None. Only production asks: there a
    layer kept in the container's own disk is lost with the next container, while its record (in the database) stays and names a
    file that is gone. A bare local run keeps layers wherever it can. With a bucket the layers are kept there, and ``MAP_LAYERS_DIR``
    is only the conversions' scratch (docs/STORAGE.md)."""
    from data_admin.volumes import on_container_disk
    from security_config import is_production

    if not is_production(environ) or (environ.get('STORAGE_BACKEND') or '').strip().lower() == 's3':
        return None
    folder = environ.get('MAP_LAYERS_DIR')
    if not folder:
        return 'MAP_LAYERS_DIR is not set'
    if on_container_disk(folder):
        return f'MAP_LAYERS_DIR ({folder}) has no volume mounted over it, so it is on the container\'s own disk'
    return None


def incoming_dir() -> str:
    return os.path.join(root(), 'incoming')


def store():
    return storage.blobs('maplayers')


def pmtiles_name(digest: str) -> str:
    return f'{digest}.pmtiles'


def mbtiles_name(digest: str) -> str:
    return f'{digest}.mbtiles'


def digest_of(name: str) -> str | None:
    digest = name.split('.', 1)[0]
    return digest if core.is_sha256(digest) and name in (pmtiles_name(digest), mbtiles_name(digest)) else None


def has(digest) -> bool:
    """Whether the layer's files are kept (either of them: an old layer has only its MBTiles until it is moved)."""
    if not core.is_sha256(digest):
        return False
    kept = store()
    return kept.exists(pmtiles_name(digest)) or kept.exists(mbtiles_name(digest))


def path_of(digest) -> str | None:
    """The MBTiles on this machine's disk: kept here, or in the old folder while files move to the bucket; else None."""
    if not core.is_sha256(digest):
        return None
    kept = store()
    found = kept.local_path(mbtiles_name(digest)) if kept.where == 'local' else None
    if found is None and kept.where == 'bucket' and getattr(kept, 'legacy', None):
        found = kept.legacy.local_path(mbtiles_name(digest))
    return found


def pmtiles_beside(mbtiles_path: str) -> str:
    return os.path.splitext(mbtiles_path)[0] + '.pmtiles'


def make_pmtiles(mbtiles_path: str, tiles: dict, name: str = '') -> str:
    """The PMTiles beside an MBTiles, made if it is not there (a conversion makes it; this is for one made before)."""
    from . import pmtiles_file

    target = pmtiles_beside(mbtiles_path)
    if not os.path.isfile(target):
        partial = target + '.partial'
        pmtiles_file.from_mbtiles(mbtiles_path, partial, tiles, name)
        os.replace(partial, target)
    return target


def stage(mbtiles_path: str, digest: str, progress=None) -> None:
    """Before the lock: send a finished layer's two files to the bucket (nothing to do on this machine). Raises
    ``storage.StorageUnavailable`` when the bucket cannot take them."""
    kept = store()
    if kept.where != 'bucket':
        return
    pmtiles = pmtiles_beside(mbtiles_path)
    total = os.path.getsize(mbtiles_path) + os.path.getsize(pmtiles)
    done = 0

    def told(sent, _size):
        if progress:
            progress(done + sent, total)

    for name, path, content_type in ((pmtiles_name(digest), pmtiles, PMTILES),
                                     (mbtiles_name(digest), mbtiles_path, 'application/octet-stream')):
        if not kept.exists(name):
            kept.put_file(name, path, content_type, disposition='attachment', progress=told)
        done += os.path.getsize(path)


def keep(source_path: str, digest: str, tiles: dict | None = None) -> None:
    """Keep a finished MBTiles and its PMTiles (``pmtiles_beside``; made here if it is not there) under its hash. The caller
    holds ``held()`` until the row naming them is committed. A file already kept under that hash is the same file."""
    pmtiles = pmtiles_beside(source_path)
    if not os.path.isfile(pmtiles):
        if tiles is None:
            raise ValueError('a layer kept without its PMTiles needs its description, to make one')
        make_pmtiles(source_path, tiles)
    kept = store()
    if kept.where == 'local':
        kept.put_file(pmtiles_name(digest), pmtiles, move=True)
        kept.put_file(mbtiles_name(digest), source_path, move=True)
        return
    for name, path, content_type in ((pmtiles_name(digest), pmtiles, PMTILES),
                                     (mbtiles_name(digest), source_path, 'application/octet-stream')):
        if not kept.exists(name):
            kept.put_file(name, path, content_type, disposition='attachment')
    for path in (pmtiles, source_path):
        try:
            os.unlink(path)
        except OSError:
            pass


def free_bytes(path: str | None = None) -> int:
    """Free space on the scratch's disk (and on this machine's store's, which is the same disk)."""
    folder = path or root()
    os.makedirs(folder, exist_ok=True)
    return shutil.disk_usage(folder).free


def reserve_bytes() -> int:
    try:
        gb = float(os.environ.get('MAP_LAYERS_RESERVE_GB', core.DEFAULT_RESERVE_GB))
    except ValueError:
        gb = core.DEFAULT_RESERVE_GB
    return int(max(gb, 0) * 1024 ** 3)


def room_for(needed: int) -> bool:
    """Whether ``needed`` bytes would still leave the reserve free."""
    return free_bytes() - needed >= reserve_bytes()


def _named(digests=None) -> set[str]:
    """The hashes live layers name, of ``digests`` (or of all of them)."""
    from models import MissionPackItem, SavedMapLayer

    named = set()
    query = SavedMapLayer.query.filter(SavedMapLayer.deleted_at.is_(None))
    if digests is not None:
        query = query.filter(SavedMapLayer.tiles_sha256.in_(digests))
    named.update(d for (d,) in query.with_entities(SavedMapLayer.tiles_sha256) if d)
    items = MissionPackItem.query.filter(MissionPackItem.kind == 'maplayer', MissionPackItem.deleted_at.is_(None))
    for (data,) in items.with_entities(MissionPackItem.data):
        named.update(core.hashes_of(data))
    return named if digests is None else named & set(digests)


def release(digests) -> int:
    """Delete each layer of ``digests`` that nothing live names any more; how many files went. Called after the commit that let them
    go."""
    digests = {d for d in digests if core.is_sha256(d)}
    if not digests:
        return 0
    gone = 0
    with _lock:
        kept = store()
        for digest in digests - _named(digests):
            for name in (pmtiles_name(digest), mbtiles_name(digest)):
                if kept.delete(name):
                    gone += 1
            from . import serve

            serve.forget(digest)
    return gone


def sweep(min_age_s=SWEEP_MIN_AGE_S, now=None) -> int:
    """Delete every kept file nothing live names, older than ``min_age_s``; how many went (``storage.sweep``: it holds back rather
    than take most of what is kept)."""
    with _lock:
        return storage_sweep.run('maplayers', store(), _named(), digest_of, min_age_s=min_age_s, now=now)


def hashes_held_by(user_id) -> set[str]:
    """Every file the account's layers name: its Library's, and those of the packs it owns. Read before the account is deleted, and
    released after: a file still named (a pack handed on, a copy) stays."""
    from models import MissionPack, MissionPackItem, SavedMapLayer

    found = {d for (d,) in SavedMapLayer.query.filter_by(user_id=user_id).with_entities(SavedMapLayer.tiles_sha256) if d}
    items = (MissionPackItem.query.join(MissionPack, MissionPack.id == MissionPackItem.pack_id)
             .filter(MissionPack.owner_id == user_id, MissionPackItem.kind == 'maplayer')
             .with_entities(MissionPackItem.data))
    for (data,) in items:
        found.update(core.hashes_of(data))
    return found


def pack_hashes(pack_id) -> set[str]:
    """Every file a pack's layers name, read before the pack is deleted."""
    from models import MissionPackItem

    found = set()
    for (data,) in MissionPackItem.query.filter_by(pack_id=pack_id, kind='maplayer').with_entities(MissionPackItem.data):
        found.update(core.hashes_of(data))
    return found


def start_sweeping(app):
    """Sweep once ten minutes after startup and then every day, where a deployment keeps layers (``MAP_LAYERS_DIR``, or a bucket)."""
    if not os.environ.get('MAP_LAYERS_DIR') and not storage.in_bucket():
        return None

    def run():
        import time

        time.sleep(_FIRST_SWEEP_AFTER_S)
        while True:
            try:
                with app.app_context():
                    gone = sweep()
                if gone:
                    app.logger.info('map layers: swept %d file(s) nothing names', gone)
            except Exception:  # noqa: BLE001 - a sweep that fails is tried again tomorrow
                app.logger.exception('map layers: the sweep failed')
            time.sleep(SWEEP_EVERY_S)

    thread = threading.Thread(target=run, name='map-layers-sweep', daemon=True)
    thread.start()
    return thread
