"""One upload made into an MBTiles of our own, in a process of its own (docs/MAP_LAYERS.md §6.2).

    python -m maplayers.convert <kind> <source> <out.mbtiles> <folder> <name>

``maplayers.jobs`` starts it (a fresh interpreter, never a fork: the API holds SAM's gigabyte), and it does nothing else: no
database, no network, no file but those it is given and its folder. Before it imports anything that reads the upload it lowers its
priority, caps its address space and CPU time, asks to die with the API (Linux), and tells GDAL to look at no other file, so a file
crafted to crash libtiff, SQLite or PDFium, or to make one spin, costs this process and never the API.

It writes how far it has got to ``<folder>/progress.json`` and, last, its answer to ``<folder>/result.json``: ``{"ok": true, "tiles":
{…}}`` (``core.check_tiles``'s description of the file) or ``{"ok": false, "code", "message"}``, the message the app's own words.
Beside the MBTiles it writes the same layer as a PMTiles (``out`` with ``.pmtiles`` for its extension), which browsers read by range
from where it is kept (docs/STORAGE.md §2.2).
"""

from __future__ import annotations

import json
import os
import sys
import time
import traceback

ADDRESS_SPACE_BYTES = 6 * 1024 ** 3
CPU_SECONDS = 90 * 60


def _limit():
    """Best effort: what a platform does not allow is left as it is (macOS has no RLIMIT_AS to speak of)."""
    try:
        os.nice(10)
    except OSError:
        pass
    try:
        import resource

        for which, value in ((resource.RLIMIT_AS, ADDRESS_SPACE_BYTES), (resource.RLIMIT_CPU, CPU_SECONDS)):
            try:
                soft, hard = resource.getrlimit(which)
                cap = value if hard == resource.RLIM_INFINITY else min(value, hard)
                resource.setrlimit(which, (cap, hard))
            except (ValueError, OSError):
                pass
    except ImportError:
        pass
    if sys.platform.startswith('linux'):
        try:
            import ctypes
            import signal

            ctypes.CDLL('libc.so.6', use_errno=True).prctl(1, signal.SIGKILL)       # 1: PR_SET_PDEATHSIG
        except Exception:  # noqa: BLE001
            pass
    # GDAL: no sidecar file read or written, no listing of the folder, a small cache, and no network.
    os.environ.update({
        'GDAL_DISABLE_READDIR_ON_OPEN': 'EMPTY_DIR',
        'GDAL_PAM_ENABLED': 'NO',
        'GDAL_CACHEMAX': '256',
        'CPL_VSIL_CURL_ALLOWED_EXTENSIONS': '.none',
        'GDAL_HTTP_TIMEOUT': '1',
        'GTIFF_POINT_GEO_IGNORE': 'NO',
        'GDAL_NUM_THREADS': '2',
    })


def _write_json(path, body):
    temporary = f'{path}.tmp'
    with open(temporary, 'w', encoding='utf-8') as f:
        json.dump(body, f)
    os.replace(temporary, path)


def make(kind: str, source: str, out: str, folder: str, name: str, progress=None) -> dict:
    """The conversion itself (also called directly by the tests): the description of the MBTiles written at ``out``."""
    from . import mbtiles

    writer = mbtiles.Writer(out, name)
    try:
        if kind == 'mbtiles':
            mbtiles.repack(source, writer, progress)
        elif kind == 'geotiff':
            from . import raster

            raster.tile_file(source, writer, progress)
        elif kind == 'pdf':
            from . import geopdf, raster

            picture = os.path.join(folder, 'page.tif')
            try:
                geopdf.render(source, picture, progress)
                raster.tile_file(picture, writer, progress)
            finally:
                if os.path.exists(picture):
                    os.unlink(picture)
        else:
            raise ValueError(f'unknown kind {kind!r}')
        return writer.finish()
    except BaseException:
        writer.abandon()
        raise


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 5:
        print('usage: python -m maplayers.convert <kind> <source> <out> <folder> <name>', file=sys.stderr)
        return 2
    kind, source, out, folder, name = argv
    _limit()
    result_path = os.path.join(folder, 'result.json')
    progress_path = os.path.join(folder, 'progress.json')
    last = [0.0]

    def progress(stage, done, total):
        now = time.monotonic()
        if now - last[0] >= 1.0 or done == 0:
            last[0] = now
            _write_json(progress_path, {'stage': stage, 'done': int(done), 'total': int(total)})

    from .core import MapLayerError

    try:
        tiles = make(kind, source, out, folder, name, progress)
        from . import core, pmtiles_file

        pmtiles_file.from_mbtiles(out, os.path.splitext(out)[0] + '.pmtiles', core.check_tiles(tiles), name, progress)
        _write_json(result_path, {'ok': True, 'tiles': tiles})
        return 0
    except MapLayerError as error:
        _write_json(result_path, {'ok': False, 'code': error.code, 'status': error.status, 'message': str(error)})
        return 1
    except MemoryError:
        _write_json(result_path, {'ok': False, 'code': 'too_large', 'status': 413,
                                  'message': 'This file needs more memory to read than a map layer may have.'})
        return 1
    except Exception:  # noqa: BLE001 - a library's failure on a file somebody made: said in the app's words, logged here
        traceback.print_exc()
        _write_json(result_path, {'ok': False, 'code': 'unreadable', 'status': 422,
                                  'message': 'This file could not be read as a map layer.'})
        return 1


if __name__ == '__main__':
    sys.exit(main())
