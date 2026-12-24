"""The MBTiles we write, and an uploaded one copied into it (docs/MAP_LAYERS.md §4, §6.2).

Runs in the conversion's own process (``maplayers.convert``), never the API's: an uploaded MBTiles is a SQLite file somebody made,
so it is opened read-only, with its schema distrusted (``trusted_schema`` off, so a view or trigger runs no function with side
effects) and a progress handler that stops any one query past its budget (a ``tiles`` view over a recursive query cannot spin).
Nothing of it is kept but its tiles, each checked by its first bytes and its header (Pillow, never decoded whole), and its scheme.

The file we write: a ``tiles`` table with a unique index, ``metadata`` (``name``, ``format``, ``bounds``, ``minzoom``, ``maxzoom``,
``type`` overlay, ``version`` 1.3, ``scheme`` tms), rows numbered from the south as the spec has it. Levels below the file's lowest are
made from it (``build_overviews``), down to the one at which the whole area is a tile, so zooming out never asks for thousands.
"""

from __future__ import annotations

import hashlib
import io
import math
import os
import sqlite3
import time

from PIL import Image

from .core import MAX_TILE_PX, MAX_UPLOAD_BYTES, MIN_TILE_PX, MapLayerError

MAX_ZOOM = 22
MAX_TILE_BYTES = 4 * 1024 * 1024
MAX_TILES = 4_000_000
MAX_OVERVIEW_LEVELS = 8
JPEG_QUALITY = 85
_QUERY_BUDGET_S = 120           # one query of an uploaded file
WEB_MERCATOR_HALF = 20037508.342789244


def lon_of(x: float, z: int) -> float:
    return x / (1 << z) * 360.0 - 180.0


def lat_of(y: float, z: int) -> float:
    return math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / (1 << z)))))


def tile_x(lon: float, z: int) -> float:
    return (lon + 180.0) / 360.0 * (1 << z)


