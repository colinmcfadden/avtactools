"""A brief's figures: the base map's tiles for an area, stitched into one image, and the plan drawn over it as SVG.

A figure spec comes from the client's compileBrief (``step.figure``: kind, the ref in focus, bounds) and the brief's
``geometry`` (every route, LZ/PZ, threat and rally point in lat/lon, with its words already written), so this module
only projects and draws (docs/MISSION_BRIEF.md §2.6). Lines and labels stay vector (SVG), so they print sharp; the map
under them is a JPEG.

A tile that cannot be fetched leaves its square plain grey and the figure says so; a figure is never left out. Tiles are
kept in memory between figures and briefs (``_cache``), by source, chart build and address only: a tile says nothing about a plan.

Every base map here is public domain: USGS The National Map's topographic map and USDA's NAIP imagery, and the FAA's charts. Mapbox's
are never printed: its Product Terms (§1.7) allow no printed or static digital copy of its maps, and a PDF is one (the owner, 2026-12-06).
"""

import io
import json
import math
import os
import re
import threading
import time
from collections import OrderedDict
from types import SimpleNamespace
from concurrent.futures import ThreadPoolExecutor
from xml.sax.saxutils import escape

import requests
from PIL import Image

from charts import serve as chart_serve, state as chart_state
from maplayers import serve as maplayer_serve

_USGS = 'https://basemap.nationalmap.gov/arcgis/rest/services'

# The base maps a figure can be drawn on: an image's pixels per tile, the most detailed zoom a figure is framed at, the most
# detailed zoom the source has tiles for (``native_zoom``: past it, its tiles are enlarged), and its attribution. The ids are the
# brief's options (``figureMap``, ``stripMap``) and stay as clients and saved briefs name them: ``satellite`` was Mapbox's imagery
# and is USDA's NAIP, ``topo`` was Mapbox's Outdoors and is USGS's topographic map.
SOURCES = {
    'satellite': {
        # USGS's cache of NAIP (1 m, leaf-on, in the lower 48) has tiles to level 16, about 2 m a pixel there; closer, the figure is
        # asked of NAIP's own image service at its 0.6 m (``_naip_image``) and the cache is enlarged only when that does not answer.
        'url': _USGS + '/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}',
        'tile_px': 256, 'max_zoom': 19, 'native_zoom': 16, 'sharp': 'naip',
        'attribution': 'USDA NAIP imagery, from USGS The National Map',
    },
    'topo': {
        'url': _USGS + '/USGSTopo/MapServer/tile/{z}/{y}/{x}',
        'tile_px': 256, 'max_zoom': 19, 'native_zoom': 16, 'attribution': 'USGS The National Map',
    },
    'sectional': {
        'url': 'https://tiles.arcgis.com/tiles/ssFJjBXIUyZDrSYZ/arcgis/rest/services/VFR_Sectional/MapServer/tile/{z}/{y}/{x}',
        'tile_px': 256, 'max_zoom': 12, 'attribution': 'FAA VFR sectional chart',
    },
}

# A figure's image, in pixels: about 200 per inch across a letter page's printable width, and short enough to leave a
# step's facts, items and script room on the same page.
WIDTH_PX = 1500
HEIGHT_PX = 700
MIN_ZOOM = 3
TILE_TIMEOUT_S = 12
_CACHE_TILES = 600
GROUND = (205, 202, 192)         # under a tile that did not come, or a chart tile where nothing is drawn

_cache = OrderedDict()
_cache_lock = threading.Lock()
_session = requests.Session()

# NAIP's own image service, which lidar/photo.py also reads: any box up to 4,000 pixels a side at NAIP's 0.6 m, so a figure closer
# than USGS's cache has tiles for is one request, as sharp as NAIP is. It is slow at times (a median of 3.3 s, the slowest 47 s, on
# 2026-10-26) and answered nothing but 504s all day on 2026-12-06, so a figure waits for it a short while and, once it has failed,
# it is left alone for a few minutes: the brief's other figures go straight to the cache's tiles, enlarged. ``NAIP_PRINT=off`` never
# asks it (the tests, or a server with no way out to it).
NAIP_EXPORT = 'https://imagery.nationalmap.gov/arcgis/rest/services/USGSNAIPImagery/ImageServer/exportImage'
NAIP_MAX_PX = 4000
NAIP_TIMEOUT_S = (5, 20)
NAIP_REST_S = 300
NAIP_FALLBACK_NOTE = "enlarged: NAIP's image service did not answer"
_naip_rest_until = 0.0

# NAIP is flown over the lower 48 alone, and USGS's imagery elsewhere is not all public domain (its Alaska is SPOT's, under licence):
# a figure on imagery reaching outside this box is drawn on the topographic map, and says so.
LOWER_48 = (-125.0, 24.0, -66.5, 49.6)            # west, south, east, north
_NO_IMAGERY = {**SOURCES['topo'], 'id': 'topo', 'attribution': 'USGS The National Map (no public-domain imagery here)'}


# -- Web Mercator ---------------------------------------------------------------------------------------------------

def world_px(lat, lon, zoom, tile_px):
    """A place as pixels of the whole world's image at a zoom, for tiles of ``tile_px`` (x east, y south)."""
    lat = max(-85.05112878, min(85.05112878, lat))
    size = tile_px * (2 ** zoom)
    x = (lon + 180.0) / 360.0 * size
    siny = math.sin(math.radians(lat))
    y = (0.5 - math.log((1 + siny) / (1 - siny)) / (4 * math.pi)) * size
    return x, y


def choose_zoom(bounds, width_px, height_px, tile_px, max_zoom):
    """The most detailed zoom at which the bounds ([[south, west], [north, east]]) fit the image."""
    (south, west), (north, east) = bounds
    for zoom in range(max_zoom, MIN_ZOOM - 1, -1):
        x0, y0 = world_px(north, west, zoom, tile_px)
        x1, y1 = world_px(south, east, zoom, tile_px)
        if abs(x1 - x0) <= width_px and abs(y1 - y0) <= height_px:
            return zoom
    return MIN_ZOOM


class Frame:
    """The image a figure is drawn on: the bounds' middle at the image's middle, at a zoom where they fit."""

    def __init__(self, bounds, source, width_px=WIDTH_PX, height_px=HEIGHT_PX):
        self.source = source if isinstance(source, dict) else SOURCES.get(source) or SOURCES['satellite']
        self.tile_px = self.source['tile_px']
        self.width = width_px
        self.height = height_px
        self.zoom = choose_zoom(bounds, width_px, height_px, self.tile_px, self.source['max_zoom'])
        (south, west), (north, east) = bounds
        self.mid_lat = (south + north) / 2
        cx0, cy0 = world_px(north, west, self.zoom, self.tile_px)
        cx1, cy1 = world_px(south, east, self.zoom, self.tile_px)
        self.left = (cx0 + cx1) / 2 - width_px / 2
        self.top = (cy0 + cy1) / 2 - height_px / 2

    def project(self, lat, lon):
        x, y = world_px(lat, lon, self.zoom, self.tile_px)
        return x - self.left, y - self.top

    def metres_per_px(self):
        return 2 * math.pi * 6378137 * math.cos(math.radians(self.mid_lat)) / (self.tile_px * 2 ** self.zoom)


# -- Tiles ----------------------------------------------------------------------------------------------------------

def _tile_image(key, read):
    """A tile as RGB, or None. ``key`` is ``(source_id, build, z, x, y)`` and ``read`` gets its bytes: a brief made across a switch of chart
    build never takes one build's tile for another's. The cache keeps the tile as it came (a few hundred KB), not decoded (3 MB at 1024
    px), so a brief of strip charts cannot leave gigabytes of tiles beside the analysis model."""
    with _cache_lock:
        data = _cache.get(key)
        if data is not None:
            _cache.move_to_end(key)
    if data is None:
        try:
            data = read()
            Image.open(io.BytesIO(data)).verify()
        except Exception:  # noqa: BLE001 - a tile that will not come is a grey square, said on the figure
            return None
        with _cache_lock:
            _cache[key] = data
            while len(_cache) > _CACHE_TILES:
                _cache.popitem(last=False)
    try:
        image = Image.open(io.BytesIO(data))
        if image.mode != 'RGBA':
            return image.convert('RGB')
        # Where a chart tile has nothing drawn it is transparent, and the figure's ground shows there rather than black.
        ground = Image.new('RGB', image.size, GROUND)
        ground.paste(image, mask=image.getchannel('A'))
        return ground
    except Exception:  # noqa: BLE001
        return None


