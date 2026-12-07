"""A georeferenced picture (a GeoTIFF, or a PDF's page once rendered) warped into Web Mercator tiles (docs/MAP_LAYERS.md §4).

Runs in the conversion's own process. The file is opened by GDAL's GTiff driver alone, alone in its folder, with no sidecar read or
written (``convert`` sets ``GDAL_DISABLE_READDIR_ON_OPEN`` and ``GDAL_PAM_ENABLED``), so it reaches no other file.

The top level is the first whose ground resolution is as fine as the source's at its middle (at most ``MAX_ZOOM``, and a level less
while it would be more than ``MAX_TOP_TILES`` tiles). A ``WarpedVRT`` lays the source on that level's grid of tiles and is read a
block of 8 by 8 tiles at a time (Lanczos; nearest for a paletted file, whose numbers are not values), each tile kept as JPEG where it is
opaque and PNG where it is not; the levels below are made from it (``mbtiles.build_overviews``).
"""

from __future__ import annotations

import math

import numpy as np
from PIL import Image

from . import mbtiles
from .core import MapLayerError

MAX_ZOOM = 20
MAX_TOP_TILES = 250_000
MAX_SOURCE_PIXELS = 4_000_000_000
TILE = 256
BLOCK = 8                     # tiles a side of a block read at once
MERCATOR_RES_0 = 2 * mbtiles.WEB_MERCATOR_HALF / TILE      # metres a pixel at level 0


def _georeferencing(src):
    """``(crs, transform)`` of the source, from its transform or its control points; refused in words when it has neither."""
    from rasterio.transform import from_gcps

    if src.crs is not None and not src.transform.is_identity:
        return src.crs, src.transform
    gcps, gcp_crs = src.gcps
    if gcps and gcp_crs is not None and len(gcps) >= 3:
        return gcp_crs, from_gcps(gcps)
    raise MapLayerError('This TIFF is not georeferenced: it does not say where on the earth it is.', 'not_georeferenced', 422)


def _bands(src):
    """How to read the source as colour: ``('palette' | 'grey' | 'grey_alpha' | 'rgb' | 'rgba', band numbers)``."""
    count = src.count
    if any(dtype != 'uint8' for dtype in src.dtypes):
        raise MapLayerError('This GeoTIFF holds heights or other measurements, not a picture: only 8-bit images (grey, '
                            'paletted, RGB or RGBA) can be shown.', 'not_a_picture', 422)
    interp = [str(c).rsplit('.', 1)[-1].lower() for c in src.colorinterp]
    if count == 1:
        try:
            src.colormap(1)
            return 'palette', [1]
        except ValueError:
            return 'grey', [1]
    if count == 2:
        return 'grey_alpha', [1, 2]
    if count == 3:
        return 'rgb', [1, 2, 3]
    if count == 4:
        return ('rgba', [1, 2, 3, 4]) if interp[3] == 'alpha' else ('rgb', [1, 2, 3])
    raise MapLayerError('This GeoTIFF has more than 4 bands: only grey, paletted, RGB and RGBA pictures can be shown.',
                        'not_a_picture', 422)


def _top_zoom(footprint, pixels):
    """The first level as fine as the source, and the tiles it would take: ``(zoom, x0, x1, y0, y1)``."""
    west, south, east, north = footprint
    width_m = (mbtiles.tile_x(east, 0) - mbtiles.tile_x(west, 0)) * 2 * mbtiles.WEB_MERCATOR_HALF
    height_m = (mbtiles.tile_y(south, 0) - mbtiles.tile_y(north, 0)) * 2 * mbtiles.WEB_MERCATOR_HALF
    resolution = math.sqrt(max(width_m * height_m, 1e-6) / max(pixels, 1))
    zoom = max(0, min(MAX_ZOOM, math.ceil(math.log2(MERCATOR_RES_0 / resolution))))
    while True:
        x0, x1 = int(mbtiles.tile_x(west, zoom)), int(math.ceil(mbtiles.tile_x(east, zoom))) - 1
        y0, y1 = int(mbtiles.tile_y(north, zoom)), int(math.ceil(mbtiles.tile_y(south, zoom))) - 1
        x1, y1 = max(x0, x1), max(y0, y1)
        if (x1 - x0 + 1) * (y1 - y0 + 1) <= MAX_TOP_TILES or zoom == 0:
            return zoom, x0, x1, y0, y1
        zoom -= 1


