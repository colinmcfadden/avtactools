"""Moving the files already on the VM into the bucket, and checking the bucket (docs/STORAGE.md D6, §8).

    python -m storage check [--origin https://ezpztac.app]
    python -m storage migrate [--dry-run] [--kind documents|surveys|maplayers] [--remove-local]

Run in the API's container (Coolify's terminal), from ``backend/``, with the API's own settings: ``STORAGE_BACKEND=s3``, the ``S3_*``
ones, and the old folders still named (``DOCUMENTS_DIR``, ``SURVEY_ASSETS_DIR``, ``MAP_LAYERS_DIR``). It needs no database: what is
copied is whatever is in the old folders.

``migrate`` copies each file the bucket does not hold yet. Each is sent with ``Content-MD5``, so the bucket refuses one damaged on the
way, and checked afterwards by its size. A map layer kept before PMTiles has one made from its MBTiles, in the scratch folder
(``MAP_LAYERS_DIR/incoming``). Stopped and run again, it goes on: a file the bucket holds at its size is passed over.
``--remove-local`` deletes each local file the bucket holds at its size; run it once the app has been seen working from the bucket.

The API reads the old folders for whatever the bucket does not hold yet, so files are served all through.
"""

from __future__ import annotations

import argparse
import os
import secrets
import shutil
import sqlite3
import sys
import tempfile
import time

import requests

import storage
from storage.stores import LocalBlobs

SNIFF = ((b'%PDF-', 'application/pdf'), (b'\x89PNG\r\n\x1a\n', 'image/png'), (b'\xff\xd8\xff', 'image/jpeg'))


def _content_type(path: str, kind: str) -> tuple[str, str | None]:
    """A kept file's type, from its first bytes: a document's PDF (an attachment), its page text (JSON), or its original (a picture,
    or an Office file kept as it came, which the original's own route names when it is downloaded)."""
    with open(path, 'rb') as source:
        head = source.read(16)
    for magic, content_type in SNIFF:
        if head.startswith(magic):
            return content_type, ('attachment' if content_type == 'application/pdf' and kind == 'documents' else None)
    if kind == 'documents' and head.lstrip()[:1] in (b'{', b'['):
        return 'application/json', None
    return 'application/octet-stream', None


def _description(mbtiles_path: str) -> dict:
    """What a PMTiles' header needs, from our MBTiles' own metadata."""
    db = sqlite3.connect(f'file:{mbtiles_path}?mode=ro', uri=True)
    try:
        meta = dict(db.execute('SELECT name, value FROM metadata'))
    finally:
        db.close()
    bounds = [float(v) for v in meta['bounds'].split(',')]
    return {'format': meta.get('format', 'png'), 'minzoom': int(meta['minzoom']), 'maxzoom': int(meta['maxzoom']),
            'bounds': bounds, 'name': meta.get('name', '')}


def _say(text):
    print(text, flush=True)


def _human(size: int) -> str:
    for unit in ('B', 'KB', 'MB', 'GB', 'TB'):
        if size < 1024 or unit == 'TB':
            return f'{size:.0f} {unit}' if unit == 'B' else f'{size:.1f} {unit}'
        size /= 1024
    return f'{size} B'


def _local(kind: str) -> LocalBlobs | None:
    found = storage.legacy(kind)
    if found is None:
        _say(f'{kind}: no old folder to move (its setting is not set, or the folder is not there).')
    return found


