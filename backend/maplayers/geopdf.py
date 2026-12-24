"""A georeferenced PDF's map page as a georeferenced picture (docs/MAP_LAYERS.md §4).

Runs in the conversion's own process. rasterio's GDAL registers its PDF driver but has no PDF backend to read with (checked
2026-12-06), so the georeferencing is read here with pypdf and the page is rendered with PDFium (pypdfium2), no forms drawn.

Two encodings are read, the first page that has either:

- **ISO 32000** (Adobe's, what GDAL, QGIS, ArcGIS, Avenza and the USGS write): a page's ``/VP`` viewports, each a ``/BBox`` on the
  page and a ``/Measure`` of subtype ``/GEO`` whose ``/LPTS`` (points in the box's unit square, y up) are at ``/GPTS`` (latitude,
  longitude pairs in the geographic system of ``/GCS``, which is given by ``/EPSG`` or ``/WKT``). ``/Bounds`` is the neatline in the same
  unit square. The largest viewport is the map; an inset or a legend's is smaller.
- **The OGC best practice** (TerraGo's): ``/LGIDict``, one or several, with a ``/Neatline`` on the page, a ``/CTM`` (``X = a x + c y + e``,
  ``Y = b x + d y + f``) or ``/Registration`` points, and a ``/Projection``: its ``/WKT`` where GDAL wrote one, else the codes for
  geographic, UTM, transverse Mercator or Lambert conformal on WGS 84, NAD 83 or NAD 27. Anything else is refused in words.

The page is rendered at 300 dpi, at most ``MAX_SIDE_PX`` on its longer side and ``MAX_PIXELS`` in all, and only what is inside the
neatline is kept (the collar, the legend and the margins are transparent). Where each control point falls on the picture is asked of
PDFium itself (``FPDF_PageToDevice``, at a thousand times the picture's size so it is not rounded to a pixel), which takes the page's
crop box and its rotation into account; a transform is fitted to the points and written with the picture as a GeoTIFF that
``raster.tile_file`` tiles.
"""

from __future__ import annotations

import ctypes
import math

import numpy as np

from .core import MapLayerError

DPI = 300
MAX_SIDE_PX = 12_000
MAX_PIXELS = 100_000_000
MAX_PAGES = 200
_PRECISION = 1000            # device units a pixel when asking PDFium where a point falls

NOT_GEO = ('This PDF is not georeferenced: it does not say where on the earth its map is. It can be kept as a document instead.',
           'not_georeferenced', 422)

_DATUMS = {'WGS84': 4326, 'NAD83': 4269, 'NAD27': 4267}


def _obj(value):
    return value.get_object() if hasattr(value, 'get_object') else value


def _num(value) -> float:
    value = _obj(value)
    try:
        number = float(str(value).strip()) if isinstance(value, (str, bytes)) else float(value)
    except (TypeError, ValueError):
        raise MapLayerError(*NOT_GEO)
    if not math.isfinite(number):
        raise MapLayerError(*NOT_GEO)
    return number


def _nums(value) -> list[float]:
    value = _obj(value)
    if not isinstance(value, list) or len(value) > 10_000:
        raise MapLayerError(*NOT_GEO)
    return [_num(v) for v in value]


def _text(value) -> str:
    value = _obj(value)
    return str(value).strip() if value is not None else ''


def _pairs(numbers) -> list[tuple[float, float]]:
    return [(numbers[i], numbers[i + 1]) for i in range(0, len(numbers) - 1, 2)]


def _crs(user_input):
    from pyproj import CRS
    from pyproj.exceptions import CRSError

    try:
        return CRS.from_user_input(user_input)
    except (CRSError, TypeError, ValueError):
        raise MapLayerError('The coordinate system this PDF names is not one that can be read.', 'unknown_projection', 422)


# -- ISO 32000 --------------------------------------------------------------------