def _fetch_tile(source_id, url, z, x, y):
    """A tile of a source on the web, as RGB, or None."""
    def read():
        response = _session.get(url.format(z=z, x=x, y=y), timeout=TILE_TIMEOUT_S)
        response.raise_for_status()
        return response.content
    return _tile_image((source_id, None, z, x, y), read)


def _chart_tile(source_id, source, z, x, y):
    """A tile of the chart build, as RGB, or None."""
    return _tile_image((source_id, source['build'], z, x, y), lambda: source['read'](z, x, y))


def _naip_image(frame):
    """NAIP under the frame as RGB, from its image service in one request, or None (off, resting after a failure, too large, or no
    answer)."""
    global _naip_rest_until
    if os.environ.get('NAIP_PRINT', '').strip().lower() == 'off' or time.monotonic() < _naip_rest_until:
        return None
    if frame.width > NAIP_MAX_PX or frame.height > NAIP_MAX_PX:
        return None
    world = frame.tile_px * 2 ** frame.zoom
    span = 2 * math.pi * 6378137

    def metres(px, py):
        return px / world * span - span / 2, span / 2 - py / world * span

    west, south = metres(frame.left, frame.top + frame.height)
    east, north = metres(frame.left + frame.width, frame.top)
    params = {'bbox': ','.join(f'{v:.2f}' for v in (west, south, east, north)), 'bboxSR': 3857, 'imageSR': 3857,
              'size': f'{frame.width},{frame.height}', 'format': 'jpg', 'f': 'image'}

    def read():
        response = _session.get(NAIP_EXPORT, params=params, timeout=NAIP_TIMEOUT_S)
        response.raise_for_status()
        if not response.headers.get('Content-Type', '').startswith('image/'):     # a fault comes back as a 200 with JSON in it
            raise ValueError('NAIP sent no image')
        return response.content

    image = _tile_image(('naip', None, frame.zoom, params['bbox'], params['size']), read)
    if image is None or image.size != (frame.width, frame.height):
        _naip_rest_until = time.monotonic() + NAIP_REST_S
        return None
    return image


def _enlarged(frame, source_id, native):
    """The base map under the frame from the source's own tiles at ``native``, enlarged to the frame's zoom."""
    k = 2 ** (frame.zoom - native)
    left, top = frame.left / k, frame.top / k
    right, bottom = (frame.left + frame.width) / k, (frame.top + frame.height) / k
    x0, y0 = math.floor(left), math.floor(top)
    under = SimpleNamespace(source=frame.source, tile_px=frame.tile_px, zoom=native, left=x0, top=y0,
                            width=math.ceil(right) - x0, height=math.ceil(bottom) - y0)
    image, missing = base_image(under, source_id)
    image = image.transform((frame.width, frame.height), Image.Transform.EXTENT, (left - x0, top - y0, right - x0, bottom - y0),
                            resample=Image.Resampling.BICUBIC)
    return image, missing


def base_image(frame, source_id):
    """The base map under the frame as RGB, and how many tiles could not be fetched. Closer than the source has tiles for, imagery
    is asked of NAIP's service and the tiles are otherwise enlarged; ``frame.note`` then says so on the figure."""
    source = frame.source
    source_id = source.get('id', source_id)
    native = source.get('native_zoom')
    if native is not None and frame.zoom > native:
        if source.get('sharp') == 'naip':
            image = _naip_image(frame)
            if image is not None:
                return image, 0
            frame.note = NAIP_FALLBACK_NOTE
        return _enlarged(frame, source_id, native)
    tile_px = frame.tile_px
    count = 2 ** frame.zoom
    first_x, first_y = math.floor(frame.left / tile_px), math.floor(frame.top / tile_px)
    last_x, last_y = math.floor((frame.left + frame.width - 1) / tile_px), math.floor((frame.top + frame.height - 1) / tile_px)
    wanted = [(tx, ty) for ty in range(first_y, last_y + 1) for tx in range(first_x, last_x + 1) if 0 <= ty < count]
    if 'read' in source:
        fetch = lambda t: _chart_tile(source_id, source, frame.zoom, t[0] % count, t[1])  # noqa: E731
    else:
        fetch = lambda t: _fetch_tile(source_id, source['url'], frame.zoom, t[0] % count, t[1])  # noqa: E731
    with ThreadPoolExecutor(max_workers=8) as pool:
        images = list(pool.map(fetch, wanted))
    canvas = Image.new('RGB', (frame.width, frame.height), GROUND)
    missing = 0
    for (tx, ty), image in zip(wanted, images):
        if image is None:
            missing += 1
            continue
        if image.size != (tile_px, tile_px):
            image = image.resize((tile_px, tile_px))
        canvas.paste(image, (round(tx * tile_px - frame.left), round(ty * tile_px - frame.top)))
    return canvas, missing


# -- The FAA's own charts -------------------------------------------------------------------------------------------
#
# Where this server has the VFR charts (docs/VFR_CHARTS.md §8), a figure on the sectional is drawn from them, each tile through the tile
# route's own function, with no HTTP. One source draws the whole figure, never one per tile, so an image never mixes tile sizes or
# editions: a figure that reaches past the charts (Alaska, Hawaii, the Pacific) is drawn from ArcGIS's service, as is every figure on a
# server with no charts. The framing's top level is the highest stored for the charts under the area: the sectionals' 11 at 512 px is
# ArcGIS's 12 at 256 px, so a figure at a post with only a sectional is framed just as it was.

_MONTHS = ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec')
_RING_SAMPLES = 5                # points a side of the area tried against a chart's outline


def _day(text, with_year=True):
    year, month, day = text.split('-')
    return f'{int(day)} {_MONTHS[int(month) - 1]}' + (f' {year}' if with_year else '')


def _in_ring(ring, lon, lat):
    inside = False
    for (x0, y0), (x1, y1) in zip(ring, ring[1:] + ring[:1]):
        if (y0 > lat) != (y1 > lat) and lon < (x1 - x0) * (lat - y0) / (y1 - y0) + x0:
            inside = not inside
    return inside


def _under_area(chart, box):
    """Whether a chart's outline reaches the area ``[west, south, east, north]``."""
    west, south, east, north = box
    ring = chart['outline']['coordinates'][0]
    if any(west <= lon <= east and south <= lat <= north for lon, lat in ring):
        return True
    steps = [i / (_RING_SAMPLES - 1) for i in range(_RING_SAMPLES)]
    return any(_in_ring(ring, west + (east - west) * a, south + (north - south) * b) for a in steps for b in steps)


def _edition_words(group, now):
    """A chart of an edition, and how many more of it: the finest first, as the map names them."""
    edition = group[0]['edition']
    name = group[0]['title'] + (f' +{len(group) - 1}' if len(group) > 1 else '')
    if now >= chart_state.instant(edition['expires']):
        return f'{name}, expired {_day(edition["end"])}'
    with_year = edition['start'][:4] != edition['end'][:4]
    return f'{name}, {_day(edition["start"], with_year)} – {_day(edition["end"])}'


def _chart_attribution(charts, zoom, now):
    """The source named on a figure: the charts under it that are shown at its zoom, by edition."""
    shown = sorted((c for c in charts if c['shownFrom'] <= zoom), key=lambda c: c['scale'])
    editions = {}
    for chart in shown:
        editions.setdefault((chart['edition']['start'], chart['edition']['expires']), []).append(chart)
    return 'FAA ' + '; '.join(_edition_words(group, now) for group in editions.values())


def _chart_source(box):
    """The live chart build as the source of a figure over ``box`` (``[west, south, east, north]``), or None where it may not be one:
    no live build, no charts here, the area not wholly inside the build's bounds or touching a place ArcGIS draws (§4.6)."""
    west, south, east, north = box
    shift = ((west + east) / 2 + 180) % 360 - 180 - (west + east) / 2
    box = [west + shift, south, east + shift, north]
    where = chart_state.root()
    vfr = (chart_serve.config(where) or {}).get('vfr')
    if vfr is None:
        return None
    bounds = vfr['bounds']
    if not (bounds[0] <= box[0] and bounds[1] <= box[1] and box[2] <= bounds[2] and box[3] <= bounds[3]):
        return None
    if any(box[0] < f[2] and f[0] < box[2] and box[1] < f[3] and f[1] < box[3] for f in vfr['fallback']):
        return None
    build = vfr['build']
    try:
        charts = [c for c in json.loads(chart_serve.REGISTRY.coverage(where, build))['charts'] if _under_area(c, box)]
    except (chart_serve.Gone, ValueError, KeyError):
        return None
    if not charts:
        return None

    def read(z, x, y):
        try:
            return chart_serve.REGISTRY.tile(where, build, z, x, y)
        except chart_serve.OutOfRange:          # a frame is wider than its area, and may run off the build's edge
            return chart_serve.TRANSPARENT

    now = chart_state.now_utc()
    return {'tile_px': chart_serve.TILE, 'max_zoom': max(c['storedTo'] for c in charts), 'min_zoom': vfr['minZoom'], 'build': build,
            'read': read, 'attribution': lambda zoom: _chart_attribution(charts, zoom, now)}