def migrate_kind(kind: str, dry_run=False, remove_local=False) -> dict:
    """Copy one kind's old folder into the bucket; ``{copied, already, removed, failed, bytes}``."""
    totals = {'copied': 0, 'already': 0, 'removed': 0, 'failed': 0, 'bytes': 0}
    local = _local(kind)
    if local is None:
        return totals
    bucket = storage.blobs(kind)
    client = bucket.client
    names = sorted(name for name, _size, _when in local.list() if not name.startswith('.'))
    _say(f'{kind}: {len(names)} file(s) in {local.root}')
    for name in names:
        try:
            storage.check_name(kind, name)
        except ValueError:
            _say(f'  passed over {name}: not a kept file\'s name')
            continue
        path = local.local_path(name)
        if path is None:
            continue
        size = os.path.getsize(path)
        try:
            held = client.head(bucket.key(name))
            if held is not None and held['size'] == size:
                totals['already'] += 1
            elif dry_run:
                _say(f'  would copy {name} ({_human(size)})')
                totals['bytes'] += size
            else:
                content_type, disposition = (('application/vnd.pmtiles', 'attachment') if name.endswith('.pmtiles') else
                                             ('application/octet-stream', 'attachment') if name.endswith('.mbtiles') else
                                             _content_type(path, kind))
                client.put_file(bucket.key(name), path, size, content_type, disposition)
                held = client.head(bucket.key(name))
                if held is None or held['size'] != size:
                    raise storage.StorageError(f'the bucket holds {held and held["size"]} bytes, not {size}')
                totals['copied'] += 1
                totals['bytes'] += size
                _say(f'  copied {name} ({_human(size)})')
        except storage.StorageError as error:
            _say(f'  FAILED {name}: {error}')
            totals['failed'] += 1
            continue
        if kind == 'maplayers' and name.endswith('.mbtiles'):
            made = _pmtiles_for(local, bucket, name, path, dry_run)
            if made is False:
                totals['failed'] += 1
                continue
        if remove_local and not dry_run:
            try:
                if kind == 'maplayers' and name.endswith('.mbtiles') and client.head(bucket.key(name[:-8] + '.pmtiles')) is None:
                    continue
            except storage.StorageError:
                continue
            local.delete(name)
            totals['removed'] += 1
    return totals


def _pmtiles_for(local, bucket, name, mbtiles_path, dry_run):
    """The PMTiles of an MBTiles kept before PMTiles, made and sent where the bucket has none; None where nothing was needed."""
    from maplayers import pmtiles_file

    target = name[:-len('.mbtiles')] + '.pmtiles'
    try:
        if local.exists(target) or bucket.client.head(bucket.key(target)) is not None:
            return None
    except storage.StorageError as error:
        _say(f'  FAILED to look for {target}: {error}')
        return False
    if dry_run:
        _say(f'  would make {target} from its MBTiles')
        return None
    scratch = os.path.join(os.environ.get('MAP_LAYERS_DIR') or os.path.dirname(local.root), 'incoming',
                           f'migrate-{secrets.token_hex(4)}')
    os.makedirs(scratch, exist_ok=True)
    try:
        out = os.path.join(scratch, target)
        description = _description(mbtiles_path)
        previous, tempfile.tempdir = tempfile.tempdir, scratch      # the writer's own temporary file, on the scratch's disk
        try:
            pmtiles_file.from_mbtiles(mbtiles_path, out, description, description['name'])
        finally:
            tempfile.tempdir = previous
        size = os.path.getsize(out)
        bucket.client.put_file(bucket.key(target), out, size, 'application/vnd.pmtiles', 'attachment')
        held = bucket.client.head(bucket.key(target))
        if held is None or held['size'] != size:
            raise storage.StorageError('the bucket does not hold it at its size')
        _say(f'  made and copied {target} ({_human(size)})')
        return True
    except (storage.StorageError, OSError, ValueError, KeyError, sqlite3.Error) as error:
        _say(f'  FAILED to make {target}: {error}')
        return False
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def migrate(kinds, dry_run=False, remove_local=False) -> int:
    if not storage.in_bucket():
        _say('STORAGE_BACKEND is not s3: there is no bucket to move files into.')
        return 2
    missing = storage.problems()
    if missing:
        _say('The bucket is not set: ' + '; '.join(missing))
        return 2
    failed = 0
    for kind in kinds:
        totals = migrate_kind(kind, dry_run, remove_local)
        done = (f'would copy {_human(totals["bytes"])}' if dry_run else
                f'copied {totals["copied"]} file(s), {_human(totals["bytes"])}')
        _say(f'{kind}: {done}; already in the bucket {totals["already"]}; removed here {totals["removed"]}; '
             f'failed {totals["failed"]}')
        failed += totals['failed']
    return 1 if failed else 0