def _iso(page):
    """``{crs, control: [(page x, page y, X, Y)], neatline: [(page x, page y)]}`` from the largest GEO viewport, or None."""
    viewports = _obj(page.get('/VP'))
    if not isinstance(viewports, list):
        return None
    best = None
    for viewport in viewports[:100]:
        viewport = _obj(viewport)
        if not isinstance(viewport, dict):
            continue
        measure = _obj(viewport.get('/Measure'))
        if not isinstance(measure, dict) or _text(measure.get('/Subtype')) != '/GEO':
            continue
        box = _nums(viewport.get('/BBox'))
        if len(box) != 4:
            continue
        area = abs((box[2] - box[0]) * (box[3] - box[1]))
        if area > 0 and (best is None or area > best[0]):
            best = (area, box, measure)
    if best is None:
        return None
    _area, (x1, y1, x2, y2), measure = best
    gpts = _pairs(_nums(measure.get('/GPTS')))
    lpts = _pairs(_nums(measure.get('/LPTS'))) if measure.get('/LPTS') is not None else \
        [(0, 1), (0, 0), (1, 0), (1, 1)][:len(gpts)]
    if len(gpts) < 3 or len(lpts) != len(gpts):
        raise MapLayerError(*NOT_GEO)

    gcs = _obj(measure.get('/GCS'))
    if not isinstance(gcs, dict):
        raise MapLayerError(*NOT_GEO)
    epsg = gcs.get('/EPSG')
    if epsg is not None:
        crs = _crs(f'EPSG:{int(_num(epsg))}')
    elif _text(gcs.get('/WKT')):
        crs = _crs(_text(gcs.get('/WKT')))
    else:
        raise MapLayerError('This PDF does not say which coordinate system its map is in.', 'unknown_projection', 422)

    def on_page(u, v):
        return x1 + u * (x2 - x1), y1 + v * (y2 - y1)

    # GPTS are latitude and longitude in the system's geographic datum; a projected map is placed by its projected coordinates.
    lats, lons = [p[0] for p in gpts], [p[1] for p in gpts]
    if not all(-90 <= lat <= 90 for lat in lats) or not all(-180 <= lon <= 180 for lon in lons):
        raise MapLayerError(*NOT_GEO)
    if crs.is_projected:
        from pyproj import Transformer

        to_map = Transformer.from_crs(crs.geodetic_crs, crs, always_xy=True)
        xs, ys = to_map.transform(lons, lats)
    else:
        xs, ys = lons, lats
    control = [(*on_page(u, v), float(x), float(y)) for (u, v), x, y in zip(lpts, xs, ys)]
    bounds = measure.get('/Bounds')
    outline = _pairs(_nums(bounds)) if bounds is not None else lpts
    if len(outline) < 3:
        outline = [(0, 0), (0, 1), (1, 1), (1, 0)]
    return {'crs': crs, 'control': control, 'neatline': [on_page(u, v) for u, v in outline]}


# -- The OGC best practice (LGIDict) ----------------------------------------------

def _datum(projection) -> int:
    datum = _obj(projection.get('/Datum'))
    code = _text(datum).upper() if isinstance(datum, str) else ''
    if code in ('WE', 'WGE', 'WGS84', 'WGS 84'):
        return _DATUMS['WGS84']
    if code == 'NAR' or code.startswith('NAR-') or code in ('NAD83', 'NAD 83'):
        return _DATUMS['NAD83']
    if code == 'NAS' or code.startswith('NAS-') or code in ('NAD27', 'NAD 27'):
        return _DATUMS['NAD27']
    raise MapLayerError('This PDF\'s map is on a datum that cannot be read yet: only WGS 84, NAD 83 and NAD 27 can.',
                        'unknown_datum', 422)


