"""Uploads in pieces, and the job that makes each into a map layer (docs/MAP_LAYERS.md §6.1, §6.2).

An upload is a folder ``<MAP_LAYERS_DIR>/incoming/<id>/``: ``upload.json`` (who, what, where it goes, how it stands), ``source`` (the
file, each 32 MB piece written at its place, so pieces may come in any order and one sent again is the same piece), and while it
converts ``out.mbtiles``, ``progress.json`` and ``result.json`` (``maplayers.convert``'s). Everything about an upload is on the disk,
so an API restarted mid-job takes its queue up again (``start``), and a job finishes whether or not anybody is asking: the file is up,
and nothing is lost by making it.

Things to keep true:
- **One job at a time**, on one thread, each in a process of its own (``maplayers.convert``), waiting while an analysis runs. The
  queue is this process's, which holds while the API runs one worker (AGENTS.md §9).
- **What a job makes is named before it is kept**: ``finish`` hands the file to ``complete`` (the Library's or the pack's, given by
  the routes), which moves it into the store and commits the row naming it under ``files.held()``; a refusal there (the Library full,
  the pack finished meanwhile) is the job's failure, in words, and the file goes.
- **Nothing is left behind**: the source and the output go when the job ends; the folder (``upload.json`` alone) is kept a day so a
  page asking how it ended is told, and an upload never finished is swept after a day.
"""

from __future__ import annotations

import json
import logging
import os
import secrets
import shutil
import subprocess
import sys
import threading
import time
from collections import deque
from datetime import datetime, timezone

from . import core, files

log = logging.getLogger(__name__)

BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WALL_SECONDS = 95 * 60          # a conversion's wall clock (its CPU is capped at 90 minutes)
KEPT_ENDED_S = 24 * 3600        # how long an ended upload's state is kept to be asked about
UNFINISHED_S = 24 * 3600        # an upload not finished in this long is swept
ENDED = ('done', 'failed', 'cancelled')
OPEN = ('receiving', 'queued', 'converting')

_lock = threading.RLock()       # guards the folders' state files and everything below
_queue = deque()                # upload ids waiting, oldest first
_running = None                 # (id, process) of the one being made
_stop = set()                   # ids whose job is to stop
_worker = None
_app = None
_complete = None                # (upload, tiles, path) -> the record's or the item's description; raises MapLayerError


class UploadError(core.MapLayerError):
    pass


def _now():
    return time.time()


def _iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def folder_of(upload_id: str) -> str:
    if not isinstance(upload_id, str) or not upload_id.replace('-', '').replace('_', '').isalnum() or len(upload_id) > 40:
        raise UploadError('Not found', 'not_found', 404)
    return os.path.join(files.incoming_dir(), upload_id)


def _read(upload_id: str) -> dict | None:
    try:
        with open(os.path.join(folder_of(upload_id), 'upload.json'), encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError, UploadError):
        return None


def _write(upload: dict) -> None:
    upload['updated'] = _now()
    path = os.path.join(folder_of(upload['id']), 'upload.json')
    temporary = f'{path}.tmp'
    with open(temporary, 'w', encoding='utf-8') as f:
        json.dump(upload, f)
    os.replace(temporary, path)


def _all() -> list[dict]:
    base = files.incoming_dir()
    if not os.path.isdir(base):
        return []
    found = []
    for name in os.listdir(base):
        upload = _read(name)
        if upload is not None:
            found.append(upload)
    return found


