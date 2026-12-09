"""A map layer as one PMTiles archive (docs/STORAGE.md §2.2): written from the MBTiles we made, and read by byte range.

The browser reads a layer's PMTiles straight from the bucket. The server reads it here only for work it draws itself, and for the old
tile route. A PMTiles is a 127-byte header, a root directory within the first 16 KB, then leaf directories and the tiles, each tile
found by its Hilbert-curve id (spec v3, <https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md>).

Written with protomaps' ``pmtiles`` package (``pmtiles==3.8.1``, pinned because ``_Writer`` leans on its writer's fields). Its writer
finds a tile it has written already by Python's ``hash`` of the bytes, so two different tiles whose 64-bit hashes met would share
one; ours keys them by SHA-256. Stdlib and ``pmtiles`` only: the conversion's own process writes it.
"""

from __future__ import annotations

import hashlib
import os
import sqlite3
import threading
from collections import OrderedDict

from pmtiles.tile import Compression, Entry, TileType, deserialize_directory, deserialize_header, find_tile, zxy_to_tileid
from pmtiles.writer import Writer

TYPES = {'png': TileType.PNG, 'jpg': TileType.JPEG, 'webp': TileType.WEBP}
CONTENT_TYPES = {TileType.PNG: 'image/png', TileType.JPEG: 'image/jpeg', TileType.WEBP: 'image/webp'}
HEAD_BYTES = 16384             # the header and the root directory are always within these
MAX_DEPTH = 4


class _Writer(Writer):
    def write_tile(self, tileid, data):
        if self.tile_entries and tileid < self.tile_entries[-1].tile_id:
            self.clustered = False
        key = hashlib.sha256(data).digest()
        found = self.hash_to_offset.get(key)
        if found is not None:
            last = self.tile_entries[-1]
            if tileid == last.tile_id + last.run_length and last.offset == found:
                last.run_length += 1
            else:
                self.tile_entries.append(Entry(tileid, found, len(data), 1))
        else:
            self.tile_f.write(data)
            self.tile_entries.append(Entry(tileid, self.offset, len(data), 1))
            self.hash_to_offset[key] = self.offset
            self.offset += len(data)
        self.addressed_tiles += 1


def _e7(value):
    return int(round(value * 10_000_000))


def from_mbtiles(source: str, target: str, tiles: dict, name: str = '', progress=None) -> int:
    """Write ``target`` from our MBTiles ``source``, whose checked description is ``tiles``; its size in bytes."""
    db = sqlite3.connect(f'file:{source}?mode=ro', uri=True)
    try:
        rows = db.execute('SELECT zoom_level, tile_column, tile_row, rowid FROM tiles').fetchall()
        order = sorted((zxy_to_tileid(z, x, (1 << z) - 1 - y), rowid) for z, x, y, rowid in rows)
        del rows
        west, south, east, north = tiles['bounds']
        header = {
            'tile_type': TYPES[tiles['format']],
            'tile_compression': Compression.NONE,
            'min_lon_e7': _e7(west), 'min_lat_e7': _e7(south), 'max_lon_e7': _e7(east), 'max_lat_e7': _e7(north),
            'center_zoom': tiles['minzoom'], 'center_lon_e7': _e7((west + east) / 2), 'center_lat_e7': _e7((south + north) / 2),
        }
        metadata = {'name': name, 'format': tiles['format'], 'minzoom': tiles['minzoom'], 'maxzoom': tiles['maxzoom'],
                    'bounds': list(tiles['bounds']), 'type': 'overlay'}
        with open(target, 'wb') as out:
            writer = _Writer(out)
            for index, (tile_id, rowid) in enumerate(order):
                (data,) = db.execute('SELECT tile_data FROM tiles WHERE rowid=?', (rowid,)).fetchone()
                writer.write_tile(tile_id, bytes(data))
                if progress and index % 2000 == 0:
                    progress('packing', index, len(order))
            writer.finalize(header, metadata)
        if progress:
            progress('packing', len(order), len(order))
    finally:
        db.close()
    return os.path.getsize(target)


class Archive:
    """One PMTiles read through ``read(start, length)``: its header and root directory read once, leaf directories kept as asked."""

    def __init__(self, read):
        self._read = read
        head = read(0, HEAD_BYTES)
        if head[:7] != b'PMTiles' or head[7] != 3:
            raise ValueError('not a PMTiles v3 archive')
        self.header = deserialize_header(head[:127])
        if self.header['internal_compression'] != Compression.GZIP:
            raise ValueError('directories compressed in a way not read here')  # ours are always gzipped
        start, length = self.header['root_offset'], self.header['root_length']
        self.root = deserialize_directory(head[start:start + length])
        self._leaves = OrderedDict()
        self._lock = threading.Lock()

    @property
    def content_type(self):
        return CONTENT_TYPES.get(self.header['tile_type'], 'application/octet-stream')

    def _leaf(self, offset, length):
        with self._lock:
            found = self._leaves.get(offset)
            if found is not None:
                self._leaves.move_to_end(offset)
                return found
        data = self._read(self.header['leaf_directory_offset'] + offset, length)
        entries = deserialize_directory(data)
        with self._lock:
            self._leaves[offset] = entries
            while len(self._leaves) > 64:
                self._leaves.popitem(last=False)
        return entries

    def tile(self, z: int, x: int, y: int) -> bytes | None:
        """The tile at ``z/x/y`` (rows from the north), or None."""
        if not (self.header['min_zoom'] <= z <= self.header['max_zoom']):
            return None
        tile_id = zxy_to_tileid(z, x, y)
        entries = self.root
        for _depth in range(MAX_DEPTH):
            found = find_tile(entries, tile_id)
            if found is None:
                return None
            if found.run_length == 0:
                entries = self._leaf(found.offset, found.length)
                continue
            return self._read(self.header['tile_data_offset'] + found.offset, found.length)
        return None

    def first_tile(self, z: int) -> bytes | None:
        """Any one tile at level ``z`` (the first in the archive's order), or None: for what a layer's tiles are, without knowing
        where it lies."""
        low, high = zxy_to_tileid(z, 0, 0), zxy_to_tileid(z + 1, 0, 0) if z < 31 else 1 << 62

        def search(entries, depth):
            for index, entry in enumerate(entries):
                following = entries[index + 1].tile_id if index + 1 < len(entries) else 1 << 62
                if entry.run_length == 0:
                    if depth < MAX_DEPTH and entry.tile_id < high and following > low:
                        found = search(self._leaf(entry.offset, entry.length), depth + 1)
                        if found is not None:
                            return found
                elif entry.tile_id < high and entry.tile_id + entry.run_length > low:
                    return self._read(self.header['tile_data_offset'] + entry.offset, entry.length)
            return None

        if not (self.header['min_zoom'] <= z <= self.header['max_zoom']):
            return None
        return search(self.root, 1)