def _lgi_crs(projection):
    if not isinstance(projection, dict):
        raise MapLayerError(*NOT_GEO)
    if _text(projection.get('/WKT')):
        return _crs(_text(projection.get('/WKT')))
    kind = _text(projection.get('/ProjectionType')).upper()
    geographic = _datum(projection)
    if kind in ('GEOGRAPHIC', 'GEODETIC', 'GEO', 'GE'):
        return _crs(f'EPSG:{geographic}')
    units = _text(projection.get('/Units')).upper()
    if units not in ('', 'M'):
        raise MapLayerError('This PDF\'s map is measured in units other than metres, which cannot be read yet.',
                            'unknown_projection', 422)

    def value(key, default=None):
        raw = projection.get(key)
        return default if raw is None else _num(raw)

    if kind == 'UT':
        zone = int(value('/Zone', 0))
        south = _text(projection.get('/Hemisphere')).upper().startswith('S')
        if not 1 <= zone <= 60:
            raise MapLayerError(*NOT_GEO)
        if geographic == 4326:
            return _crs(f'EPSG:{(32700 if south else 32600) + zone}')
        if south:
            raise MapLayerError('This PDF\'s map is in a UTM zone south of the equator on a North American datum, which '
                                'cannot be read.', 'unknown_projection', 422)
        return _crs(f'EPSG:{(26900 if geographic == 4269 else 26700) + zone}')
    datum = {4326: 'WGS84', 4269: 'NAD83', 4267: 'NAD27'}[geographic]
    common = (f'+lat_0={value("/OriginLatitude", 0.0)} +lon_0={value("/CentralMeridian", 0.0)} '
              f'+x_0={value("/FalseEasting", 0.0)} +y_0={value("/FalseNorthing", 0.0)} +datum={datum} +units=m +no_defs')
    if kind == 'TC':
        return _crs(f'+proj=tmerc +k={value("/ScaleFactor", 1.0)} {common}')
    if kind == 'LE':
        return _crs(f'+proj=lcc +lat_1={value("/StandardParallelOne", 0.0)} '
                    f'+lat_2={value("/StandardParallelTwo", value("/StandardParallelOne", 0.0))} {common}')
    raise MapLayerError('This PDF\'s map is in a projection that cannot be read yet: geographic, UTM, transverse Mercator and '
                        'Lambert conformal can.', 'unknown_projection', 422)


def _lgi(page):
    found = _obj(page.get('/LGIDict'))
    dicts = [_obj(d) for d in found[:100]] if isinstance(found, list) else [found]
    best = None
    for lgi in dicts:
        if not isinstance(lgi, dict):
            continue
        neatline = _pairs(_nums(lgi['/Neatline'])) if lgi.get('/Neatline') is not None else []
        xs = [p[0] for p in neatline] or [0]
        ys = [p[1] for p in neatline] or [0]
        area = (max(xs) - min(xs)) * (max(ys) - min(ys))
        if best is None or area > best[0]:
            best = (area, lgi, neatline)
    if best is None:
        return None
    _area, lgi, neatline = best
    crs = _lgi_crs(_obj(lgi.get('/Projection')))
    control = []
    if lgi.get('/CTM') is not None:
        a, b, c, d, e, f = (_nums(lgi['/CTM']) + [0] * 6)[:6]
        corners = neatline if len(neatline) >= 3 else [(0, 0), (0, 1000), (1000, 1000), (1000, 0)]
        control = [(x, y, a * x + c * y + e, b * x + d * y + f) for x, y in corners]
    elif lgi.get('/Registration') is not None:
        for point in _obj(lgi['/Registration'])[:1000]:
            values = _nums(point)
            if len(values) >= 4:
                control.append(tuple(values[:4]))
    if len(control) < 3:
        raise MapLayerError(*NOT_GEO)
    if len(neatline) < 3:
        neatline = [(x, y) for x, y, _X, _Y in control]
    return {'crs': crs, 'control': control, 'neatline': neatline}


def georeference(path: str):
    """``(page index, georeferencing)`` of the first georeferenced page; refused in words where there is none."""
    from pypdf import PdfReader
    from pypdf.errors import PdfReadError

    try:
        reader = PdfReader(path, strict=False)
        if reader.is_encrypted:
            raise MapLayerError('This PDF is protected by a password, so it cannot be read.', 'encrypted', 422)
        pages = reader.pages
        count = len(pages)
    except MapLayerError:
        raise
    except (PdfReadError, ValueError, KeyError, TypeError, AttributeError, RecursionError):
        raise MapLayerError('This file cannot be read as a PDF.', 'unreadable', 422)
    for index in range(min(count, MAX_PAGES)):
        try:
            page = pages[index]
            found = _iso(page) if page.get('/VP') is not None else None
            if found is None and page.get('/LGIDict') is not None:
                found = _lgi(page)
        except MapLayerError:
            raise
        except (PdfReadError, ValueError, KeyError, TypeError, AttributeError, IndexError, RecursionError):
            raise MapLayerError('This PDF\'s georeferencing cannot be read.', 'not_georeferenced', 422)
        if found is not None:
            return index, found
    raise MapLayerError(*NOT_GEO)


