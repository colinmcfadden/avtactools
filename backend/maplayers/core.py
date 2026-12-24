"""What an imported map layer is, and its limits (docs/MAP_LAYERS.md §4, §5).

Stdlib only: the routes, the pack code and the conversion's own process all read this, and none of them should pull GDAL or PDFium
into the API's interpreter to know a limit. The data a Library record and a pack item of kind ``maplayer`` hold is

    {"version": 1,
     "tiles": {"sha256", "bytes", "format", "minzoom", "maxzoom", "bounds": [w, s, e, n], "count"},
     "source": {"type": "mbtiles" | "geotiff" | "pdf", "name", "bytes"},
     "added_at"}

and only the server writes it: a client renames and removes a layer, never what it names.
"""

from __future__ import annotations

import math
import re
from datetime import datetime, timezone

KINDS = ('mbtiles', 'geotiff', 'pdf')
KIND_WORDS = {'mbtiles': 'MBTiles', 'geotiff': 'GeoTIFF', 'pdf': 'Georeferenced PDF'}
TILE_FORMATS = ('png', 'jpg', 'webp')
MIN_TILE_PX = 64                            # a tile's side, square: what an MBTiles' tiles may be
MAX_TILE_PX = 1024

MAX_UPLOAD_BYTES = 2 * 1024 ** 3            # an upload, and the MBTiles made from it
LIBRARY_MAX_LAYERS = 50
LIBRARY_MAX_BYTES = 5 * 1024 ** 3
PACK_MAX_LAYERS = 20
PACK_MAX_BYTES = 5 * 1024 ** 3
MAX_OPEN_UPLOADS = 3                        # a person's uploads not yet ended
CHUNK_BYTES = 32 * 1024 * 1024              # Cloudflare gives a request 100 MB
DEFAULT_RESERVE_GB = 20                     # free space an upload leaves on the store's disk (MAP_LAYERS_RESERVE_GB)
MAX_NAME = 100

_SHA256 = re.compile(r'^[0-9a-f]{64}\Z')


class MapLayerError(Exception):
    """A layer that cannot be made, with the API's status and code; the words are the app's own, never a library's."""

    def __init__(self, message, code, status=400):
        super().__init__(message)
        self.code = code
        self.status = status


def is_sha256(value) -> bool:
    return isinstance(value, str) and bool(_SHA256.match(value))


def kind_of(head: bytes) -> str | None:
    """What an upload is from its first bytes (at least 1 KB of them): ``mbtiles``, ``geotiff``, ``pdf`` or None.

    An MBTiles is a SQLite file (that it holds tiles is the conversion's to find, in a process of its own); a GeoTIFF is a TIFF or
    a BigTIFF, either byte order; a PDF's mark may be a little way in, as readers allow (within the first 1 KB)."""
    if head[:16] == b'SQLite format 3\x00':
        return 'mbtiles'
    if head[:4] in (b'II*\x00', b'MM\x00*', b'II+\x00', b'MM\x00+'):
        return 'geotiff'
    if b'%PDF-' in head[:1024]:
        return 'pdf'
    return None


def default_name(file_name) -> str:
    """The file's name less its folder and extension, in capitals, as a layer's name: ``MAP LAYER`` when nothing is left."""
    base = re.split(r'[\\/]', file_name or '')[-1]
    if '.' in base[1:]:
        base = base[:base.rindex('.')]
    base = re.sub(r'[\x00-\x1f\x7f]+', ' ', base).strip()
    return (base[:MAX_NAME].strip() or 'MAP LAYER').upper()


def clean_name(value) -> str | None:
    """A name as given, trimmed, if it is 1 to 100 characters with no control character; else None."""
    if not isinstance(value, str):
        return None
    name = value.strip()
    if not name or len(name) > MAX_NAME or re.search(r'[\x00-\x1f\x7f]', name):
        return None
    return name


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _finite(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _whole(value) -> bool:
    # JSON's true is a Python int; a count or a zoom is never one.
    return isinstance(value, int) and not isinstance(value, bool)


def check_tiles(tiles) -> dict:
    """The conversion's description of the file it wrote, checked: what a record and an item may hold."""
    if not isinstance(tiles, dict):
        raise ValueError('no description')
    bounds = tiles.get('bounds')
    ok = (is_sha256(tiles.get('sha256')) and _whole(tiles.get('bytes')) and tiles['bytes'] > 0
          and tiles.get('format') in TILE_FORMATS
          and _whole(tiles.get('minzoom')) and _whole(tiles.get('maxzoom'))
          and 0 <= tiles['minzoom'] <= tiles['maxzoom'] <= 24
          and _whole(tiles.get('count')) and tiles['count'] > 0
          and isinstance(bounds, list) and len(bounds) == 4 and all(_finite(v) for v in bounds)
          and -180 <= bounds[0] < bounds[2] <= 180 and -86 <= bounds[1] < bounds[3] <= 86)
    # The tiles' size in pixels, square: written since 2026-12-06 (the strip charts draw from it), so absent from a description
    # made before that, where a reader takes it from the file's first tile.
    tile_px = tiles.get('tile_px')
    if not ok or (tile_px is not None and not (_whole(tile_px) and MIN_TILE_PX <= tile_px <= MAX_TILE_PX)):
        raise ValueError('a description that does not hold')
    kept = {key: tiles[key] for key in ('sha256', 'bytes', 'format', 'minzoom', 'maxzoom', 'bounds', 'count')}
    if tile_px is not None:
        kept['tile_px'] = tile_px
    return kept


def describe(tiles: dict, source_type: str, file_name: str, source_bytes: int) -> dict:
    """The JSON a record and a pack item hold."""
    return {
        'version': 1,
        'tiles': check_tiles(tiles),
        'source': {'type': source_type, 'name': (file_name or '')[:255], 'bytes': int(source_bytes)},
        'added_at': now_iso(),
    }


def hashes_of(data) -> set[str]:
    """The file a layer's data names, as a set (empty for data that names none)."""
    tiles = data.get('tiles') if isinstance(data, dict) else None
    digest = tiles.get('sha256') if isinstance(tiles, dict) else None
    return {digest} if is_sha256(digest) else set()


def bytes_of(data) -> int:
    tiles = data.get('tiles') if isinstance(data, dict) else None
    size = tiles.get('bytes') if isinstance(tiles, dict) else None
    return size if isinstance(size, int) and not isinstance(size, bool) and size > 0 else 0


def source_type_of(data) -> str | None:
    source = data.get('source') if isinstance(data, dict) else None
    kind = source.get('type') if isinstance(source, dict) else None
    return kind if kind in KINDS else None