def _rgba(kind, block, colormap):
    """A block read from the VRT (bands, then the alpha the VRT added, where it added one) as an RGBA array (h, w, 4)."""
    if kind == 'palette':
        table = np.zeros((256, 4), dtype=np.uint8)
        for index, colour in colormap.items():
            if 0 <= index < 256:
                table[index] = colour
        rgba = table[block[0]]
        rgba[..., 3] = np.minimum(rgba[..., 3], block[1])
        return rgba
    if kind in ('grey', 'grey_alpha'):
        return np.dstack([block[0], block[0], block[0], block[1]])
    return np.dstack([block[0], block[1], block[2], block[3]])


def tile_file(path: str, writer: mbtiles.Writer, progress=None) -> None:
    """Warp and tile a georeferenced picture into ``writer``."""
    import rasterio
    from rasterio.enums import Resampling
    from rasterio.vrt import WarpedVRT
    from rasterio.warp import transform_bounds
    from rasterio.windows import Window

    try:
        src = rasterio.open(path, driver='GTiff')
    except rasterio.errors.RasterioIOError:
        raise MapLayerError('This file cannot be read as a GeoTIFF.', 'unreadable', 422)
    with src:
        crs, transform = _georeferencing(src)
        kind, bands = _bands(src)
        if src.width * src.height > MAX_SOURCE_PIXELS:
            raise MapLayerError('This picture is too large to tile (more than 4 billion pixels).', 'too_large', 413)
        try:
            corners = rasterio.transform.array_bounds(src.height, src.width, transform)
            west, south, east, north = transform_bounds(crs, 'EPSG:4326', corners[0], corners[1], corners[2], corners[3],
                                                        densify_pts=21)
        except Exception:  # noqa: BLE001 - PROJ refusing a CRS is the file's fault
            raise MapLayerError('Where this picture is cannot be worked out from its georeferencing.', 'not_georeferenced', 422)
        if not all(map(math.isfinite, (west, south, east, north))) or west >= east or south >= north or \
                west < -180 or east > 180:
            raise MapLayerError('This picture crosses the date line or the poles, which cannot be shown yet.', 'bad_place', 422)
        south, north = max(south, -85.0), min(north, 85.0)
        zoom, x0, x1, y0, y1 = _top_zoom((west, south, east, north), src.width * src.height)
        size = 2 * mbtiles.WEB_MERCATOR_HALF / (1 << zoom)          # a tile's side in metres
        res = size / TILE
        dst_transform = rasterio.transform.from_origin(-mbtiles.WEB_MERCATOR_HALF + x0 * size,
                                                       mbtiles.WEB_MERCATOR_HALF - y0 * size, res, res)
        columns, rows = x1 - x0 + 1, y1 - y0 + 1
        colormap = src.colormap(1) if kind == 'palette' else None
        has_alpha = kind in ('rgba', 'grey_alpha')
        vrt_options = dict(src_crs=crs, src_transform=transform, crs='EPSG:3857', transform=dst_transform,
                           width=columns * TILE, height=rows * TILE, warp_mem_limit=256,
                           resampling=Resampling.nearest if kind == 'palette' else Resampling.lanczos)
        if not has_alpha:
            vrt_options['add_alpha'] = True
        with WarpedVRT(src, **vrt_options) as vrt:
            read_bands = bands + ([vrt.count] if not has_alpha else [])
            blocks = [(bx, by) for by in range(0, rows, BLOCK) for bx in range(0, columns, BLOCK)]
            writer.tile_px = TILE
            for done, (bx, by) in enumerate(blocks):
                if progress:
                    progress('tiling', done, len(blocks))
                w, h = min(BLOCK, columns - bx), min(BLOCK, rows - by)
                block = vrt.read(read_bands, window=Window(bx * TILE, by * TILE, w * TILE, h * TILE))
                rgba = _rgba(kind, block, colormap)
                if not rgba[..., 3].any():
                    continue
                for ty in range(h):
                    for tx in range(w):
                        cut = rgba[ty * TILE:(ty + 1) * TILE, tx * TILE:(tx + 1) * TILE]
                        if not cut[..., 3].any():
                            continue
                        tile = mbtiles.encode(Image.fromarray(np.ascontiguousarray(cut), 'RGBA'))
                        if tile is not None:
                            writer.put(zoom, x0 + bx + tx, y0 + by + ty, *tile)
    if writer.count == 0:
        raise MapLayerError('Nothing in this picture can be drawn on the map: every pixel is transparent.', 'empty', 422)
    mbtiles.build_overviews(writer, progress, max_levels=12)