def _fit(device_points, map_points):
    """The affine transform from a picture's (column, row) to map coordinates, by least squares, and its worst error in pixels."""
    from rasterio.transform import Affine

    a = np.array([[col, row, 1.0] for col, row in device_points])
    xs = np.array([p[0] for p in map_points])
    ys = np.array([p[1] for p in map_points])
    cx, *_ = np.linalg.lstsq(a, xs, rcond=None)
    cy, *_ = np.linalg.lstsq(a, ys, rcond=None)
    transform = Affine(cx[0], cx[1], cx[2], cy[0], cy[1], cy[2])
    if abs(transform.determinant) < 1e-18:
        raise MapLayerError(*NOT_GEO)
    inverse = ~transform
    worst = max(math.hypot(*(np.array(inverse * (x, y)) - np.array(d))) for d, (x, y) in zip(device_points, map_points))
    return transform, worst


def render(path: str, out_tif: str, progress=None) -> None:
    """Render the georeferenced page and write it, clipped to its neatline, as an RGBA GeoTIFF at ``out_tif``."""
    import pypdfium2 as pdfium
    import pypdfium2.raw as pdfium_c
    import rasterio
    from PIL import Image, ImageDraw

    index, geo = georeference(path)
    if progress:
        progress('rendering', 0, 1)
    try:
        document = pdfium.PdfDocument(path)
    except pdfium.PdfiumError:
        raise MapLayerError('This PDF cannot be opened (it may be damaged or protected by a password).', 'unreadable', 422)
    try:
        page = document[index]
        width_pt, height_pt = page.get_size()
        if not (width_pt > 0 and height_pt > 0):
            raise MapLayerError('This PDF\'s page has no size.', 'unreadable', 422)
        scale = min(DPI / 72, MAX_SIDE_PX / max(width_pt, height_pt), math.sqrt(MAX_PIXELS / (width_pt * height_pt)))
        bitmap = page.render(scale=scale, may_draw_forms=False, fill_color=(255, 255, 255, 255))
        picture = bitmap.to_pil().convert('RGB')
        width, height = picture.size

        def device(x, y):
            dx, dy = ctypes.c_int(), ctypes.c_int()
            ok = pdfium_c.FPDF_PageToDevice(page.raw, 0, 0, width * _PRECISION, height * _PRECISION, 0, float(x), float(y),
                                            ctypes.byref(dx), ctypes.byref(dy))
            if not ok:
                raise MapLayerError(*NOT_GEO)
            return dx.value / _PRECISION, dy.value / _PRECISION

        control_px = [device(x, y) for x, y, _X, _Y in geo['control']]
        outline_px = [device(x, y) for x, y in geo['neatline']]
    finally:
        document.close()

    transform, worst = _fit(control_px, [(X, Y) for _x, _y, X, Y in geo['control']])
    if worst > max(5.0, 0.005 * math.hypot(width, height)):
        raise MapLayerError('This PDF\'s georeferencing does not hold together: its control points do not fit one map.',
                            'not_georeferenced', 422)
    mask = Image.new('L', (width, height), 0)
    ImageDraw.Draw(mask).polygon(outline_px, fill=255)
    rgba = np.dstack([np.asarray(picture), np.asarray(mask)])
    if not rgba[..., 3].any():
        raise MapLayerError('This PDF\'s map has no area on its page.', 'not_georeferenced', 422)
    with rasterio.open(out_tif, 'w', driver='GTiff', width=width, height=height, count=4, dtype='uint8', crs=geo['crs'].to_wkt(),
                       transform=transform, tiled=True, blockxsize=512, blockysize=512, compress='deflate',
                       photometric='RGB', BIGTIFF='IF_SAFER') as out:
        out.write(np.moveaxis(rgba, 2, 0))
        out.colorinterp = [rasterio.enums.ColorInterp.red, rasterio.enums.ColorInterp.green, rasterio.enums.ColorInterp.blue,
                           rasterio.enums.ColorInterp.alpha]