def _chunks(size: int) -> int:
    return max(1, -(-size // core.CHUNK_BYTES))


# -- Uploads -------------------------------------------------------------------------

def find(user_id: int, upload_id: str) -> dict | None:
    with _lock:
        upload = _read(upload_id)
        return upload if upload is not None and upload.get('user_id') == user_id else None


def matching(user_id: int, target: dict) -> dict | None:
    """The caller's upload for the same target (a Library record's ``client_uuid``, or a pack's item), not cancelled or failed."""
    with _lock:
        for upload in _all():
            if upload.get('user_id') == user_id and upload.get('target') == target and upload.get('state') not in ('failed', 'cancelled'):
                return upload
    return None


def open_uploads(user_id: int) -> list[dict]:
    with _lock:
        return [u for u in _all() if u.get('user_id') == user_id and u.get('state') in OPEN]


def recent(user_id: int, since_s: float = 3600) -> list[dict]:
    """The caller's uploads not ended, and those that ended within ``since_s``: what a page reloaded lists."""
    cut = _now() - since_s
    with _lock:
        mine = [u for u in _all() if u.get('user_id') == user_id and (u.get('state') in OPEN or u.get('updated', 0) >= cut)]
    return sorted(mine, key=lambda u: u.get('created', 0))


def create(user_id: int, name: str, file_name: str, size: int, target: dict) -> dict:
    """A new upload, its folder made and its file the size it will be. The routes have checked the caller may."""
    if len(open_uploads(user_id)) >= core.MAX_OPEN_UPLOADS:
        raise UploadError(f'You have {core.MAX_OPEN_UPLOADS} map layers on their way already: let one finish first.',
                          'too_many_uploads', 429)
    if files.store_problem() is not None:
        # A layer made here would be gone with the next redeploy, its record left naming nothing.
        raise UploadError('Map layers cannot be kept on this server yet: its storage for them is not set up. Ask an administrator.',
                          'no_store', 503)
    if not files.room_for(size * 3):
        raise UploadError('The server has no room for this map layer just now.', 'no_room', 503)
    upload_id = secrets.token_urlsafe(12)
    folder = folder_of(upload_id)
    os.makedirs(folder)
    with open(os.path.join(folder, 'source'), 'wb') as f:
        f.truncate(size)
    upload = {
        'id': upload_id, 'user_id': user_id, 'name': name, 'file_name': (file_name or '')[:255], 'size': size,
        'chunk_bytes': core.CHUNK_BYTES, 'chunks': _chunks(size), 'received': [], 'state': 'receiving',
        'target': target, 'kind': None, 'stage': None, 'done': 0, 'total': 0, 'code': None, 'error': None,
        'result': None, 'created': _now(),
    }
    with _lock:
        _write(upload)
    return upload


def write_chunk(upload: dict, index: int, stream, length: int | None) -> dict:
    """Write piece ``index`` from ``stream``: it must be exactly its size (the last may be shorter)."""
    if upload.get('state') != 'receiving':
        raise UploadError('This upload is not taking pieces any more.', 'not_receiving', 409)
    if not isinstance(index, int) or not 0 <= index < upload['chunks']:
        raise UploadError('There is no such piece of this upload.', 'bad_chunk', 400)
    expected = min(upload['chunk_bytes'], upload['size'] - index * upload['chunk_bytes'])
    if length is not None and length != expected:
        raise UploadError(f'Piece {index} must be {expected} bytes.', 'bad_chunk', 400)
    data = stream.read(expected + 1)
    if len(data) != expected:
        raise UploadError(f'Piece {index} must be {expected} bytes.', 'bad_chunk', 400)
    path = os.path.join(folder_of(upload['id']), 'source')
    fd = os.open(path, os.O_WRONLY)
    try:
        os.pwrite(fd, data, index * upload['chunk_bytes'])
    finally:
        os.close(fd)
    with _lock:
        current = _read(upload['id'])
        if current is None or current.get('state') != 'receiving':
            raise UploadError('This upload is not taking pieces any more.', 'not_receiving', 409)
        if index not in current['received']:
            current['received'].append(index)
            current['received'].sort()
        _write(current)
        return current


def finish(upload: dict) -> dict:
    """Every piece is in: what it is, read from its first bytes, and the job queued."""
    with _lock:
        upload = _read(upload['id']) or upload
        if upload.get('state') != 'receiving':
            return upload
        missing = [i for i in range(upload['chunks']) if i not in upload['received']]
        if missing:
            raise UploadError(f'{len(missing)} of this upload\'s pieces have not arrived.', 'incomplete', 409)
        with open(os.path.join(folder_of(upload['id']), 'source'), 'rb') as f:
            kind = core.kind_of(f.read(1024))
        if kind is None:
            _end(upload, 'failed', 'not_a_layer', 'This is not an MBTiles, GeoTIFF or PDF file.')
            raise UploadError('This is not an MBTiles, GeoTIFF or PDF file.', 'not_a_layer', 415)
        if not files.room_for(upload['size'] * 2):
            raise UploadError('The server has no room for this map layer just now.', 'no_room', 503)
        upload.update(kind=kind, state='queued', stage=None, done=0, total=0)
        _write(upload)
        _queue.append(upload['id'])
    _wake()
    return upload


def _remove_work(upload_id: str, keep_source=False) -> None:
    folder = folder_of(upload_id)
    for name in (() if keep_source else ('source',)) + ('out.mbtiles', 'progress.json', 'result.json', 'page.tif'):
        try:
            os.unlink(os.path.join(folder, name))
        except FileNotFoundError:
            pass


def _end(upload: dict, state: str, code=None, message=None, result=None) -> None:
    upload.update(state=state, code=code, error=message, result=result)
    _write(upload)
    _remove_work(upload['id'])


def cancel(upload: dict) -> dict:
    with _lock:
        upload = _read(upload['id']) or upload
        if upload.get('state') in ENDED:
            return upload
        if _running is not None and _running[0] == upload['id']:
            _stop.add(upload['id'])
            return upload
        try:
            _queue.remove(upload['id'])
        except ValueError:
            pass
        _end(upload, 'cancelled')
        return upload


def status(upload: dict) -> dict:
    """How an upload stands, as the routes answer it."""
    with _lock:
        upload = _read(upload['id']) or upload
        ahead = None
        if upload.get('state') == 'queued':
            waiting = list(_queue)
            ahead = (waiting.index(upload['id']) if upload['id'] in waiting else 0) + (1 if _running else 0)
        stage, done, total = upload.get('stage'), upload.get('done', 0), upload.get('total', 0)
        if upload.get('state') == 'converting':
            try:
                with open(os.path.join(folder_of(upload['id']), 'progress.json'), encoding='utf-8') as f:
                    progress = json.load(f)
                stage, done, total = progress.get('stage'), progress.get('done', 0), progress.get('total', 0)
            except (OSError, ValueError):
                pass
    body = {
        'id': upload['id'], 'name': upload['name'], 'file_name': upload['file_name'], 'size': upload['size'],
        'chunk_bytes': upload['chunk_bytes'], 'chunks': upload['chunks'], 'received': upload['received'],
        'state': upload['state'], 'kind': upload.get('kind'), 'stage': stage, 'done': done, 'total': total, 'ahead': ahead,
        'created_at': _iso(upload['created']),
    }
    target = upload.get('target') or {}
    if target.get('kind') == 'pack':
        body['pack'], body['item'] = target.get('pack'), target.get('item')
    else:
        body['client_uuid'] = target.get('client_uuid')
    if upload.get('state') == 'failed':
        body['code'], body['error'] = upload.get('code'), upload.get('error')
    if upload.get('result') is not None:
        body['result'] = upload['result']
    return body


# -- The job ---------------------------------------------------------------------------

def _wait_for_analysis():
    try:
        import terrain_tiles

        terrain_tiles.wait_while_analysing()
    except Exception:  # noqa: BLE001 - outside the API (a test), there is nothing to wait for
        pass


def _convert(upload: dict) -> dict:
    """Run the conversion's process for an upload and read its answer."""
    folder = folder_of(upload['id'])
    out = os.path.join(folder, 'out.mbtiles')
    command = [sys.executable, '-m', 'maplayers.convert', upload['kind'], os.path.join(folder, 'source'), out, folder,
               upload['name']]
    with open(os.path.join(folder, 'convert.log'), 'wb') as log_file:
        process = subprocess.Popen(command, cwd=BACKEND, stdin=subprocess.DEVNULL, stdout=log_file, stderr=log_file,
                                   start_new_session=True)
        with _lock:
            global _running
            _running = (upload['id'], process)
        started = time.monotonic()
        try:
            while process.poll() is None:
                if upload['id'] in _stop or time.monotonic() - started > WALL_SECONDS:
                    _kill(process)
                    if upload['id'] in _stop:
                        return {'ok': False, 'cancelled': True}
                    return {'ok': False, 'code': 'too_slow', 'message': 'Making this map layer took too long, so it was stopped.'}
                time.sleep(0.5)
        finally:
            with _lock:
                _running = None
    try:
        with open(os.path.join(folder, 'result.json'), encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        log.warning('map layers: the conversion of %s ended (%s) with no answer', upload['id'], process.returncode)
        return {'ok': False, 'code': 'unreadable', 'message': 'This file could not be read as a map layer.'}


def _kill(process):
    try:
        os.killpg(process.pid, 9)
    except (OSError, AttributeError):
        process.kill()
    process.wait()


def _run(upload_id: str) -> None:
    with _lock:
        upload = _read(upload_id)
        if upload is None or upload.get('state') != 'queued':
            return
        upload.update(state='converting', stage='starting', done=0, total=0)
        _write(upload)
    _wait_for_analysis()
    answer = _convert(upload)
    with _lock:
        upload = _read(upload_id) or upload
        stopped = upload_id in _stop
        _stop.discard(upload_id)
        if stopped or answer.get('cancelled'):
            _end(upload, 'cancelled')
            return
        if not answer.get('ok'):
            _end(upload, 'failed', answer.get('code') or 'unreadable', answer.get('message') or 'This file could not be read.')
            return
    out = os.path.join(folder_of(upload_id), 'out.mbtiles')
    try:
        tiles = core.check_tiles(answer.get('tiles'))
        if os.path.getsize(out) != tiles['bytes']:
            raise ValueError('the file is not the size described')
        result = _complete(upload, tiles, out)
    except core.MapLayerError as error:
        with _lock:
            _end(upload, 'failed', error.code, str(error))
        return
    except Exception:  # noqa: BLE001 - logged, and said in words
        log.exception('map layers: keeping %s failed', upload_id)
        with _lock:
            _end(upload, 'failed', 'not_kept', 'The map layer was made but could not be kept. Try again.')
        return
    with _lock:
        _end(upload, 'done', result=result)


def _work():
    while True:
        with _lock:
            upload_id = _queue.popleft() if _queue else None
        if upload_id is None:
            _wake_event.wait(30)
            _wake_event.clear()
            continue
        try:
            if _app is not None:
                with _app.app_context():
                    _run(upload_id)
            else:
                _run(upload_id)
        except Exception:  # noqa: BLE001 - one job's failure never ends the worker
            log.exception('map layers: the job %s failed', upload_id)
            with _lock:
                upload = _read(upload_id)
                if upload is not None and upload.get('state') not in ENDED:
                    _end(upload, 'failed', 'unreadable', 'This file could not be read as a map layer.')


_wake_event = threading.Event()


def _wake():
    global _worker
    with _lock:
        if _worker is None or not _worker.is_alive():
            _worker = threading.Thread(target=_work, name='map-layer-jobs', daemon=True)
            _worker.start()
    _wake_event.set()


def sweep(now=None) -> int:
    """Remove ended uploads a day old and uploads never finished in a day; how many went."""
    now = _now() if now is None else now
    gone = 0
    with _lock:
        for upload in _all():
            old = now - upload.get('updated', 0)
            if (upload.get('state') in ENDED and old > KEPT_ENDED_S) or (upload.get('state') == 'receiving' and old > UNFINISHED_S):
                shutil.rmtree(folder_of(upload['id']), ignore_errors=True)
                gone += 1
    return gone


def start(app, complete):
    """Take the queue up again (an API restarted mid-job) and start the worker. ``complete`` keeps what a job made."""
    global _app, _complete
    _app, _complete = app, complete
    with _lock:
        waiting = sorted((u for u in _all() if u.get('state') in ('queued', 'converting')), key=lambda u: u.get('created', 0))
        for upload in waiting:
            if upload['state'] == 'converting':
                _remove_work(upload['id'], keep_source=True)
                upload.update(state='queued', stage=None, done=0, total=0)
                _write(upload)
            if upload['id'] not in _queue:
                _queue.append(upload['id'])
    sweep()

    def housekeeping():
        while True:
            time.sleep(3600)
            try:
                sweep()
            except Exception:  # noqa: BLE001
                log.exception('map layers: the uploads sweep failed')

    threading.Thread(target=housekeeping, name='map-layer-uploads-sweep', daemon=True).start()
    if waiting:
        _wake()


def configure(app=None, complete=None):
    """For tests: who keeps what a job makes, without starting anything."""
    global _app, _complete
    _app, _complete = app, complete


def reset():
    """For tests: forget the queue (the folders are the test's to remove)."""
    global _running
    with _lock:
        _queue.clear()
        _stop.clear()
        _running = None


def run_queue():
    """For tests: make every queued upload here, in this thread (the caller holds an app context)."""
    while True:
        with _lock:
            upload_id = _queue.popleft() if _queue else None
        if upload_id is None:
            return
        _run(upload_id)
