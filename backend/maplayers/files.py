"""Where map layers' files are kept, and when they go (docs/MAP_LAYERS.md §5), as documents' are (``documents/files.py``).

An MBTiles we wrote is kept under its SHA-256 in ``<MAP_LAYERS_DIR>/files/<aa>/<sha256>.mbtiles``, never in the database: one file
however many Library records and pack items name it, deleted once no live one does. Writing a file and committing the row that names
it, and deciding a file is named by nothing and deleting it, each happen under one lock (``held``), so a delete can never take a file
a new record is about to name. The lock is the process's, which holds while the API runs one worker (AGENTS.md §9).

A file is moved into place, never copied: what the conversion wrote is in ``incoming/`` under the same root, so on the same disk.
"""

from __future__ import annotations

import os
import shutil
import tempfile
import threading
import time

from . import core

SWEEP_MIN_AGE_S = 3600          # a file younger than this is never swept: a job moves it in a moment before its row commits
SWEEP_EVERY_S = 24 * 3600
_FIRST_SWEEP_AFTER_S = 600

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
    file that is gone. A bare local run keeps layers wherever it can."""
    from data_admin.volumes import on_container_disk
    from security_config import is_production

    if not is_production(environ):
        return None
    folder = environ.get('MAP_LAYERS_DIR')
    if not folder:
        return 'MAP_LAYERS_DIR is not set'
    if on_container_disk(folder):
        return f'MAP_LAYERS_DIR ({folder}) has no volume mounted over it, so it is on the container\'s own disk'
    return None


def files_dir() -> str:
    return os.path.join(root(), 'files')


def incoming_dir() -> str:
    return os.path.join(root(), 'incoming')


def path_for(digest: str) -> str:
    if not core.is_sha256(digest):
        raise ValueError('not a file name')
    return os.path.join(files_dir(), digest[:2], f'{digest}.mbtiles')


def path_of(digest) -> str | None:
    """The kept file's path, or None if it is not here (or ``digest`` is not a SHA-256)."""
    try:
        path = path_for(digest)
    except ValueError:
        return None
    return path if os.path.isfile(path) else None


def keep(source_path: str, digest: str) -> str:
    """Move a finished MBTiles into place under its hash. The caller holds ``held()`` until the row naming it is committed.
    A file already kept under that hash is the same file: the new one is dropped."""
    target = path_for(digest)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.isfile(target):
        os.unlink(source_path)
    else:
        os.replace(source_path, target)
    return target


def free_bytes(path: str | None = None) -> int:
    """Free space on the store's disk."""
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
    """Delete each file of ``digests`` that nothing live names any more; how many went. Called after the commit that let them go."""
    digests = {d for d in digests if core.is_sha256(d)}
    if not digests:
        return 0
    gone = 0
    with _lock:
        for digest in digests - _named(digests):
            try:
                os.unlink(path_for(digest))
                gone += 1
            except FileNotFoundError:
                continue
            from . import serve

            serve.forget(digest)
    return gone


def sweep(min_age_s=SWEEP_MIN_AGE_S, now=None) -> int:
    """Delete every kept file nothing live names, older than ``min_age_s``; how many went."""
    now = time.time() if now is None else now
    base = files_dir()
    if not os.path.isdir(base):
        return 0
    gone = 0
    with _lock:
        named = _named()
        for folder, _dirs, names in os.walk(base):
            for name in names:
                path = os.path.join(folder, name)
                digest = name[:-len('.mbtiles')] if name.endswith('.mbtiles') else None
                try:
                    if now - os.path.getmtime(path) < min_age_s:
                        continue
                    if digest is None or digest not in named:
                        os.unlink(path)
                        gone += 1
                except OSError:
                    continue
    return gone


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
    """Sweep once ten minutes after startup and then every day, where a deployment keeps layers (``MAP_LAYERS_DIR``)."""
    if not os.environ.get('MAP_LAYERS_DIR'):
        return None

    def run():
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