def _in_lower_48(box):
    """Whether the area ``[west, south, east, north]`` lies wholly in the lower 48's box, its longitudes brought into the world."""
    west, south, east, north = box
    shift = ((west + east) / 2 + 180) % 360 - 180 - (west + east) / 2
    w, s, e, n = LOWER_48
    return w <= west + shift and east + shift <= e and s <= south and north <= n


def _figure_source(source_id, bounds):
    """What a figure over ``bounds`` is drawn from: imagery only in the lower 48 (else the topographic map), the charts where they can
    be on the sectional, else the source as named. A figure too wide for the build's coarsest level is left to ArcGIS's, which has
    coarser."""
    (south, west), (north, east) = bounds
    if source_id == 'satellite' and not _in_lower_48([west, south, east, north]):
        return _NO_IMAGERY
    if source_id != 'sectional':
        return source_id
    found = _chart_source([west, south, east, north])
    if found is None or choose_zoom(bounds, WIDTH_PX, HEIGHT_PX, found['tile_px'], found['max_zoom']) < found['min_zoom']:
        return source_id
    return found


def _strip_source(source_id, strip):
    """What a strip is drawn from, by the ground its turned rectangle reaches (a strip is a few tens of kilometres, so degrees at its
    middle will do for saying which charts it is on)."""
    if source_id not in ('sectional', 'satellite'):
        return source_id
    lat, lon = strip['centre']
    theta = math.radians(strip['course'] % 360)
    across, along = strip['width'] / 2, strip['length'] / 2
    metres_per_degree = 2 * math.pi * 6378137 / 360
    half_lat = (across * abs(math.sin(theta)) + along * abs(math.cos(theta))) / metres_per_degree
    half_lon = (across * abs(math.cos(theta)) + along * abs(math.sin(theta))) / (metres_per_degree * math.cos(math.radians(lat)))
    box = [lon - half_lon, lat - half_lat, lon + half_lon, lat + half_lat]
    if source_id == 'satellite':
        return source_id if _in_lower_48(box) else _NO_IMAGERY
    return _chart_source(box) or source_id


def _attribution(frame):
    words = frame.source['attribution']
    words = words(frame.zoom) if callable(words) else words
    note = getattr(frame, 'note', None)
    return f'{words} · {note}' if note else words


def jpeg(image):
    out = io.BytesIO()
    image.save(out, format='JPEG', quality=82, optimize=True)
    return out.getvalue()


# -- The plan over it -----------------------------------------------------------------------------------------------

ROUTE_COLOUR = '#5aa7d4'
FOCUS_COLOUR = '#ffd166'
ROLE_COLOURS = {'LZ': '#ffd166', 'PZ': '#6fe3a5', 'FARP': '#f0b429', 'HA': '#c9d0d8', 'LAAGER': '#c9d0d8', 'FALSE_LZ': '#e0a0ff'}


