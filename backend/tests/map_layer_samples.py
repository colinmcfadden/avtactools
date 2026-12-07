"""Small map layers for the tests (docs/MAP_LAYERS.md): GeoTIFFs, georeferenced PDFs written by GDAL in both encodings, and
MBTiles files, made in a folder the test gives."""

import io
import os
import sqlite3

import numpy as np
from PIL import Image

# A 4 km by 3 km map in UTM zone 16N near Ellijay, Georgia, 10 m a pixel, and a neatline 500 m inside it.
UTM = 'EPSG:32616'
WEST, NORTH = 740000, 3850000
NEATLINE = ((740500, 3849500), (743500, 3849500), (743500, 3847500), (740500, 3847500))


def picture(width=400, height=300):
    """An RGB picture whose colour says where in it a pixel is: red rises to the east, green to the south."""
    columns = np.tile(np.linspace(0, 255, width, dtype=np.float64), (height, 1))
    rows = np.tile(np.linspace(0, 255, height, dtype=np.float64)[:, None], (1, width))
    return np.stack([columns, rows, np.full((height, width), 128.0)]).astype(np.uint8)


def geotiff(path, data=None, crs=UTM, transform=None, nodata=None, colormap=None, dtype='uint8'):
    import rasterio
    from rasterio.transform import from_origin

    data = picture() if data is None else data
    count, height, width = data.shape
    transform = transform if transform is not None else from_origin(WEST, NORTH, 10, 10)
    options = dict(driver='GTiff', width=width, height=height, count=count, dtype=dtype, transform=transform)
    if crs is not None:
        options['crs'] = crs
    if nodata is not None:
        options['nodata'] = nodata
    with rasterio.open(path, 'w', **options) as out:
        out.write(data.astype(dtype))
        if colormap is not None:
            out.write_colormap(1, colormap)
    return path


def geopdf(path, encoding='ISO32000', source=None):
    """A georeferenced PDF of the map above, written by GDAL with its neatline (the collar outside it is not the map)."""
    import rasterio.shutil

    made = source is None
    source = source or geotiff(path + '.tif')
    neatline = 'POLYGON((' + ','.join(f'{x} {y}' for x, y in NEATLINE + (NEATLINE[0],)) + '))'
    rasterio.shutil.copy(source, path, driver='PDF', GEO_ENCODING=encoding, DPI='150', NEATLINE=neatline)
    if made:
        os.unlink(source)
    return path


def tile_png(colour=(200, 40, 40, 255), size=256):
    out = io.BytesIO()
    Image.new('RGBA', (size, size), colour).save(out, 'PNG')
    return out.getvalue()


def tile_jpeg(colour=(40, 200, 40), size=256):
    out = io.BytesIO()
    Image.new('RGB', (size, size), colour).save(out, 'JPEG')
    return out.getvalue()


def mbtiles(path, tiles, metadata=None, view=False):
    """An MBTiles file: ``tiles`` maps ``(z, x, row)`` (the file's own rows) to bytes. ``view`` keeps them as the deduplicating
    tools do, in ``map`` and ``images`` behind a ``tiles`` view."""
    if os.path.exists(path):
        os.unlink(path)
    db = sqlite3.connect(path)
    db.execute('CREATE TABLE metadata (name TEXT, value TEXT)')
    db.executemany('INSERT INTO metadata VALUES (?, ?)', list((metadata or {'name': 'TEST', 'format': 'png'}).items()))
    if view:
        db.execute('CREATE TABLE map (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_id TEXT)')
        db.execute('CREATE TABLE images (tile_id TEXT, tile_data BLOB)')
        for index, ((z, x, row), data) in enumerate(tiles.items()):
            db.execute('INSERT INTO map VALUES (?, ?, ?, ?)', (z, x, row, f't{index}'))
            db.execute('INSERT INTO images VALUES (?, ?)', (f't{index}', data))
        db.execute('CREATE VIEW tiles AS SELECT map.zoom_level AS zoom_level, map.tile_column AS tile_column, map.tile_row AS '
                   'tile_row, images.tile_data AS tile_data FROM map JOIN images ON images.tile_id = map.tile_id')
    else:
        db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
        db.executemany('INSERT INTO tiles VALUES (?, ?, ?, ?)', [(z, x, row, data) for (z, x, row), data in tiles.items()])
    db.commit()
    db.close()
    return path


def ellijay_tiles(z=14):
    """Four tiles around Ellijay at level ``z`` as an MBTiles holds them: ``{(z, x, row): png}``, rows from the south."""
    import math

    lat, lon = 34.75, -84.36
    n = 1 << z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.log(math.tan(math.radians(lat)) + 1 / math.cos(math.radians(lat))) / math.pi) / 2 * n)
    return {(z, x + dx, n - 1 - (y + dy)): tile_png() for dx in (0, 1) for dy in (0, 1)}