def tile_y(lat: float, z: int) -> float:
    lat = max(min(lat, 85.0511287798), -85.0511287798)
    r = math.radians(lat)
    return (1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * (1 << z)


def image_format(data: bytes) -> str | None:
    """``png``, ``jpg`` or ``webp`` by a tile's first bytes, or None."""
    if data[:8] == b'\x89PNG\r\n\x1a\n':
        return 'png'
    if data[:3] == b'\xff\xd8\xff':
        return 'jpg'
    if data[:4] == b'RIFF' and data[8:12] == b'WEBP':
        return 'webp'
    return None


def _vector(data: bytes) -> bool:
    # A gzipped protocol buffer, as vector tiles are kept, or a bare one (field 3, a layer).
    return data[:2] == b'\x1f\x8b' or data[:1] == b'\x1a'


def encode(rgba) -> tuple[bytes, str] | None:
    """A tile from an RGBA image (Pillow): None where nothing shows, JPEG where every pixel is opaque, PNG otherwise."""
    alpha = rgba.getchannel('A')
    low, high = alpha.getextrema()
    if high == 0:
        return None
    out = io.BytesIO()
    if low == 255:
        rgba.convert('RGB').save(out, 'JPEG', quality=JPEG_QUALITY, optimize=False)
        return out.getvalue(), 'jpg'
    rgba.save(out, 'PNG', compress_level=6)
    return out.getvalue(), 'png'


class Writer:
    """An MBTiles file being written. Rows go in by XYZ (from the north) and are kept by TMS (from the south)."""

    def __init__(self, path: str, name: str):
        if os.path.exists(path):
            os.unlink(path)
        self.path = path
        self.name = name
        self.db = sqlite3.connect(path)
        self.db.execute('PRAGMA journal_mode=OFF')
        self.db.execute('PRAGMA synchronous=OFF')
        self.db.execute('CREATE TABLE metadata (name TEXT, value TEXT)')
        self.db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
        self.db.execute('CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)')
        self.formats = set()
        self.count = 0
        self.bytes = 0
        self.tile_px = None

    def put(self, z: int, x: int, y: int, data: bytes, fmt: str) -> None:
        self.db.execute('INSERT OR REPLACE INTO tiles VALUES (?, ?, ?, ?)', (z, x, (1 << z) - 1 - y, sqlite3.Binary(data)))
        self.formats.add(fmt)
        self.count += 1
        self.bytes += len(data)
        if self.bytes > MAX_UPLOAD_BYTES:
            raise MapLayerError('The map layer made from this file would be larger than 2 GB.', 'too_large', 413)

    def get(self, z: int, x: int, y: int) -> bytes | None:
        row = self.db.execute('SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?',
                              (z, x, (1 << z) - 1 - y)).fetchone()
        return bytes(row[0]) if row else None

    def levels(self) -> list[int]:
        return [z for (z,) in self.db.execute('SELECT DISTINCT zoom_level FROM tiles ORDER BY zoom_level')]

    def extent(self, z: int) -> tuple[int, int, int, int] | None:
        """``(x0, x1, y0, y1)`` (XYZ, inclusive) of the tiles at ``z``."""
        row = self.db.execute('SELECT MIN(tile_column), MAX(tile_column), MIN(tile_row), MAX(tile_row) FROM tiles '
                              'WHERE zoom_level=?', (z,)).fetchone()
        if row is None or row[0] is None:
            return None
        top = (1 << z) - 1
        return row[0], row[1], top - row[3], top - row[2]

    def finish(self) -> dict:
        """Write the metadata, close, and describe the file: what a record names (``core.check_tiles``)."""
        levels = self.levels()
        if not levels:
            raise MapLayerError('Nothing in this file can be drawn on the map.', 'empty', 422)
        top = levels[-1]
        x0, x1, y0, y1 = self.extent(top)
        bounds = [round(lon_of(x0, top), 6), round(lat_of(y1 + 1, top), 6),
                  round(lon_of(x1 + 1, top), 6), round(lat_of(y0, top), 6)]
        fmt = 'webp' if 'webp' in self.formats else 'png' if 'png' in self.formats else 'jpg'
        meta = {'name': self.name, 'format': fmt, 'bounds': ','.join(str(v) for v in bounds),
                'center': f'{(bounds[0] + bounds[2]) / 2:.6f},{(bounds[1] + bounds[3]) / 2:.6f},{levels[0]}',
                'minzoom': str(levels[0]), 'maxzoom': str(top), 'type': 'overlay', 'version': '1.3', 'scheme': 'tms',
                'description': 'Made by EZ/PZ'}
        self.db.executemany('INSERT INTO metadata VALUES (?, ?)', list(meta.items()))
        self.db.commit()
        self.db.close()
        digest = hashlib.sha256()
        with open(self.path, 'rb') as f:
            for block in iter(lambda: f.read(1024 * 1024), b''):
                digest.update(block)
        return {'sha256': digest.hexdigest(), 'bytes': os.path.getsize(self.path), 'format': fmt,
                'minzoom': levels[0], 'maxzoom': top, 'bounds': bounds, 'count': self.count, 'tile_px': self.tile_px or 256}

    def abandon(self) -> None:
        try:
            self.db.close()
        finally:
            if os.path.exists(self.path):
                os.unlink(self.path)


def _decode(data: bytes, size: int):
    image = Image.open(io.BytesIO(data))
    image.load()
    image = image.convert('RGBA')
    if image.size != (size, size):
        image = image.resize((size, size), Image.LANCZOS)
    return image


def build_overviews(writer: Writer, progress=None, max_levels=MAX_OVERVIEW_LEVELS) -> None:
    """Make the levels below the lowest one the file holds, each tile from its four below, until the whole area is one tile (or
    ``max_levels`` are made). Premultiplied while shrunk, so a transparent edge does not darken."""
    levels = writer.levels()
    if not levels:
        return
    z = levels[0]
    size = writer.tile_px or 256
    made = 0
    while z > 0 and made < max_levels:
        x0, x1, y0, y1 = writer.extent(z)
        if x0 == x1 and y0 == y1:
            break
        parents = {(x // 2, y // 2) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
        z -= 1
        made += 1
        done = 0
        for px, py in sorted(parents):
            canvas = Image.new('RGBa', (size * 2, size * 2), (0, 0, 0, 0))
            found = False
            for dx in (0, 1):
                for dy in (0, 1):
                    data = writer.get(z + 1, px * 2 + dx, py * 2 + dy)
                    if data is None:
                        continue
                    found = True
                    canvas.paste(_decode(data, size).convert('RGBa'), (dx * size, dy * size))
            done += 1
            if progress and done % 64 == 0:
                progress('overviews', done, len(parents))
            if not found:
                continue
            tile = encode(canvas.resize((size, size), Image.LANCZOS).convert('RGBA'))
            if tile is not None:
                writer.put(z, px, py, *tile)


def _open_uploaded(path: str):
    """An uploaded MBTiles, opened as untrusted (see the module's docstring): ``(connection, restart)``, ``restart`` giving the
    next query a new budget."""
    db = sqlite3.connect(f'file:{path}?mode=ro&immutable=1', uri=True)
    db.execute('PRAGMA trusted_schema=OFF')
    db.execute('PRAGMA query_only=1')
    db.execute('PRAGMA cell_size_check=ON')
    started = [time.monotonic()]

    def budget():
        return 1 if time.monotonic() - started[0] > _QUERY_BUDGET_S else 0

    db.set_progress_handler(budget, 100_000)
    return db, lambda: started.__setitem__(0, time.monotonic())


def repack(path: str, writer: Writer, progress=None) -> None:
    """Copy an uploaded MBTiles' tiles into ``writer``: what is not a raster tile is passed over; vector tiles are refused."""
    try:
        src, restart = _open_uploaded(path)
        names = {row[0] for row in src.execute("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")}
    except sqlite3.DatabaseError:
        raise MapLayerError('This file is not an MBTiles file that can be read.', 'unreadable', 422)
    if 'tiles' not in names:
        raise MapLayerError('This SQLite file holds no map tiles: it is not an MBTiles file.', 'not_mbtiles', 422)
    meta = {}
    if 'metadata' in names:
        try:
            for name, value in src.execute('SELECT name, value FROM metadata LIMIT 1000'):
                if isinstance(name, str) and isinstance(value, str):
                    meta[name.strip().lower()] = value.strip()[:200]
        except sqlite3.DatabaseError:
            meta = {}
    if meta.get('format', '').lower() in ('pbf', 'mvt'):
        raise MapLayerError('This MBTiles file holds vector tiles, which cannot be shown yet: only pictures (PNG, JPEG, WebP).',
                            'vector_tiles', 422)
    xyz = meta.get('scheme', '').lower() == 'xyz'
    try:
        restart()
        total = src.execute('SELECT COUNT(*) FROM tiles').fetchone()[0]
    except (sqlite3.DatabaseError, TypeError):
        raise MapLayerError('This MBTiles file cannot be read.', 'unreadable', 422)
    if not isinstance(total, int) or total <= 0:
        raise MapLayerError('This MBTiles file has no tiles.', 'empty', 422)
    if total > MAX_TILES:
        raise MapLayerError(f'This MBTiles file has more than {MAX_TILES:,} tiles, the most a layer can have.', 'too_many_tiles', 413)

    kept = vector = 0
    restart()
    try:
        rows = src.execute('SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles')
        for index, (z, x, row, data) in enumerate(rows):
            if index % 2000 == 0:
                restart()
                if progress:
                    progress('copying', index, total)
            if index >= MAX_TILES:
                break
            if not (isinstance(z, int) and isinstance(x, int) and isinstance(row, int) and isinstance(data, bytes)):
                continue
            if not (0 <= z <= MAX_ZOOM and 0 <= x < (1 << z) and 0 <= row < (1 << z)) or len(data) > MAX_TILE_BYTES:
                continue
            fmt = image_format(data)
            if fmt is None:
                vector += _vector(data)
                continue
            try:
                with Image.open(io.BytesIO(data)) as image:
                    width, height = image.size
            except Exception:  # noqa: BLE001 - a tile Pillow cannot read the header of is not kept
                continue
            # A layer's tiles are one size, the first kept: a tile of another is not one of them.
            if not (width == height and MIN_TILE_PX <= width <= MAX_TILE_PX) or (writer.tile_px and width != writer.tile_px):
                continue
            writer.tile_px = writer.tile_px or width
            y = row if xyz else (1 << z) - 1 - row
            writer.put(z, x, y, data, fmt)
            kept += 1
    except sqlite3.DatabaseError:
        raise MapLayerError('This MBTiles file is damaged and cannot be read to its end.', 'unreadable', 422)
    finally:
        src.close()
    if kept == 0:
        if vector:
            raise MapLayerError('This MBTiles file holds vector tiles, which cannot be shown yet: only pictures (PNG, JPEG, '
                                'WebP).', 'vector_tiles', 422)
        raise MapLayerError('None of the tiles in this file is a picture that can be shown.', 'empty', 422)
    build_overviews(writer, progress)