def _num(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


_HEX_COLOUR = re.compile(r'^#[0-9A-Fa-f]{6}$')


def _colour(value, default):
    """A colour from the model only as #RRGGBB: anything else (a pack member typed it) is the default, never markup."""
    return value if isinstance(value, str) and _HEX_COLOUR.match(value) else default


def _point(frame, lat, lon):
    if not (_num(lat) and _num(lon)):
        return None
    return frame.project(lat, lon)


def _label(x, y, text, size=22, colour='#ffffff', anchor='start', dx=12, dy=-10):
    text = escape(str(text))
    return (f'<text x="{x + dx:.1f}" y="{y + dy:.1f}" font-size="{size:.3g}" text-anchor="{anchor}" fill="{colour}" '
            f'stroke="#101317" stroke-width="5" paint-order="stroke" font-weight="700">{text}</text>')


def _polyline(frame, line, colour, width, dash=None, opacity=1.0):
    pts = [p for p in (_point(frame, lat, lon) for lat, lon in line) if p]
    if len(pts) < 2:
        return ''
    d = ' '.join(f'{x:.1f},{y:.1f}' for x, y in pts)
    dash_attr = f' stroke-dasharray="{dash}"' if dash else ''
    return (f'<polyline points="{d}" fill="none" stroke="#101317" stroke-width="{width + 4}" stroke-linejoin="round" '
            f'stroke-opacity="{0.6 * opacity:.2f}"/>'
            f'<polyline points="{d}" fill="none" stroke="{colour}" stroke-width="{width}" stroke-linejoin="round" '
            f'stroke-linecap="round" stroke-opacity="{opacity:.2f}"{dash_attr}/>')


def _arrow(x, y, heading, length, colour):
    """An arrow from (x, y) the way a heading points (true, map north up)."""
    rad = math.radians(heading)
    tx, ty = x + math.sin(rad) * length, y - math.cos(rad) * length
    left = math.radians(heading + 150)
    right = math.radians(heading - 150)
    head = 18
    return (f'<line x1="{x:.1f}" y1="{y:.1f}" x2="{tx:.1f}" y2="{ty:.1f}" stroke="{colour}" stroke-width="5" stroke-linecap="round"/>'
            f'<polygon points="{tx:.1f},{ty:.1f} {tx + math.sin(left) * head:.1f},{ty - math.cos(left) * head:.1f} '
            f'{tx + math.sin(right) * head:.1f},{ty - math.cos(right) * head:.1f}" fill="{colour}"/>')


def _nice_scale(metres):
    """The longest round distance (1, 2 or 5 times a power of ten) no longer than ``metres``."""
    if metres <= 0:
        return 0
    power = 10 ** math.floor(math.log10(metres))
    for step in (5, 2, 1):
        if step * power <= metres:
            return step * power
    return power


def overlay_svg(frame, spec, geometry, missing_tiles=0):
    """The plan over the frame as one SVG of the frame's size."""
    parts = []
    routes = geometry.get('routes') or {}
    stops = geometry.get('stops') or {}
    focus = spec.get('ref')
    kind = spec.get('kind')

    for ref in spec.get('routes') or list(routes):
        route = routes.get(ref)
        if not route:
            continue
        lit = kind in ('route', 'departure') and ref == focus
        colour = FOCUS_COLOUR if lit else _colour(route.get('color'), ROUTE_COLOUR)
        parts.append(_polyline(frame, route.get('line') or [], colour, 7 if lit else 5, opacity=1.0 if lit or kind != 'route' else 0.55))
        for p in route.get('points') or []:
            at = _point(frame, p.get('lat'), p.get('lon'))
            if not at:
                continue
            parts.append(f'<circle cx="{at[0]:.1f}" cy="{at[1]:.1f}" r="7" fill="#101317" stroke="{colour}" stroke-width="3"/>')
            if lit or kind in ('overview', 'rally'):
                parts.append(_label(*at, p.get('name') or '', size=20))

    for ref in spec.get('stops') or list(stops):
        stop = stops.get(ref)
        if not stop:
            continue
        at = _point(frame, stop.get('lat'), stop.get('lon'))
        if not at:
            continue
        colour = ROLE_COLOURS.get(stop.get('role'), '#ffd166')
        close = kind == 'stop' and ref == focus
        boundary = [p for p in (_point(frame, lat, lon) for lat, lon in (stop.get('boundary') or [])) if p]
        if close and len(boundary) >= 3:
            d = ' '.join(f'{x:.1f},{y:.1f}' for x, y in boundary)
            parts.append(f'<polygon points="{d}" fill="{colour}" fill-opacity="0.16" stroke="{colour}" stroke-width="4"/>')
        if close:
            for craft in stop.get('aircraft') or []:
                spot = _point(frame, craft.get('lat'), craft.get('lon'))
                if spot:
                    parts.append(f'<circle cx="{spot[0]:.1f}" cy="{spot[1]:.1f}" r="11" fill="#101317" stroke="#64f338" stroke-width="3"/>')
                    parts.append(_arrow(spot[0], spot[1], craft.get('heading') or 0, 26, '#64f338'))
            if _num(stop.get('landingHeading')):
                parts.append(_arrow(at[0] - math.sin(math.radians(stop['landingHeading'])) * 150,
                                    at[1] + math.cos(math.radians(stop['landingHeading'])) * 150,
                                    stop['landingHeading'], 120, '#ffffff'))
        x, y = at
        parts.append(f'<rect x="{x - 9:.1f}" y="{y - 9:.1f}" width="18" height="18" fill="#101317" stroke="{colour}" stroke-width="4"/>')
        parts.append(_label(x, y, stop.get('name') or '', size=26 if close else 22, colour='#ffffff'))

    for threat in geometry.get('threats') or []:
        at = _point(frame, threat.get('lat'), threat.get('lon'))
        if at:
            parts.append(f'<circle cx="{at[0]:.1f}" cy="{at[1]:.1f}" r="14" fill="#e06a62" fill-opacity="0.35" stroke="#e06a62" stroke-width="4"/>')
            parts.append(_label(*at, threat.get('name') or 'Threat', size=20, colour='#ffb3ad'))

    if kind == 'rally':
        for rally in geometry.get('rally') or []:
            at = _point(frame, rally.get('lat'), rally.get('lon'))
            if at:
                x, y = at
                parts.append(f'<polygon points="{x:.1f},{y - 16:.1f} {x + 14:.1f},{y + 10:.1f} {x - 14:.1f},{y + 10:.1f}" '
                             f'fill="#101317" stroke="#ffd166" stroke-width="4"/>')
                parts.append(_label(x, y, f"{rally.get('name')} ({rally.get('label')})", size=22, colour='#ffd166'))

    # North arrow (the map is north up), a scale bar and the attribution.
    parts.append('<g transform="translate(60 70)"><polygon points="0,-34 14,10 0,2 -14,10" fill="#ffffff" stroke="#101317" '
                 'stroke-width="3"/><text x="0" y="40" font-size="22" text-anchor="middle" fill="#ffffff" stroke="#101317" '
                 'stroke-width="4" paint-order="stroke" font-weight="800">N</text></g>')
    metres = _nice_scale(frame.metres_per_px() * frame.width * 0.22)
    if metres:
        bar = metres / frame.metres_per_px()
        words = f'{metres / 1000:g} km' if metres >= 1000 else f'{metres:g} m'
        y = frame.height - 40
        parts.append(f'<rect x="40" y="{y}" width="{bar:.1f}" height="10" fill="#ffffff" stroke="#101317" stroke-width="2"/>')
        parts.append(f'<text x="40" y="{y - 10}" font-size="20" fill="#ffffff" stroke="#101317" stroke-width="4" '
                     f'paint-order="stroke" font-weight="700">{escape(words)}</text>')
    note = _attribution(frame)
    if missing_tiles:
        note = f'{missing_tiles} map tile{"s" if missing_tiles != 1 else ""} could not be fetched · {note}'
    parts.append(f'<text x="{frame.width - 16}" y="{frame.height - 14}" font-size="16" text-anchor="end" fill="#ffffff" '
                 f'stroke="#101317" stroke-width="4" paint-order="stroke">{escape(note)}</text>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {frame.width} {frame.height}" class="fig-overlay">{"".join(parts)}</svg>'


def bounds_around(points, pad_m=300):
    """[[south, west], [north, east]] round lat/lon pairs, at least ``pad_m`` past them each way; None for none."""
    valid = [(lat, lon) for lat, lon in points if _num(lat) and _num(lon)]
    if not valid:
        return None
    lats = [p[0] for p in valid]
    lons = [p[1] for p in valid]
    d_lat = pad_m / 111320
    d_lon = d_lat / max(0.01, math.cos(math.radians(sum(lats) / len(lats))))
    return [[min(lats) - d_lat, min(lons) - d_lon], [max(lats) + d_lat, max(lons) + d_lon]]


def valid_bounds(bounds):
    try:
        (south, west), (north, east) = bounds
        return all(_num(v) for v in (south, west, north, east)) and -90 <= south < north <= 90 and west < east
    except (TypeError, ValueError):
        return False


def draw(spec, geometry, source_id):
    """A figure: its base map as JPEG bytes and its overlay as SVG, or None when the spec names no area."""
    bounds = spec.get('bounds')
    if not valid_bounds(bounds):
        return None
    frame = Frame(bounds, _figure_source(source_id, bounds))
    image, missing = base_image(frame, source_id)
    return {'jpeg': jpeg(image), 'svg': overlay_svg(frame, spec, geometry, missing), 'zoom': frame.zoom}


# -- Strip charts ---------------------------------------------------------------------------------------------------
#
# A strip (compileBrief's ``strips``) is a rectangle of ground along a route, ``length`` metres up its ``course`` (true)
# and ``width`` across, round ``centre``, drawn at ``scale`` with the direction of flight up. The base map is fetched
# north up round the turned rectangle, brought to the strip's own metres per pixel, turned and cut out in one affine
# transform; the plan is drawn over it in the strip's own pixels, so its words stay upright. The 1 km MGRS grid comes in
# the strip (``grid``, worked out by the client) and is only projected and drawn here.

STRIP_PX_PER_CM = 200 / 2.54     # the same 200 px to the printed inch as the other figures
PT = 200 / 72                    # pixels to a printed point
# Printed sizes, in points, of a strip's words: read on a kneeboard, so none under 6.
GRID_PT, LEG_PT, POINT_PT, PLACE_PT, NOTE_PT = 6, 7, 8, 7, 5
STRIP_MAX_MOSAIC_PX = 7000       # a mosaic larger than this is fetched a zoom coarser
STRIP_CM = (5.5, 21.5)          # the brief's strip as printed, width by length: compileBrief's STRIP_CM
STRIP_MAX_PATH = 4000
STRIP_MAX_ITEMS = 400
STRIP_MAX_LINES = 2000
STRIP_MAX_LINE_POINTS = 600
STRIP_MAX_GRID_POINTS = 40000
GRID_COLOURS = {'satellite': ('#ffffff', 0.62), 'topo': ('#1d3a6b', 0.55), 'sectional': ('#1d3a6b', 0.6)}


def _pair(value):
    return (value[0], value[1]) if isinstance(value, (list, tuple)) and len(value) == 2 and _num(value[0]) and _num(value[1]) else None


def _small_int(value):
    return isinstance(value, int) and not isinstance(value, bool) and 0 < value <= 1000


def _str_or_none(value):
    return value is None or isinstance(value, str)


def valid_strip(strip, sizes=(STRIP_CM,)):
    """Whether a strip is one this module can draw: its numbers finite and in range, its size one of the printed ``sizes`` at its
    scale (width by length in cm: the brief's strip unless the Export menu's page asks another; the image's pixels are the printed
    strip's, never the model's to choose), its lists and words of a size and type it will draw. A strip that is not is left out of
    the brief, never the brief failed for it."""
    if not isinstance(strip, dict):
        return False
    centre = _pair(strip.get('centre'))
    if not centre or not -85 < centre[0] < 85 or not -540 < centre[1] < 540:
        return False
    if not (_num(strip.get('course')) and 0 <= strip['course'] <= 360):
        return False
    if not (_num(strip.get('scale')) and 1000 <= strip['scale'] <= 10000000):
        return False
    if not any(_printed_as(strip, size) for size in sizes):
        return False
    if not (_small_int(strip.get('part')) and _small_int(strip.get('parts'))):
        return False
    if not all(_str_or_none(strip.get(k)) for k in ('name', 'courseText')):
        return False
    path = strip.get('path')
    if not isinstance(path, list) or not 2 <= len(path) <= STRIP_MAX_PATH or not all(_pair(p) for p in path):
        return False
    for key in ('points', 'legs', 'stops', 'threats', 'doghouses', 'ticks'):
        items = strip.get(key, [])
        if not isinstance(items, list) or len(items) > STRIP_MAX_ITEMS or not all(isinstance(i, dict) for i in items):
            return False
    if not all(_str_or_none(s.get('role')) for s in strip.get('stops', [])):
        return False
    grid = strip.get('grid')
    if grid is not None:
        lines = grid.get('lines') if isinstance(grid, dict) else None
        if not isinstance(lines, list) or len(lines) > STRIP_MAX_LINES:
            return False
        if not all(isinstance(l, dict) and isinstance(l.get('points'), list) and len(l['points']) <= STRIP_MAX_LINE_POINTS
                   and _str_or_none(l.get('kind')) and _str_or_none(l.get('axis')) and _str_or_none(l.get('text')) for l in lines):
            return False
        if sum(len(l['points']) for l in lines) > STRIP_MAX_GRID_POINTS:
            return False
        for key in ('squares', 'others'):
            if not isinstance(grid.get(key, []), list) or not all(isinstance(q, str) for q in grid.get(key, [])):
                return False
    return True


def _printed_as(strip, size):
    """Whether a strip's ground width and length are ``size`` (cm, width by length) printed at its scale, to 1%."""
    return all(_num(strip.get(key)) and abs(strip[key] / strip['scale'] * 100 - cm) <= cm * 0.01
               for key, cm in (('width', size[0]), ('length', size[1])))


class StripFrame:
    """A strip's own pixels: (0, 0) its top left, the course up, ``metres_per_px`` the same everywhere along it. Its size is the
    printed strip's at 200 px to the inch (``valid_strip`` has held it to a size the page prints)."""

    def __init__(self, strip, source_id):
        self.source = source_id if isinstance(source_id, dict) else SOURCES.get(source_id) or SOURCES['topo']
        self.tile_px = self.source['tile_px']
        self.width = round(strip['width'] / strip['scale'] * 100 * STRIP_PX_PER_CM)
        self.height = round(strip['length'] / strip['scale'] * 100 * STRIP_PX_PER_CM)
        self.metres_per_px = strip['length'] / self.height
        self.course = strip['course'] % 360
        theta = math.radians(self.course)
        self.cos, self.sin = math.cos(theta), math.sin(theta)
        lat, lon = strip['centre']
        self.mid_lat = lat
        ground = 2 * math.pi * 6378137 * math.cos(math.radians(lat))
        # The coarsest zoom still as sharp as the strip, so the mosaic is only ever brought down to it.
        zoom = math.ceil(math.log2(ground / (self.tile_px * self.metres_per_px)))
        # An imported map layer has tiles only from its own coarsest level (``min_zoom``); a base map from MIN_ZOOM.
        floor = self.source.get('min_zoom', MIN_ZOOM)
        self.zoom = max(floor, min(self.source.get('native_zoom', self.source['max_zoom']), zoom))
        while True:
            self.scale = self.metres_per_px / (ground / (self.tile_px * 2 ** self.zoom))   # world px per strip px
            half_w = self.scale * (self.width / 2 * abs(self.cos) + self.height / 2 * abs(self.sin)) + 2
            half_h = self.scale * (self.width / 2 * abs(self.sin) + self.height / 2 * abs(self.cos)) + 2
            if max(half_w, half_h) * 2 <= STRIP_MAX_MOSAIC_PX or self.zoom <= floor:
                break
            self.zoom -= 1
        self.cx, self.cy = world_px(lat, lon, self.zoom, self.tile_px)
        self.mosaic = SimpleNamespace(source=self.source, tile_px=self.tile_px, zoom=self.zoom,
                                      left=self.cx - half_w, top=self.cy - half_h,
                                      width=math.ceil(2 * half_w), height=math.ceil(2 * half_h))

    def project(self, lat, lon):
        """A place in the strip's pixels."""
        x, y = world_px(lat, lon, self.zoom, self.tile_px)
        dx, dy = x - self.cx, y - self.cy
        sx = (dx * self.cos + dy * self.sin) / self.scale
        sy = (-dx * self.sin + dy * self.cos) / self.scale
        return self.width / 2 + sx, self.height / 2 + sy


def _turned(frame, mosaic, fill):
    """A mosaic of the frame's tiles turned so the strip's course is up, at the strip's size."""
    cx, cy = frame.cx - frame.mosaic.left, frame.cy - frame.mosaic.top
    s = frame.scale
    if s > 1.05:
        # Brought down to the strip's scale first, so the turn does not alias the map's fine lines and words.
        size = (max(1, round(mosaic.width / s)), max(1, round(mosaic.height / s)))
        mosaic = mosaic.resize(size, Image.Resampling.LANCZOS)
        cx, cy, s = cx / frame.scale, cy / frame.scale, 1.0
    w, h, c, n = frame.width, frame.height, frame.cos, frame.sin
    data = (s * c, -s * n, cx - s * c * w / 2 + s * n * h / 2,
            s * n, s * c, cy - s * n * w / 2 - s * c * h / 2)
    return mosaic.transform((w, h), Image.Transform.AFFINE, data, resample=Image.Resampling.BICUBIC, fillcolor=fill)


def strip_image(frame, source_id):
    """The base map under a strip, turned so its course is up, as RGB of the strip's size; and the tiles not fetched."""
    mosaic, missing = base_image(frame.mosaic, source_id)
    return _turned(frame, mosaic, GROUND), missing


# -- Imported map layers on a strip (docs/MAP_LAYERS.md, docs/STRIP_CHARTS.md) ----------------------------------------
#
# A person's own map layer (a 1:50,000 sheet made into tiles) is drawn over the base map as the screen draws it, at the opacity they
# gave it. Its tiles are read from its file on this server (maplayers.serve), never fetched; who may see a file is the route's to
# decide (maplayers.access) before a layer reaches here. Where it has no tiles the base map shows through.

LAYER_MAX_TILES = 1200            # a layer that would take more tiles than this for one strip is left off it


def _layer_tile(digest, z, x, y):
    try:
        data = maplayer_serve.tile(digest, z, x, y)
    except LookupError:
        return None
    if not data:
        return None
    try:
        image = Image.open(io.BytesIO(data))
        image.load()
        return image.convert('RGBA')
    except Exception:  # noqa: BLE001 - a tile that cannot be read is left out, as one the file does not hold
        return None


def layer_image(strip, digest, opacity):
    """An imported map layer under a strip, turned as the base map is: RGBA of the strip's size, its alpha times ``opacity`` (a
    percentage, 10 to 100); None where the file is not here, holds nothing under the strip, or would take too many tiles."""
    try:
        described = maplayer_serve.describe(digest)
    except LookupError:
        return None
    if not described:
        return None
    min_zoom, max_zoom, tile_px = described
    frame = StripFrame(strip, {'tile_px': tile_px, 'max_zoom': max_zoom, 'native_zoom': max_zoom, 'min_zoom': min_zoom, 'attribution': ''})
    m = frame.mosaic
    count = 2 ** m.zoom
    first_x, first_y = math.floor(m.left / tile_px), math.floor(m.top / tile_px)
    last_x, last_y = math.floor((m.left + m.width - 1) / tile_px), math.floor((m.top + m.height - 1) / tile_px)
    wanted = [(tx, ty) for ty in range(first_y, last_y + 1) for tx in range(first_x, last_x + 1) if 0 <= ty < count]
    if not wanted or len(wanted) > LAYER_MAX_TILES:
        return None
    canvas = Image.new('RGBA', (m.width, m.height), (0, 0, 0, 0))
    found = 0
    for tx, ty in wanted:
        image = _layer_tile(digest, m.zoom, tx % count, ty)
        if image is None:
            continue
        found += 1
        if image.size != (tile_px, tile_px):
            image = image.resize((tile_px, tile_px))
        canvas.paste(image, (round(tx * tile_px - m.left), round(ty * tile_px - m.top)))
    if not found:
        return None
    # Resampled with its colours multiplied by its alpha, so a transparent edge does not darken what it is laid over.
    image = _turned(frame, canvas.convert('RGBa'), (0, 0, 0, 0)).convert('RGBA')
    if image.getchannel('A').getbbox() is None:
        return None
    keep = max(10, min(100, round(opacity))) / 100 if _num(opacity) else 1.0
    if keep < 1:
        image.putalpha(image.getchannel('A').point(lambda a: round(a * keep)))
    return image


def _crossings(points, edge, width, height):
    """Where a polyline crosses one edge of the strip: y for the long edges, x for the top and bottom."""
    at = {'left': ('x', 0.0), 'right': ('x', float(width)), 'top': ('y', 0.0), 'bottom': ('y', float(height))}[edge]
    out = []
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        if at[0] == 'x' and (x0 - at[1]) * (x1 - at[1]) < 0:
            out.append(y0 + (y1 - y0) * (at[1] - x0) / (x1 - x0))
        elif at[0] == 'y' and (y0 - at[1]) * (y1 - at[1]) < 0:
            out.append(x0 + (x1 - x0) * (at[1] - y0) / (y1 - y0))
    return out


# The north arrow's middle, in from the strip's top right corner so the right edge stays free for the grid's digits.
STRIP_NORTH_AT = (-66, 70)
LABEL_GAP = 2                    # px between two labels' boxes, their dark halos included
# How far a label may slide along its edge from where its line meets it, when that spot is taken: lines of one kind meet
# an edge at least 1 km apart (31 px at 1:250,000), so a label slid this far is still nearest its own line.
LABEL_SLIDES = (0, -6, 6, -12, 12)


def _label_box(x, baseline, words, size, anchor):
    """The box a bold label of digits takes, its 2.5 px halo included: each figure is about 0.6 of the type's size."""
    w = len(words) * size * 0.6 + 5
    x0 = {'start': x - 2.5, 'end': x - w + 2.5}.get(anchor, x - w / 2)
    return (x0, baseline - size * 0.75 - 2.5, x0 + w, baseline + 2.5)


def _fits(box, placed, width, height):
    x0, y0, x1, y1 = box
    if x0 < 1 or y0 < 1 or x1 > width - 1 or y1 > height - 1:
        return False
    g = LABEL_GAP
    return not any(x0 < b[2] + g and b[0] < x1 + g and y0 < b[3] + g and b[1] < y1 + g for b in placed)


def _edge_labels(points, text, axis, width, height, placed, colour, own_only):
    """A grid line's digits, once, just inside the strip where the line meets its edge: an easting's on the left edge and
    a northing's on the right (a turned strip crosses both kinds on both edges, so the side says which); a line that never
    reaches its own side, or finds no room there, is numbered where it does cross, at the top, the bottom or the other
    side, with E or N before the digits. A label goes only where its box is clear of every other (``placed``: the labels
    so far, the north arrow and the attribution), slid a little along the edge if it must (``LABEL_SLIDES``); at the top
    and the bottom in either of two rows, since lines a kilometre apart at 1:250,000 meet those edges closer together
    than a label is wide. Every line is given its own side first (``own_only``), and only then the others what is left."""
    own, other = ('left', 'right') if axis == 'easting' else ('right', 'left')
    mark = 'E' if axis == 'easting' else 'N'
    size = GRID_PT * PT
    for edge in (own,) if own_only else ('top', 'bottom', other):
        words = text if edge == own else mark + text
        for where in _crossings(points, edge, width, height):
            if edge in ('left', 'right'):
                x, anchor = (4, 'start') if edge == 'left' else (width - 4, 'end')
                spots = [(x, where + slide + size * 0.36, anchor) for slide in LABEL_SLIDES]
            else:
                spots = [(where + slide, (size * 0.75 + 4 + 20 * row) if edge == 'top' else (height - 6 - 20 * row), 'middle')
                         for slide in LABEL_SLIDES for row in (0, 1)]
            for x, baseline, anchor in spots:
                box = _label_box(x, baseline, words, size, anchor)
                if _fits(box, placed, width, height):
                    placed.append(box)
                    return [_label(x, baseline, words, size=size, colour=colour, anchor=anchor, dx=0, dy=0)]
    return []


def _inner_label(points, text, axis, width, height, placed, colour):
    """A line no edge had room to number is numbered on itself, a little way in from where it enters the strip at either
    end (as a topographic sheet prints values inside its neatline), with E or N before the digits, where it is clear."""
    size = GRID_PT * PT
    words = ('E' if axis == 'easting' else 'N') + text
    inside = []
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        steps = max(1, int(math.hypot(x1 - x0, y1 - y0) / 8))
        for k in range(steps):
            x, y = x0 + (x1 - x0) * k / steps, y0 + (y1 - y0) * k / steps
            if 8 <= x <= width - 8 and 8 <= y <= height - 8:
                inside.append((x, y))
    for i in range(min(30, (len(inside) + 1) // 2)):
        for x, y in (inside[i], inside[-1 - i]):
            box = _label_box(x, y + size * 0.36, words, size, 'middle')
            if _fits(box, placed, width, height):
                placed.append(box)
                return [_label(x, y + size * 0.36, words, size=size, colour=colour, anchor='middle', dx=0, dy=0)]
    return []


# A route's doghouse on a strip, as the map draws it (doghouses/doghouseBox.js): its roof and four rows, in the box's own units (the
# map's CSS pixels), scaled so its 12 px rows print at the legs' size. ``DOGHOUSE_HALF``: half its width and length.
DOGHOUSE_K = LEG_PT * PT / 12
DOGHOUSE_HALF = (32, 46)
DOGHOUSE_GAP = 10                # its own units between the box and the line
TICK_PT = 6
TICK_HALF = 9                    # px each side of the line a tick's bar reaches


def _along_and_across(frame, course):
    """A direction of flight on the strip (a true course, less the strip's own) as a unit vector in its pixels, the one to its
    right, and the turn off the strip's course in degrees."""
    a = math.radians(((course - frame.course) + 540) % 360 - 180)
    return (math.sin(a), -math.cos(a)), (math.cos(a), math.sin(a)), math.degrees(a)


def _box_extent(cx, cy, half_w, half_h, angle):
    """The upright box round a box of half sizes turned by ``angle`` degrees about its middle."""
    a = math.radians(angle)
    ex = abs(half_w * math.cos(a)) + abs(half_h * math.sin(a))
    ey = abs(half_w * math.sin(a)) + abs(half_h * math.cos(a))
    return (cx - ex, cy - ey, cx + ex, cy + ey)


def _reaches(p, q, half_w, half_h):
    """Whether the segment p–q, in a box's own frame, reaches into the box [-half_w, half_w] × [-half_h, half_h]."""
    t0, t1 = 0.0, 1.0
    for d, v, half in ((q[0] - p[0], p[0], half_w), (q[1] - p[1], p[1], half_h)):
        if abs(d) < 1e-9:
            if abs(v) > half:
                return False
            continue
        a, b = (-half - v) / d, (half - v) / d
        t0, t1 = max(t0, min(a, b)), min(t1, max(a, b))
        if t0 > t1:
            return False
    return True


class _Clutter:
    """What a doghouse on a strip keeps off: lines and dots it must not cover (the route, the ticks' bars, the checkpoints, the
    LZ/PZs and threats, the other doghouses: ``hard``), and boxes it had better not (the names, the ticks' times, the north
    arrow and the attribution: ``soft``). Each is a segment, a dot being one of no length, with how far to keep off it."""

    def __init__(self):
        self.hard, self.soft = [], []

    def line(self, points, pad, hard=True):
        for p, q in zip(points, points[1:]):
            (self.hard if hard else self.soft).append((p, q, pad))

    def dot(self, at, pad):
        self.hard.append((at, at, pad))

    def box(self, box, pad=LABEL_GAP):
        x0, y0, x1, y1 = box
        self.line([(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)], pad, hard=False)
        # A box's middle too, so a doghouse that would swallow it whole is caught.
        self.soft.append((((x0 + x1) / 2, (y0 + y1) / 2),) * 2 + (pad,))

    def near(self, at, reach):
        """Only what lies within ``reach`` of ``at``, so each place tried is measured against a few things, not the strip."""
        def close(item):
            (px, py), (qx, qy), pad = item
            return (min(px, qx) - pad - reach <= at[0] <= max(px, qx) + pad + reach
                    and min(py, qy) - pad - reach <= at[1] <= max(py, qy) + pad + reach)
        out = _Clutter()
        out.hard, out.soft = [c for c in self.hard if close(c)], [c for c in self.soft if close(c)]
        return out

    def hits(self, centre, half_w, half_h, angle, first=False):
        """How much a box of half sizes turned by ``angle`` about ``centre`` covers: a hard thing counts 10, a soft one 1; with
        ``first``, as soon as it covers anything."""
        a = math.radians(angle)
        c, s = math.cos(a), math.sin(a)

        def own(x, y):
            dx, dy = x - centre[0], y - centre[1]
            return dx * c + dy * s, -dx * s + dy * c
        total = 0
        for weight, items in ((10, self.hard), (1, self.soft)):
            for p, q, pad in items:
                if _reaches(own(*p), own(*q), half_w + pad, half_h + pad):
                    total += weight
                    if first:
                        return total
        return total


# Where a doghouse is tried, nearest its leg first: slid along the leg (px), stood further off the line (px), the left side.
DOGHOUSE_SLIDES = tuple(sorted({k * 12 * sign for k in range(0, 13) for sign in (1, -1)}, key=lambda v: (abs(v), -v)))
DOGHOUSE_FURTHER = tuple(range(0, 73, 8))
DOGHOUSE_LEFT_COST = 48


def _strip_doghouses(frame, strip, placed, clutter):
    """Each leg's doghouse on the strip, beside the line on the right of the way flown, turned to the leg so it reads upright
    flying it. It stands where it covers nothing of ``clutter`` (the route, the ticks, the names: never the line it explains),
    nearest its leg first: slid along it, further off it, then on its left; where nothing is clear, where it covers least. Its
    box is kept clear of the grid's digits, and of the doghouses after it."""
    out = []
    width, height = frame.width, frame.height
    half_w, half_h = DOGHOUSE_HALF[0] * DOGHOUSE_K, DOGHOUSE_HALF[1] * DOGHOUSE_K
    base = half_w + DOGHOUSE_GAP * DOGHOUSE_K
    reach = max(map(abs, DOGHOUSE_SLIDES)) + base + max(DOGHOUSE_FURTHER) + math.hypot(half_w, half_h) + 12
    for house in strip.get('doghouses') or []:
        at = _point(frame, house.get('lat'), house.get('lon')) if isinstance(house, dict) else None
        if not at or not (0 <= at[0] <= width and 0 <= at[1] <= height) or not _num(house.get('course')):
            continue
        box = house.get('box') if isinstance(house.get('box'), dict) else {}
        along, right, angle = _along_and_across(frame, house['course'])
        near = clutter.near(at, reach)
        tried = []
        for side, side_cost in ((1, 0), (-1, DOGHOUSE_LEFT_COST)):
            for further in DOGHOUSE_FURTHER:
                for slide in DOGHOUSE_SLIDES:
                    off = (base + further) * side
                    cx = at[0] + right[0] * off + along[0] * slide
                    cy = at[1] + right[1] * off + along[1] * slide
                    x0, y0, x1, y1 = _box_extent(cx, cy, half_w, half_h, angle)
                    if x0 < 2 or y0 < 2 or x1 > width - 2 or y1 > height - 2:
                        continue
                    tried.append((abs(slide) + 2 * further + side_cost, len(tried), cx, cy))
        tried.sort()
        best = next(((cx, cy) for _, _, cx, cy in tried if not near.hits((cx, cy), half_w, half_h, angle, first=True)), None)
        if best is None and tried:
            best = min(tried, key=lambda t: (near.hits((t[2], t[3]), half_w, half_h, angle), t[:2]))[2:]
        if best is None:
            # A strip too small for a doghouse anywhere: beside the line as ever, slid onto the strip as far as it goes.
            cx, cy = at[0] + right[0] * base, at[1] + right[1] * base
            x0, y0, x1, y1 = _box_extent(cx, cy, half_w, half_h, angle)
            best = (cx + max(0, 2 - x0) - max(0, x1 - (width - 2)), cy + max(0, 2 - y0) - max(0, y1 - (height - 2)))
        cx, cy = best
        placed.append(_box_extent(cx, cy, half_w, half_h, angle))
        a = math.radians(angle)
        corners = [(cx + x * math.cos(a) - y * math.sin(a), cy + x * math.sin(a) + y * math.cos(a))
                   for x, y in ((-half_w, -half_h), (half_w, -half_h), (half_w, half_h), (-half_w, half_h), (-half_w, -half_h))]
        clutter.line(corners, 4)

        def row(y, words):
            return (f'<text x="0" y="{y}" font-size="12" text-anchor="middle" font-family="Menlo, Consolas, monospace" '
                    f'font-weight="700" fill="#000000">{escape(words)}</text>')
        minutes, seconds = _text_of(box.get('minutes'), 4) or '--', _text_of(box.get('seconds'), 4) or '--'
        out.append(
            f'<g transform="translate({cx:.1f} {cy:.1f}) rotate({angle:.2f}) scale({DOGHOUSE_K:.3f})">'
            '<polygon points="-32,-26 32,-26 0,-46" fill="#000000"/>'
            f'<text x="0" y="-29" font-size="10" text-anchor="middle" font-weight="700" fill="#ffffff">{escape(_text_of(box.get("id"), 12))}</text>'
            '<rect x="-31" y="-26" width="62" height="71" fill="#ffffff" stroke="#000000" stroke-width="2"/>'
            '<path d="M-31,-8.25 H31 M-31,9.5 H31 M-31,27.25 H31" stroke="#000000" stroke-width="1"/>'
            + row(-12.5, f'{_text_of(box.get("heading"), 4) or "---"}°')
            + row(5.25, f'{minutes}+{seconds}')
            + row(23, f'{_text_of(box.get("distance"), 7) or "--"} km')
            + row(40.75, f'{_text_of(box.get("airspeed"), 5) or "--"} kts')
            + '</g>')
    return out


def _strip_ticks(frame, strip, placed, clutter):
    """The route's tick marks on the strip: a bar across the line, black on white, and its time on a white pill off its left end
    (the doghouses stand on the right), each time only where it is clear of what is placed; the bars, and the times. Both go into
    ``clutter``, for the doghouses to keep off."""
    bars, labels = [], []
    width, height = frame.width, frame.height
    size = TICK_PT * PT
    for tick in strip.get('ticks') or []:
        at = _point(frame, tick.get('lat'), tick.get('lon')) if isinstance(tick, dict) else None
        if not at or not (0 <= at[0] <= width and 0 <= at[1] <= height) or not _num(tick.get('bearing')):
            continue
        _, right, _ = _along_and_across(frame, tick['bearing'])
        x0, y0 = at[0] - right[0] * TICK_HALF, at[1] - right[1] * TICK_HALF
        x1, y1 = at[0] + right[0] * TICK_HALF, at[1] + right[1] * TICK_HALF
        line = f'x1="{x0:.1f}" y1="{y0:.1f}" x2="{x1:.1f}" y2="{y1:.1f}"'
        clutter.line([(x0, y0), (x1, y1)], 6)
        bars.append(f'<line {line} stroke="#ffffff" stroke-width="8" stroke-linecap="round"/>'
                    f'<line {line} stroke="#0b0f14" stroke-width="4" stroke-linecap="round"/>')
        words = _text_of(tick.get('label'), 12)
        if not words:
            continue
        # Off the bar's left end, upright: the strip's course is up, and a leg on it turns off that by little.
        lx, ly = at[0] - right[0] * (TICK_HALF + 5), at[1] - right[1] * (TICK_HALF + 5)
        w = len(words) * size * 0.6 + 8
        bx0 = lx - w if right[0] >= 0 else lx
        box = (bx0, ly - size * 0.62, bx0 + w, ly + size * 0.62)
        if not _fits(box, placed, width, height):
            continue
        placed.append(box)
        clutter.box(box)
        labels.append(f'<rect x="{box[0]:.1f}" y="{box[1]:.1f}" width="{w:.1f}" height="{box[3] - box[1]:.1f}" rx="3" '
                      f'fill="#ffffff" fill-opacity="0.94" stroke="#0b0f14" stroke-width="1.4"/>'
                      f'<text x="{bx0 + w / 2:.1f}" y="{ly + size * 0.36:.1f}" font-size="{size:.1f}" text-anchor="middle" font-weight="700" '
                      f'fill="#0b0f14">{escape(words)}</text>')
    return bars, labels


def strip_overlay_svg(frame, strip, source_id, missing_tiles=0):
    """The plan over a strip, in the strip's pixels: the grid and its digits, the route, its checkpoints, a note on each
    leg, the LZ/PZs and threats on it, a north arrow turned to true north, a scale bar and the attribution."""
    parts = []
    width, height = frame.width, frame.height
    grid_colour, grid_opacity = GRID_COLOURS.get(source_id, GRID_COLOURS['topo'])
    label_colour = '#ffffff'
    grid = strip.get('grid') if isinstance(strip.get('grid'), dict) else {}
    nx, ny = width + STRIP_NORTH_AT[0], STRIP_NORTH_AT[1]
    note = _attribution(frame)
    layers = getattr(frame, 'layers', None) or []
    if layers:
        names = ', '.join(layers[:2]) + (f' and {len(layers) - 2} more' if len(layers) > 2 else '')
        note = f'{names} over {note}'
    if missing_tiles:
        note = f'{missing_tiles} map tile{"s" if missing_tiles != 1 else ""} not fetched · {note}'
    note_size = NOTE_PT * PT
    # What the grid's digits keep clear of: the north arrow and its N, and the attribution along the bottom right.
    placed = [(nx - 26, ny - 26, nx + 26, ny + 24 + GRID_PT * PT + 3),
              (width - 8 - len(note) * note_size * 0.55, height - 5 - note_size * 0.75, width - 4, height - 2)]
    # What the doghouses keep off: the route and what is on it, with their names, and the north arrow and the attribution.
    clutter = _Clutter()
    for box in placed:
        clutter.box(box)
    path = [p for p in (_pair(q) for q in strip.get('path') or []) if p]
    route = [frame.project(lat, lon) for lat, lon in path]
    clutter.line(route, 8)
    stops = [(at, stop) for at, stop in ((_point(frame, s.get('lat'), s.get('lon')) if isinstance(s, dict) else None, s)
                                         for s in strip.get('stops') or []) if at]
    points = [(at, point) for at, point in ((_point(frame, q.get('lat'), q.get('lon')) if isinstance(q, dict) else None, q)
                                            for q in strip.get('points') or []) if at]
    for at, stop in stops:
        left = at[0] > width / 2
        clutter.dot(at, 15)
        clutter.box(_label_box(at[0] + (-13 if left else 13), at[1] - 9, _text_of(stop.get('name')), PLACE_PT * PT,
                               'end' if left else 'start'))
    for at, point in points:
        left = at[0] > width / 2
        clutter.dot(at, 11)
        clutter.box(_label_box(at[0] + (-12 if left else 12), at[1] + 7, _text_of(point.get('name')), POINT_PT * PT,
                               'end' if left else 'start'))
    for threat in strip.get('threats') or []:
        at = _point(frame, threat.get('lat'), threat.get('lon')) if isinstance(threat, dict) else None
        if at:
            clutter.dot(at, 16)
    # The ticks first, then the doghouses clear of them and of the route; and both before the grid's digits, which keep clear
    # of them rather than they of the digits.
    tick_bars, tick_labels = _strip_ticks(frame, strip, placed, clutter)
    doghouses = _strip_doghouses(frame, strip, placed, clutter)
    numbered = []
    for line in grid.get('lines') or []:
        pts = [frame.project(*p) for p in (_pair(q) for q in line.get('points') or []) if p]
        if len(pts) < 2:
            continue
        kind = line.get('kind')
        weight = {'zone': 2.4, 'major': 1.8}.get(kind, 0.9)
        dash = ' stroke-dasharray="10 6"' if kind == 'zone' else ''
        d = ' '.join(f'{x:.1f},{y:.1f}' for x, y in pts)
        parts.append(f'<polyline points="{d}" fill="none" stroke="{grid_colour}" stroke-width="{weight}" '
                     f'stroke-opacity="{grid_opacity}"{dash}/>')
        text = line.get('text')
        if isinstance(text, str) and kind != 'zone':
            numbered.append((pts, text[:4], line.get('axis')))
    left_over = []
    for pts, text, axis in numbered:
        label = _edge_labels(pts, text, axis, width, height, placed, label_colour, own_only=True)
        parts.extend(label) if label else left_over.append((pts, text, axis))
    bare = []
    for pts, text, axis in left_over:
        label = _edge_labels(pts, text, axis, width, height, placed, label_colour, own_only=False)
        parts.extend(label) if label else bare.append((pts, text, axis))
    for pts, text, axis in bare:
        parts.extend(_inner_label(pts, text, axis, width, height, placed, label_colour))

    if len(route) >= 2:
        d = ' '.join(f'{x:.1f},{y:.1f}' for x, y in route)
        parts.append(f'<polyline points="{d}" fill="none" stroke="#101317" stroke-width="9" stroke-linejoin="round" stroke-opacity="0.7"/>'
                     f'<polyline points="{d}" fill="none" stroke="{FOCUS_COLOUR}" stroke-width="5" stroke-linejoin="round" stroke-linecap="round"/>')
    parts.extend(tick_bars)

    for at, stop in stops:
        colour = ROLE_COLOURS.get(stop.get('role'), '#ffd166')
        parts.append(f'<rect x="{at[0] - 8:.1f}" y="{at[1] - 8:.1f}" width="16" height="16" fill="#101317" stroke="{colour}" stroke-width="3.5"/>')
        parts.append(_label(*at, _text_of(stop.get('name')), size=PLACE_PT * PT, anchor='end' if at[0] > width / 2 else 'start',
                            dx=-13 if at[0] > width / 2 else 13, dy=-9))
    for threat in strip.get('threats') or []:
        at = _point(frame, threat.get('lat'), threat.get('lon')) if isinstance(threat, dict) else None
        if at:
            parts.append(f'<circle cx="{at[0]:.1f}" cy="{at[1]:.1f}" r="11" fill="#e06a62" fill-opacity="0.35" stroke="#e06a62" stroke-width="3"/>')
            parts.append(_label(*at, _text_of(threat.get('name')) or 'Threat', size=PLACE_PT * PT, colour='#ffb3ad'))

    for at, point in points:
        left = at[0] > width / 2
        parts.append(f'<circle cx="{at[0]:.1f}" cy="{at[1]:.1f}" r="7" fill="#101317" stroke="{FOCUS_COLOUR}" stroke-width="3"/>')
        parts.append(_label(*at, _text_of(point.get('name')), size=POINT_PT * PT, anchor='end' if left else 'start',
                            dx=-12 if left else 12, dy=7))

    for leg in strip.get('legs') or []:
        at = _pair(leg.get('at')) if isinstance(leg, dict) else None
        if not at:
            continue
        x, y = frame.project(*at)
        right = x <= width / 2
        anchor, dx = ('start', 14) if right else ('end', -14)
        lines = [' '.join(t for t in (_text_of(leg.get('course')), _text_of(leg.get('distance'))) if t),
                 _text_of(leg.get('time')), _text_of(leg.get('altitude'))]
        for i, words in enumerate(w for w in lines if w):
            parts.append(_label(x, y, words, size=LEG_PT * PT, colour='#ffd166', anchor=anchor, dx=dx, dy=-12 + i * (LEG_PT * PT + 2)))
    parts.extend(tick_labels)
    parts.extend(doghouses)

    # North, turned to true north on the strip; a scale only where there is no grid (the 1 km squares are the scale, and
    # a bar in a corner would leave the lines that cross it unnumbered); and whose map it is.
    parts.append(f'<g transform="translate({nx} {ny}) rotate({-frame.course:.2f})"><polygon points="0,-24 11,9 0,3 -11,9" '
                 f'fill="#ffffff" stroke="#101317" stroke-width="2.5"/></g>'
                 f'<text x="{nx}" y="{ny + 24 + GRID_PT * PT:.0f}" font-size="{GRID_PT * PT:.1f}" text-anchor="middle" fill="#ffffff" stroke="#101317" '
                 f'stroke-width="4" paint-order="stroke" font-weight="800">N</text>')
    metres = None if numbered else _nice_scale(frame.metres_per_px * width * 0.45)
    if metres:
        bar = metres / frame.metres_per_px
        words = f'{metres / 1000:g} km' if metres >= 1000 else f'{metres:g} m'
        y = height - 38
        parts.append(f'<rect x="12" y="{y}" width="{bar:.1f}" height="8" fill="#ffffff" stroke="#101317" stroke-width="1.5"/>')
        parts.append(f'<text x="12" y="{y - 7}" font-size="{GRID_PT * PT:.1f}" fill="#ffffff" stroke="#101317" stroke-width="4" '
                     f'paint-order="stroke" font-weight="700">{escape(words)}</text>')
    parts.append(f'<text x="{width - 6}" y="{height - 5}" font-size="{note_size:.1f}" text-anchor="end" fill="#ffffff" '
                 f'stroke="#101317" stroke-width="3" paint-order="stroke">{escape(note)}</text>')
    # Stretched as the image is, so the plan never drifts off the map if the box is a hair off the strip's shape.
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" preserveAspectRatio="none" '
            f'class="fig-overlay">{"".join(parts)}</svg>')


def _text_of(value, limit=60):
    return value[:limit] if isinstance(value, str) else ''


def draw_strip(strip, source_id, layers=(), sizes=(STRIP_CM,)):
    """A strip chart: its base map turned course up, with any imported map layers over it (``layers``: ``{sha256, opacity, name}``,
    bottom first, each one the caller has made sure the person may see), as JPEG bytes, and the plan over it as SVG; None for a
    strip this module cannot draw or not of one of the printed ``sizes``."""
    if not valid_strip(strip, sizes):
        return None
    frame = StripFrame(strip, _strip_source(source_id, strip))
    image, missing = strip_image(frame, source_id)
    frame.layers = []
    for layer in layers:
        over = layer_image(strip, layer.get('sha256'), layer.get('opacity'))
        if over is None:
            continue
        image = Image.alpha_composite(image.convert('RGBA'), over)
        frame.layers.append(_text_of(layer.get('name'), 40) or 'Map layer')
    drawn_on = frame.source.get('id', source_id)          # the topographic map where imagery reaches outside the lower 48
    return {'jpeg': jpeg(image.convert('RGB')), 'svg': strip_overlay_svg(frame, strip, drawn_on, missing),
            'width': frame.width, 'height': frame.height}