def check(origins) -> int:
    """Try the bucket with the API's own settings: what works, in words. Leaves nothing behind."""
    ok = True

    def line(passed, text, essential=True):
        nonlocal ok
        _say(f'  {"ok  " if passed else ("FAIL" if essential else "note")}  {text}')
        if essential and not passed:
            ok = False

    if not storage.in_bucket():
        _say('STORAGE_BACKEND is not s3: files are kept on this machine.')
        return 2
    missing = storage.problems()
    if missing:
        _say('The bucket is not set: ' + '; '.join(missing))
        return 2
    client = storage.client()
    _say(f'Bucket {client.bucket} at {client.base}')
    key = f'check/{secrets.token_hex(8)}'
    data = b'EZ/PZ storage check ' + str(time.time()).encode()
    try:
        client.put_bytes(key, data, 'text/plain')
        line(True, 'an object written')
        line(client.head(key) is not None and client.head(key)['size'] == len(data), 'its size read back')
        line(client.get(key, 0, 5) == data[:5], 'a range of it read')
        url = client.presign('GET', key, 600, params=[('response-content-disposition', 'attachment; filename="check.txt"')])
        answer = requests.get(url, timeout=20)
        line(answer.status_code == 200 and answer.content == data, 'read by a presigned address, as a browser reads it')
        line('attachment' in answer.headers.get('Content-Disposition', ''),
             'the presigned address names the download (response-content-disposition)', essential=False)
        for origin in origins:
            preflight = requests.options(url, headers={'Origin': origin, 'Access-Control-Request-Method': 'GET',
                                                       'Access-Control-Request-Headers': 'range'}, timeout=20)
            allowed = preflight.headers.get('Access-Control-Allow-Origin') in (origin, '*')
            line(allowed, f'CORS lets {origin} read by range')
        upload_id = client.create_multipart(f'{key}-parts')
        try:
            part = client.presign_part(f'{key}-parts', upload_id, 1, 5)
            right = requests.put(part, data=b'12345', timeout=20)
            line(right.status_code == 200, 'a piece sent to a presigned part address')
            for origin in origins:
                preflight = requests.options(part, headers={'Origin': origin, 'Access-Control-Request-Method': 'PUT'}, timeout=20)
                line(preflight.headers.get('Access-Control-Allow-Origin') in (origin, '*'), f'CORS lets {origin} send pieces')
            wrong = requests.put(client.presign_part(f'{key}-parts', upload_id, 2, 5), data=b'123456', timeout=20)
            line(wrong.status_code in (400, 403), 'a piece of another length refused by the bucket (the finish checks sizes '
                                                   'whatever this says)', essential=False)
            line(client.list_parts(f'{key}-parts', upload_id) is not None, 'the parts listed')
        finally:
            client.abort_multipart(f'{key}-parts', upload_id)
        client.copy(key, f'trash/check/{key}')
        line(client.head(f'trash/check/{key}') is not None, 'an object copied (a delete is a move to trash/)')
        client.delete(f'trash/check/{key}')
        client.delete(key)
        line(client.head(key) is None, 'an object deleted')
    except storage.StorageError as error:
        line(False, f'the bucket refused or could not be reached: {error}')
        try:
            client.delete(key)
        except storage.StorageError:
            pass
    cache = storage.cache()
    os.makedirs(cache.root, exist_ok=True)
    line(os.access(cache.root, os.W_OK), f'the cache folder {cache.root} can be written ({_human(cache.max_bytes)} at most)')
    _say('All right.' if ok else 'Something above needs fixing.')
    return 0 if ok else 1


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog='python -m storage', description='Users\' files in the bucket (docs/STORAGE.md).')
    commands = parser.add_subparsers(dest='command', required=True)
    checking = commands.add_parser('check', help='try the bucket with this server\'s settings')
    checking.add_argument('--origin', action='append', default=[], help='a web origin whose CORS to check (may be given again)')
    moving = commands.add_parser('migrate', help='copy the files on this machine into the bucket')
    moving.add_argument('--dry-run', action='store_true', help='say what would be copied, and copy nothing')
    moving.add_argument('--kind', choices=('documents', 'surveys', 'maplayers'), action='append',
                        help='only this kind (may be given again); all three by default')
    moving.add_argument('--remove-local', action='store_true',
                        help='delete each file here that the bucket holds at its size')
    args = parser.parse_args(argv)
    if args.command == 'check':
        return check(args.origin)
    return migrate(args.kind or ['documents', 'surveys', 'maplayers'], args.dry_run, args.remove_local)


if __name__ == '__main__':
    sys.exit(main())
