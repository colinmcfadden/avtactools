"""A whole mission printed as a landscape map book, from the web's Export menu (``POST /api/mission/pdf``): an overview fitted to the
mission with an index of the pages, pages at a set scale over the routes, then a nav log for each route and tables of the threats and
LZ/PZs. For a simulator, or a crew's situational awareness.

The web gathers the mission and works out the pages (feature/missionPdf/missionPdf.js): where each page's middle is, which pages lie
round it, the MGRS grid over it, and the tables' words, from the same planner the route panel shows. This draws each page's base map
(public domain only: USGS's topographic map, USDA's NAIP imagery or the FAA's charts, never Mapbox's, whose terms allow no printed
copy) at a true scale, the plan over it as SVG, and lays the pages out for Gotenberg. Nothing is kept.

A page is north up and true to its scale at its middle (Web Mercator, as the map is: over a page tens of kilometres across the scale
drifts by well under a percent). Its box on the paper is the server's, by paper (PAPERS, held with the web's by
contracts/fixtures/brief/mission-layouts.json), never the body's to choose.
"""

import math
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace
from xml.sax.saxutils import escape

from jinja2 import Environment, FileSystemLoader, select_autoescape
from markupsafe import Markup

from brief import figures

_TEMPLATES = Path(__file__).resolve().parent / 'templates'
_env = Environment(loader=FileSystemLoader(str(_TEMPLATES)), autoescape=select_autoescape(['html']))

PPI = 200                       # image pixels to the printed inch, as the brief's figures
PT = PPI / 72                   # image pixels to a printed point
EARTH_R = 6378137.0
NM_M = 1852.0

# Each paper, landscape: its width and height, the map's box on a page, and the most pages at a set scale printed at once, in inches.
# The box leaves Chromium's margins (0.5 in each side, 0.62 top and bottom for the header and footer), a column of 1.95 in beside the
# map and a gap of 0.15 in before it, and 0.12 in to spare under it. The pages are drawn while the request waits (Cloudflare gives it
# 100 s), so a larger paper prints fewer.
PAPERS = {
    'letter': {'width': 11.0, 'height': 8.5, 'mapWidth': 7.85, 'mapHeight': 7.14, 'maxPages': 24},
    'tabloid': {'width': 17.0, 'height': 11.0, 'mapWidth': 13.85, 'mapHeight': 9.64, 'maxPages': 12},
    'a4': {'width': 11.69, 'height': 8.27, 'mapWidth': 8.54, 'mapHeight': 6.91, 'maxPages': 24},
    'a3': {'width': 16.54, 'height': 11.69, 'mapWidth': 13.39, 'mapHeight': 10.33, 'maxPages': 12},
}
SCALES = (50000, 100000)
OVERVIEW_SCALES = (10000, 20000000)
SIDE_IN = 1.95
GAP_IN = 0.15
DRAWERS = 4                     # pages drawn at once, each fetching its tiles 8 at a time

MAX_ROUTES = 60
MAX_LINE_POINTS = 6000
MAX_ROUTE_POINTS = 400
MAX_LINES = 60                  # FLOTs and phase lines
MAX_THREATS = 500
MAX_LZS = 150
MAX_LOCAL_POINTS = 3000
MAX_GRID_LINES = 3000
MAX_GRID_POINTS = 120000
MAX_INDEX = 200
MAX_TABLE_ROWS = 400
MAX_CELL = 160

NAV_COLUMNS = ('', 'Point', 'Type', 'Grid', 'Course', 'Dist', 'Leg', 'Elapsed', 'Clock', 'Altitude', 'Airspeed', 'GS')
THREAT_COLUMNS = ('Name', 'Grid', 'Detection', 'Engagement', 'Notes')
LZ_COLUMNS = ('Name', 'Grid', 'Elevation', 'Size', 'Landing', 'Slope')

# Printed sizes, in points.
POINT_PT, PLACE_PT, GRID_PT, SMALL_PT, NOTE_PT = 7.5, 8.5, 7, 6, 6
ROUTE_W = 1.5 * PT
GRID_COLOURS = figures.GRID_COLOURS
FLOT_COLOUR = '#2f8fff'
PL_COLOUR = '#0b0f14'
LZ_COLOUR = '#ffd166'
RING_COLOURS = {'detection': '#fbbf24', 'engagement': '#ef4444'}
SOURCE_WORDS = {'topo': 'USGS topographic map', 'satellite': 'USDA NAIP imagery', 'sectional': 'FAA VFR sectional'}


class BadMission(ValueError):
    """The body is not a mission this server can lay out."""


# -- Reading the body, never trusting it -----------------------------------------------------------------------------------------

def _num(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def _text(value, limit=MAX_CELL):
    return value[:limit] if isinstance(value, str) else ''


def _place(value):
    """``[lat, lon]`` as a pair of finite numbers in range, or None."""
    if not isinstance(value, (list, tuple)) or len(value) != 2 or not (_num(value[0]) and _num(value[1])):
        return None
    lat, lon = value
    return (float(lat), float(lon)) if -85 < lat < 85 and -540 < lon < 540 else None


def _places(value, limit):
    """A list of places, or None where it is not one or is longer than ``limit``: one place that is not one spoils it."""
    if not isinstance(value, list) or len(value) > limit:
        return None
    out = [_place(p) for p in value]
    return out if all(out) else None


def _dicts(value, limit):
    return [v for v in value[:limit] if isinstance(v, dict)] if isinstance(value, list) else []


def _colour(value, default):
    return figures._colour(value, default)


def _geometry(body):
    """What is planned, in the shapes this module draws; anything it cannot read is left out."""
    raw = body.get('geometry') if isinstance(body.get('geometry'), dict) else {}
    routes = []
    budget = MAX_LINE_POINTS * 4
    for route in _dicts(raw.get('routes'), MAX_ROUTES):
        line = _places(route.get('line'), MAX_LINE_POINTS)
        if not line or len(line) < 2 or len(line) > budget:
            continue
        budget -= len(line)
        points = []
        for p in _dicts(route.get('points'), MAX_ROUTE_POINTS):
            at = _place([p.get('lat'), p.get('lon')])
            if at:
                shape = p.get('shape') if p.get('shape') in ('square', 'triangle', 'circle', 'diamond') else 'circle'
                points.append({'at': at, 'name': _text(p.get('name'), 24), 'shape': shape})
        routes.append({'name': _text(route.get('name'), 60), 'colour': _colour(route.get('color'), figures.ROUTE_COLOUR),
                       'line': line, 'points': points})
    flots = []
    for flot in _dicts(raw.get('flots'), MAX_LINES):
        line = _places(flot.get('points'), 2000)
        if line and len(line) >= 2:
            flots.append({'line': line, 'flipped': flot.get('flipped') is True})
    phase_lines = []
    for pl in _dicts(raw.get('phaseLines'), MAX_LINES):
        line = _places(pl.get('points'), 2000)
        if line and len(line) >= 2:
            phase_lines.append({'line': line, 'name': _text(pl.get('name'), 24)})
    threats = []
    for t in _dicts(raw.get('threats'), MAX_THREATS):
        at = _place([t.get('lat'), t.get('lon')])
        if not at:
            continue
        rings = []
        for ring in _dicts(t.get('rings'), 2):
            if ring.get('kind') in RING_COLOURS and _num(ring.get('nm')) and 0 < ring['nm'] <= 500:
                rings.append({'kind': ring['kind'], 'nm': float(ring['nm'])})
        threats.append({'at': at, 'name': _text(t.get('name'), 40), 'colour': _colour(t.get('color'), '#ef4444'), 'rings': rings})
    lzs = []
    for lz in _dicts(raw.get('lzs'), MAX_LZS):
        at = _place([lz.get('lat'), lz.get('lon')])
        if not at:
            continue
        boundary = _places(lz.get('boundary'), 2000) if lz.get('boundary') is not None else None
        lzs.append({'at': at, 'name': _text(lz.get('name'), 40), 'boundary': boundary if boundary and len(boundary) >= 3 else None})
    local = []
    for p in _dicts(raw.get('localPoints'), MAX_LOCAL_POINTS):
        at = _place([p.get('lat'), p.get('lon')])
        if at:
            local.append({'at': at, 'name': _text(p.get('name'), 24), 'colour': _colour(p.get('color'), '#c9d0d8')})
    return {'routes': routes, 'flots': flots, 'phaseLines': phase_lines, 'threats': threats, 'lzs': lzs, 'localPoints': local}


def _grid(value):
    """A page's MGRS grid as the web worked it out (missionPdf.js's ``pageGrid``), or an empty one where it is not readable."""
    empty = {'lines': [], 'spacing': None, 'squares': []}
    if not isinstance(value, dict) or not isinstance(value.get('lines'), list) or len(value['lines']) > MAX_GRID_LINES:
        return empty
    lines, total = [], 0
    for line in value['lines']:
        if not isinstance(line, dict):
            return empty
        points = _places(line.get('points'), 2000)
        if not points or len(points) < 2:
            continue
        total += len(points)
        if total > MAX_GRID_POINTS:
            return empty
        kind = line.get('kind') if line.get('kind') in ('zone', 'major', 'minor') else 'minor'
        axis = line.get('axis') if line.get('axis') in ('easting', 'northing') else None
        text = _text(line.get('text'), 4) if kind != 'zone' else ''
        lines.append({'kind': kind, 'axis': axis, 'text': text, 'points': points})
    spacing = value.get('spacing') if value.get('spacing') in (1000, 10000, 100000) else None
    squares = [_text(q, 12) for q in value.get('squares') or [] if isinstance(q, str)][:12] if isinstance(value.get('squares'), list) else []
    return {'lines': lines, 'spacing': spacing, 'squares': squares}


def _rows(value, columns, limit=MAX_TABLE_ROWS):
    """A table's rows, each as many words as it has columns."""
    if not isinstance(value, list):
        return []
    return [[_text(cell) for cell in row] for row in value[:limit]
            if isinstance(row, list) and len(row) == len(columns) and all(isinstance(c, str) for c in row)]


def _tables(body):
    raw = body.get('tables') if isinstance(body.get('tables'), dict) else {}
    nav_logs = []
    for log in _dicts(raw.get('navLogs'), MAX_ROUTES):
        rows = _rows(log.get('rows'), NAV_COLUMNS)
        if rows:
            nav_logs.append({'name': _text(log.get('name'), 60), 'summary': _text(log.get('summary'), 300),
                             'totals': _text(log.get('totals'), 300), 'rows': rows,
                             'notes': [_text(n, 300) for n in (log.get('notes') or [])[:6] if isinstance(n, str)]
                             if isinstance(log.get('notes'), list) else []})
    return {'navLogs': nav_logs, 'threats': _rows(raw.get('threats'), THREAT_COLUMNS),
            'lzs': _rows(raw.get('lzs'), LZ_COLUMNS)}


def check(body):
    """The body's choices as (paper, scale, source), or BadMission."""
    if not isinstance(body, dict):
        raise BadMission('Send the mission to print.')
    paper = body.get('paper')
    if paper not in PAPERS:
        raise BadMission('Choose Letter, Tabloid, A4 or A3.')
    scale = body.get('scale')
    if scale not in SCALES or isinstance(scale, bool):
        raise BadMission('The pages are printed at 1:50,000 or 1:100,000.')
    source = body.get('map') if body.get('map') in figures.SOURCES else 'topo'
    overview = body.get('overview')
    if not isinstance(overview, dict) or not _place(overview.get('centre')) or not _num(overview.get('scale')) \
            or not OVERVIEW_SCALES[0] <= overview['scale'] <= OVERVIEW_SCALES[1]:
        raise BadMission('The mission has no overview to print.')
    pages = body.get('pages', [])
    if not isinstance(pages, list):
        raise BadMission('The pages are not readable.')
    if len(pages) > PAPERS[paper]['maxPages']:
        raise BadMission(f'At most {PAPERS[paper]["maxPages"]} pages can be printed at once on this paper.')
    return paper, scale, source


# -- A page's frame ----------------------------------------------------------------------------------------------------------

class MapFrame:
    """A page's map: north up, its middle at ``centre``, true to ``scale`` there, the size of the paper's map box at PPI. The base map
    is fetched at the zoom nearest the page's detail and brought to its pixels in one transform: a topographic map's words then print
    near the size it drew them, and a page takes a quarter of the tiles the next finer zoom would (imagery a zoom finer took 16 s a
    Tabloid page from USGS's cache, 2026-12-09, where the request has 100 s for them all)."""

    def __init__(self, centre, scale, box_in, source):
        self.source = source if isinstance(source, dict) else figures.SOURCES.get(source) or figures.SOURCES['topo']
        self.tile_px = self.source['tile_px']
        self.width = round(box_in[0] * PPI)
        self.height = round(box_in[1] * PPI)
        self.scale_denominator = scale
        self.metres_per_px = scale * 0.0254 / PPI
        lat, lon = centre
        self.mid_lat = lat
        self.cos, self.sin = 1.0, 0.0
        ground = 2 * math.pi * EARTH_R * math.cos(math.radians(lat))
        exact = math.log2(ground / (self.tile_px * self.metres_per_px))
        zoom = round(exact)
        floor = self.source.get('min_zoom', figures.MIN_ZOOM)
        self.zoom = max(floor, min(self.source.get('native_zoom', self.source['max_zoom']), zoom))
        while True:
            self.scale = self.metres_per_px / (ground / (self.tile_px * 2 ** self.zoom))     # world px per page px
            half_w, half_h = self.scale * self.width / 2 + 2, self.scale * self.height / 2 + 2
            if max(half_w, half_h) * 2 <= figures.STRIP_MAX_MOSAIC_PX or self.zoom <= floor:
                break
            self.zoom -= 1
        self.cx, self.cy = figures.world_px(lat, lon, self.zoom, self.tile_px)
        self.mosaic = SimpleNamespace(source=self.source, tile_px=self.tile_px, zoom=self.zoom, left=self.cx - half_w,
                                      top=self.cy - half_h, width=math.ceil(2 * half_w), height=math.ceil(2 * half_h))

    def project(self, lat, lon):
        x, y = figures.world_px(lat, lon, self.zoom, self.tile_px)
        return self.width / 2 + (x - self.cx) / self.scale, self.height / 2 + (y - self.cy) / self.scale


def _ground_box(centre, scale, box_in):
    """The page's ground as ``{centre, course, width, length}``, how figures._strip_source asks what a page is drawn from."""
    return {'centre': list(centre), 'course': 0, 'width': box_in[0] * 0.0254 * scale, 'length': box_in[1] * 0.0254 * scale}


# -- The plan over a page ------------------------------------------------------------------------------------------------------

def _runs(frame, line, pad=60):
    """A line projected onto the page, cut into the runs that come near it: a route on one page of many is not written out whole on
    every one of them."""
    w, h = frame.width, frame.height
    pts = [frame.project(lat, lon) for lat, lon in line]
    runs, run = [], []
    for i in range(len(pts)):
        if i + 1 < len(pts):
            (x0, y0), (x1, y1) = pts[i], pts[i + 1]
            near = not (max(x0, x1) < -pad or min(x0, x1) > w + pad or max(y0, y1) < -pad or min(y0, y1) > h + pad)
        else:
            near = False
        if near:
            if not run:
                run.append(pts[i])
            run.append(pts[i + 1])
        elif run:
            runs.append(run)
            run = []
    if run:
        runs.append(run)
    return runs


def _d(points):
    return ' '.join(f'{x:.1f},{y:.1f}' for x, y in points)


def _on_page(frame, at, pad=0):
    return -pad <= at[0] <= frame.width + pad and -pad <= at[1] <= frame.height + pad


def _ring(lat, lon, metres, steps=120):
    """A circle of ``metres`` round a place on the sphere, as places."""
    d = metres / EARTH_R
    p1, l1 = math.radians(lat), math.radians(lon)
    out = []
    for k in range(steps + 1):
        b = 2 * math.pi * k / steps
        p2 = math.asin(math.sin(p1) * math.cos(d) + math.cos(p1) * math.sin(d) * math.cos(b))
        l2 = l1 + math.atan2(math.sin(b) * math.sin(d) * math.cos(p1), math.cos(d) - math.sin(p1) * math.sin(p2))
        out.append((max(-84.9, min(84.9, math.degrees(p2))), math.degrees(l2)))
    return out


def _halo_label(x, y, words, size, colour='#ffffff', anchor='start', weight=700):
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size:.1f}" text-anchor="{anchor}" fill="{colour}" stroke="#101317" '
            f'stroke-width="{size * 0.24:.1f}" paint-order="stroke" font-weight="{weight}">{escape(words)}</text>')


def _box(x, baseline, words, size, anchor):
    """The box a bold label takes, its halo included: each character about 0.6 of the type's size."""
    w = len(words) * size * 0.6 + 6
    x0 = {'start': x - 3, 'end': x - w + 3}.get(anchor, x - w / 2)
    return (x0, baseline - size * 0.78 - 3, x0 + w, baseline + 3)


def _pill(x, y, words, size, anchor='middle', fill='#ffffff', ink='#0b0f14', border='#0b0f14'):
    """Words on a white pill, its middle at (x, y) (or its start or end, by ``anchor``); and the box it takes."""
    w = len(words) * size * 0.6 + size * 0.9
    h = size * 1.35
    x0 = {'start': x, 'end': x - w}.get(anchor, x - w / 2)
    svg = (f'<rect x="{x0:.1f}" y="{y - h / 2:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{h * 0.3:.1f}" fill="{fill}" '
           f'fill-opacity="0.95" stroke="{border}" stroke-width="{size * 0.1:.1f}"/>'
           f'<text x="{x0 + w / 2:.1f}" y="{y + size * 0.36:.1f}" font-size="{size:.1f}" text-anchor="middle" font-weight="700" '
           f'fill="{ink}">{escape(words)}</text>')
    return svg, (x0, y - h / 2, x0 + w, y + h / 2)


def _scallops(points, diameter, flipped):
    """A FLOT's scallops along a projected line: semicircles of ``diameter`` on its right as drawn (left when flipped), as the map
    draws them (flots.js's scallopRuns)."""
    out = []
    sweep = 0 if flipped else 1
    carry = 0.0
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        length = math.hypot(x1 - x0, y1 - y0)
        if length == 0:
            continue
        t = carry
        while t + diameter <= length + 1e-6:
            ax, ay = x0 + (x1 - x0) * t / length, y0 + (y1 - y0) * t / length
            bx, by = x0 + (x1 - x0) * (t + diameter) / length, y0 + (y1 - y0) * (t + diameter) / length
            out.append(f'M{ax:.1f},{ay:.1f} A{diameter / 2:.1f},{diameter / 2:.1f} 0 0 {sweep} {bx:.1f},{by:.1f}')
            t += diameter
        carry = t - length
    return ' '.join(out)


def _grid_svg(frame, grid, source_id, placed):
    """The grid's lines, and their digits just inside the page where they meet its edge: an easting's at the top and bottom, a
    northing's at the left and right, as a map sheet numbers them, each only where it is clear of what is placed."""
    colour, opacity = GRID_COLOURS.get(source_id, GRID_COLOURS['topo'])
    lines, labels = [], []
    w, h = frame.width, frame.height
    size = GRID_PT * PT
    for line in grid['lines']:
        runs = _runs(frame, line['points'], pad=4)
        if not runs:
            continue
        weight = {'zone': 2.6, 'major': 2.0}.get(line['kind'], 1.1)
        dash = ' stroke-dasharray="12 7"' if line['kind'] == 'zone' else ''
        for run in runs:
            lines.append(f'<polyline points="{_d(run)}" fill="none" stroke="{colour}" stroke-width="{weight}" '
                         f'stroke-opacity="{opacity}"{dash}/>')
        if not line['text'] or line['axis'] not in ('easting', 'northing'):
            continue
        edges = ('top', 'bottom') if line['axis'] == 'easting' else ('left', 'right')
        for run in runs:
            for edge in edges:
                for where in figures._crossings(run, edge, w, h):
                    if edge == 'top':
                        x, base, anchor = where, size * 0.8 + 6, 'middle'
                    elif edge == 'bottom':
                        x, base, anchor = where, h - 7, 'middle'
                    elif edge == 'left':
                        x, base, anchor = 6, where + size * 0.36, 'start'
                    else:
                        x, base, anchor = w - 6, where + size * 0.36, 'end'
                    box = _box(x, base, line['text'], size, anchor)
                    if figures._fits(box, placed, w, h):
                        placed.append(box)
                        labels.append(_halo_label(x, base, line['text'], size, anchor=anchor))
    return lines, labels


def _route_marker(x, y, shape, colour, r):
    if shape == 'square':
        return f'<rect x="{x - r:.1f}" y="{y - r:.1f}" width="{2 * r:.1f}" height="{2 * r:.1f}" fill="#101317" stroke="{colour}" stroke-width="{r * 0.45:.1f}"/>'
    if shape == 'triangle':
        return (f'<polygon points="{x:.1f},{y - r * 1.25:.1f} {x + r * 1.15:.1f},{y + r * 0.85:.1f} {x - r * 1.15:.1f},{y + r * 0.85:.1f}" '
                f'fill="#101317" stroke="{colour}" stroke-width="{r * 0.45:.1f}" stroke-linejoin="round"/>')
    if shape == 'diamond':
        return (f'<polygon points="{x:.1f},{y - r * 1.2:.1f} {x + r * 1.2:.1f},{y:.1f} {x:.1f},{y + r * 1.2:.1f} {x - r * 1.2:.1f},{y:.1f}" '
                f'fill="#101317" stroke="{colour}" stroke-width="{r * 0.45:.1f}"/>')
    return f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r:.1f}" fill="#101317" stroke="{colour}" stroke-width="{r * 0.45:.1f}"/>'


# Where a neighbouring page's number goes on the map: as fractions of its width and height, and pixels in from there (the corners
# clear of the north arrow, the scale bar and the attribution).
NEIGHBOUR_SPOTS = {
    'n': (0.5, 0.0, 0, 30), 'ne': (1.0, 0.0, -50, 30), 'e': (1.0, 0.5, -50, 0), 'se': (1.0, 1.0, -50, -64),
    's': (0.5, 1.0, 0, -30), 'sw': (0.0, 1.0, 50, -120), 'w': (0.0, 0.5, 50, 0), 'nw': (0.0, 0.0, 50, 170),
}
NEIGHBOUR_ARROWS = {'n': '↑', 'ne': '↗', 'e': '→', 'se': '↘', 's': '↓', 'sw': '↙', 'w': '←', 'nw': '↖'}


def map_svg(frame, geometry, grid, source_id, index=(), neighbours=None, attribution='', missing_tiles=0):
    """Everything over a page's base map, in its pixels: the grid and its digits, the threats' rings, the LZ/PZs, the phase lines
    and FLOTs, the local points, the routes and their points, the threats, the overview's index of pages, the neighbouring pages'
    numbers at the edges, a north arrow, a scale bar and the attribution."""
    w, h = frame.width, frame.height
    parts, labels, placed = [], [], []

    # What the grid's digits keep clear of: the north arrow, the scale bar, the attribution and the neighbours' numbers.
    north = (70, 92)
    placed.append((north[0] - 34, north[1] - 46, north[0] + 34, north[1] + 52))
    note = attribution
    if missing_tiles:
        note = f'{missing_tiles} map tile{"s" if missing_tiles != 1 else ""} not fetched · {note}'
    note_size = NOTE_PT * PT
    placed.append((w - 12 - len(note) * note_size * 0.55, h - 8 - note_size, w, h))
    metres = figures._nice_scale(frame.metres_per_px * w * 0.22)
    bar_px = metres / frame.metres_per_px if metres else 0
    placed.append((14, h - 86, 40 + bar_px, h - 14))

    edge_pills = []
    for key, n in (neighbours or {}).items():
        if key not in NEIGHBOUR_SPOTS or not isinstance(n, int) or isinstance(n, bool):
            continue
        fx, fy, dx, dy = NEIGHBOUR_SPOTS[key]
        svg, box = _pill(fx * w + dx, fy * h + dy, f'{NEIGHBOUR_ARROWS[key]} {n}', GRID_PT * PT + 2)
        placed.append(box)
        edge_pills.append(svg)

    grid_lines, grid_labels = _grid_svg(frame, grid, source_id, placed)
    parts.extend(grid_lines)

    for threat in geometry['threats']:
        for ring in threat['rings']:
            runs = _runs(frame, _ring(*threat['at'], ring['nm'] * NM_M), pad=10)
            dash = ' stroke-dasharray="16 10"' if ring['kind'] == 'detection' else ''
            for run in runs:
                parts.append(f'<polyline points="{_d(run)}" fill="none" stroke="#101317" stroke-width="6" stroke-opacity="0.45"/>'
                             f'<polyline points="{_d(run)}" fill="none" stroke="{RING_COLOURS[ring["kind"]]}" stroke-width="3.2"{dash}/>')

    for lz in geometry['lzs']:
        if lz['boundary']:
            pts = [frame.project(lat, lon) for lat, lon in lz['boundary']]
            if any(_on_page(frame, p, 40) for p in pts):
                parts.append(f'<polygon points="{_d(pts)}" fill="{LZ_COLOUR}" fill-opacity="0.18" stroke="#101317" stroke-width="7" '
                             f'stroke-opacity="0.5"/><polygon points="{_d(pts)}" fill="none" stroke="{LZ_COLOUR}" stroke-width="3.5"/>')

    for pl in geometry['phaseLines']:
        runs = _runs(frame, pl['line'])
        for run in runs:
            parts.append(f'<polyline points="{_d(run)}" fill="none" stroke="#ffffff" stroke-width="{3.2 * PT:.1f}" stroke-linejoin="round" '
                         f'stroke-linecap="round"/><polyline points="{_d(run)}" fill="none" stroke="{PL_COLOUR}" stroke-width="{1.2 * PT:.1f}" '
                         f'stroke-linejoin="round" stroke-linecap="round"/>')
        if pl['name'] and runs:
            words = f'PL {pl["name"]}'
            whole = [frame.project(lat, lon) for lat, lon in pl['line']]
            for end, before in ((whole[0], whole[1]), (whole[-1], whole[-2])):
                if not _on_page(frame, end, -30):
                    continue
                dx, dy = end[0] - before[0], end[1] - before[1]
                length = math.hypot(dx, dy) or 1
                size = POINT_PT * PT
                pw = len(words) * size * 0.6 + size * 0.9
                cx = end[0] + dx / length * (pw / 2 + 10)
                cy = end[1] + dy / length * (size + 6)
                svg, box = _pill(cx, cy, words, size)
                placed.append(box)
                labels.append(svg)

    for flot in geometry['flots']:
        runs = _runs(frame, flot['line'])
        scallop = 7 * PT
        for run in runs:
            parts.append(f'<polyline points="{_d(run)}" fill="none" stroke="#06121f" stroke-width="{2.4 * PT:.1f}" stroke-opacity="0.85" '
                         f'stroke-linejoin="round" stroke-linecap="round"/><polyline points="{_d(run)}" fill="none" stroke="{FLOT_COLOUR}" '
                         f'stroke-width="{1.1 * PT:.1f}" stroke-linejoin="round" stroke-linecap="round"/>')
            arcs = _scallops(run, scallop, flot['flipped'])
            if arcs:
                parts.append(f'<path d="{arcs}" fill="none" stroke="#06121f" stroke-width="{2.2 * PT:.1f}" stroke-opacity="0.7"/>'
                             f'<path d="{arcs}" fill="none" stroke="{FLOT_COLOUR}" stroke-width="{1.0 * PT:.1f}"/>')
        whole = [frame.project(lat, lon) for lat, lon in flot['line']]
        mid = whole[len(whole) // 2]
        if _on_page(frame, mid, -20):
            labels.append(_halo_label(mid[0] + 14, mid[1] - 14, 'FLOT', PLACE_PT * PT, colour=FLOT_COLOUR, weight=800))

    small = SMALL_PT * PT
    dots = []
    for p in geometry['localPoints']:
        at = frame.project(*p['at'])
        if not _on_page(frame, at):
            continue
        dots.append(f'<circle cx="{at[0]:.1f}" cy="{at[1]:.1f}" r="5" fill="{p["colour"]}" stroke="#101317" stroke-width="2"/>')
        if p['name']:
            box = _box(at[0] + 9, at[1] + small * 0.36, p['name'], small, 'start')
            if figures._fits(box, placed, w, h):
                placed.append(box)
                labels.append(_halo_label(at[0] + 9, at[1] + small * 0.36, p['name'], small, weight=600))
    parts.extend(dots)

    for route in geometry['routes']:
        for run in _runs(frame, route['line']):
            parts.append(f'<polyline points="{_d(run)}" fill="none" stroke="#101317" stroke-width="{ROUTE_W + 5:.1f}" stroke-opacity="0.6" '
                         f'stroke-linejoin="round" stroke-linecap="round"/><polyline points="{_d(run)}" fill="none" stroke="{route["colour"]}" '
                         f'stroke-width="{ROUTE_W:.1f}" stroke-linejoin="round" stroke-linecap="round"/>')
    size = POINT_PT * PT
    for route in geometry['routes']:
        for p in route['points']:
            at = frame.project(*p['at'])
            if not _on_page(frame, at, 10):
                continue
            parts.append(_route_marker(at[0], at[1], p['shape'], route['colour'], 9))
            if p['name']:
                box = _box(at[0] + 14, at[1] - 10, p['name'], size, 'start')
                placed.append(box)
                labels.append(_halo_label(at[0] + 14, at[1] - 10, p['name'], size))

    place = PLACE_PT * PT
    for lz in geometry['lzs']:
        at = frame.project(*lz['at'])
        if not _on_page(frame, at, 10):
            continue
        parts.append(f'<rect x="{at[0] - 11:.1f}" y="{at[1] - 11:.1f}" width="22" height="22" fill="#101317" stroke="{LZ_COLOUR}" stroke-width="5"/>')
        if lz['name']:
            placed.append(_box(at[0] + 16, at[1] + 22, lz['name'], place, 'start'))
            labels.append(_halo_label(at[0] + 16, at[1] + 22, lz['name'], place, colour=LZ_COLOUR, weight=800))
    for threat in geometry['threats']:
        at = frame.project(*threat['at'])
        if not _on_page(frame, at, 10):
            continue
        x, y = at
        parts.append(f'<polygon points="{x:.1f},{y - 14:.1f} {x + 14:.1f},{y:.1f} {x:.1f},{y + 14:.1f} {x - 14:.1f},{y:.1f}" '
                     f'fill="{threat["colour"]}" stroke="#ffffff" stroke-width="3"/>')
        words = threat['name'] or 'Threat'
        placed.append(_box(x + 18, y + 8, words, place, 'start'))
        labels.append(_halo_label(x + 18, y + 8, words, place, colour='#ffb3ad', weight=800))

    for entry in index:
        pts = [frame.project(lat, lon) for lat, lon in entry['corners']]
        parts.append(f'<polygon points="{_d(pts)}" fill="none" stroke="#ffffff" stroke-width="6" stroke-opacity="0.85"/>'
                     f'<polygon points="{_d(pts)}" fill="none" stroke="#0b0f14" stroke-width="2.6" stroke-dasharray="14 8"/>')
        cx = sum(p[0] for p in pts) / len(pts)
        cy = sum(p[1] for p in pts) / len(pts)
        svg, _ = _pill(cx, cy, str(entry['n']), PLACE_PT * PT + 6)
        labels.append(svg)

    labels.extend(grid_labels)
    labels.extend(edge_pills)

    # North (the page is north up), a scale bar and whose map it is.
    nx, ny = north
    labels.append(f'<g transform="translate({nx} {ny})"><polygon points="0,-36 15,12 0,3 -15,12" fill="#ffffff" stroke="#101317" '
                  f'stroke-width="3.2"/></g>'
                  f'<text x="{nx}" y="{ny + 46}" font-size="{GRID_PT * PT + 4:.1f}" text-anchor="middle" fill="#ffffff" stroke="#101317" '
                  f'stroke-width="5" paint-order="stroke" font-weight="800">N</text>')
    if metres:
        words = f'{metres / 1000:g} km' if metres >= 1000 else f'{metres:g} m'
        y = h - 34
        half = bar_px / 2
        labels.append(f'<rect x="24" y="{y}" width="{bar_px:.1f}" height="12" fill="#ffffff" stroke="#101317" stroke-width="2.4"/>'
                      f'<rect x="24" y="{y}" width="{half:.1f}" height="12" fill="#101317"/>'
                      f'<text x="24" y="{y - 10}" font-size="{GRID_PT * PT:.1f}" fill="#ffffff" stroke="#101317" stroke-width="5" '
                      f'paint-order="stroke" font-weight="700">0</text>'
                      f'<text x="{24 + bar_px:.1f}" y="{y - 10}" font-size="{GRID_PT * PT:.1f}" text-anchor="middle" fill="#ffffff" '
                      f'stroke="#101317" stroke-width="5" paint-order="stroke" font-weight="700">{escape(words)}</text>')
    labels.append(f'<text x="{w - 10}" y="{h - 9}" font-size="{note_size:.1f}" text-anchor="end" fill="#ffffff" stroke="#101317" '
                  f'stroke-width="4" paint-order="stroke">{escape(note)}</text>')
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" preserveAspectRatio="none" class="fig-overlay">'
            f'{"".join(parts)}{"".join(labels)}</svg>')


# -- A page drawn ------------------------------------------------------------------------------------------------------------

def draw_page(centre, scale, box_in, source_id, geometry, grid, index=(), neighbours=None):
    """A page's map: its base map as JPEG bytes and the plan over it as SVG, and the frame it was drawn in."""
    source = figures._strip_source(source_id, _ground_box(centre, scale, box_in))
    frame = MapFrame(centre, scale, box_in, source)
    mosaic, missing = figures.base_image(frame.mosaic, source_id)
    image = figures._turned(frame, mosaic, figures.GROUND)
    frame.note = getattr(frame.mosaic, 'note', None)
    drawn_on = frame.source.get('id', source_id)
    svg = map_svg(frame, geometry, grid, drawn_on, index, neighbours, figures._attribution(frame), missing)
    return {'jpeg': figures.jpeg(image), 'svg': svg, 'frame': frame}


def _scale_words(scale):
    return f'1:{int(round(scale)):,}'


def _per_cm(scale):
    metres = scale / 100
    return f'1 cm = {metres / 1000:g} km' if metres >= 1000 else f'1 cm = {metres:g} m'


def _grid_words(grid):
    spacing = grid['spacing']
    if spacing in (1000, 10000):
        return f'MGRS grid, lines every {spacing // 1000} km'
    if spacing == 100000:
        return 'MGRS grid, 100 km squares'
    return 'MGRS grid zones'


def build(body):
    """The mission as (index.html, header.html, footer.html, {file name: bytes}, paper): the overview, each page at the scale asked
    for, and the tables, on the paper asked for, landscape."""
    paper_id, scale, source_id = check(body)
    paper = PAPERS[paper_id]
    box = (paper['mapWidth'], paper['mapHeight'])
    geometry = _geometry(body)
    tables = _tables(body)
    overview = body['overview']
    overview_grid = _grid(overview.get('grid'))
    index = []
    for entry in _dicts(overview.get('index'), MAX_INDEX):
        corners = _places(entry.get('corners'), 8)
        if corners and len(corners) >= 3 and isinstance(entry.get('n'), int) and not isinstance(entry.get('n'), bool):
            index.append({'n': entry['n'], 'corners': corners})

    sheets = []
    for page in _dicts(body.get('pages'), paper['maxPages']):
        centre = _place(page.get('centre'))
        n = page.get('n')
        if not centre or not isinstance(n, int) or isinstance(n, bool) or not 1 <= n <= 999:
            continue
        neighbours = page.get('neighbours') if isinstance(page.get('neighbours'), dict) else {}
        neighbours = {k: v for k, v in neighbours.items() if k in NEIGHBOUR_SPOTS and isinstance(v, int) and not isinstance(v, bool)}
        cell = _places(page.get('cell'), 8)
        sheets.append({'n': n, 'centre': centre, 'grid': _grid(page.get('grid')), 'neighbours': neighbours,
                       'covers': [_text(c, 200) for c in (page.get('covers') or [])[:12] if isinstance(c, str)]
                       if isinstance(page.get('covers'), list) else [],
                       'cell': cell if cell and len(cell) >= 3 else None})
    if not sheets and not any(geometry.values()):
        raise BadMission('Nothing is planned to print.')

    jobs = [lambda: draw_page(_place(overview['centre']), overview['scale'], box, source_id, geometry, overview_grid, index)]
    jobs += [lambda s=s: draw_page(s['centre'], scale, box, source_id, geometry, s['grid'], neighbours=s['neighbours'])
             for s in sheets]
    with ThreadPoolExecutor(max_workers=DRAWERS) as pool:
        drawn = list(pool.map(lambda job: job(), jobs))

    files = {'overview.jpg': drawn[0]['jpeg']}
    over = drawn[0]['frame']
    locator_w = SIDE_IN
    locator_h = SIDE_IN * box[1] / box[0]
    shown_pages = []
    for sheet, made in zip(sheets, drawn[1:]):
        name = f'page-{sheet["n"]}.jpg'
        files[name] = made['jpeg']
        spot = None
        if sheet['cell']:
            pts = [over.project(lat, lon) for lat, lon in sheet['cell']]
            spot = ' '.join(f'{x:.1f},{y:.1f}' for x, y in pts)
        near = sheet['neighbours']
        rows = [[{'n': sheet['n'] if k == 'here' else near.get(k), 'here': k == 'here'} for k in row]
                for row in (('nw', 'n', 'ne'), ('w', 'here', 'e'), ('sw', 's', 'se'))]
        shown_pages.append({'n': sheet['n'], 'file': name, 'svg': Markup(made['svg']), 'covers': sheet['covers'],
                            'squares': ', '.join(sheet['grid']['squares']), 'grid_words': _grid_words(sheet['grid']),
                            'locator': Markup(spot) if spot else None, 'adjoining': rows})

    name = _text(body.get('name'), 100).strip()
    html = _env.get_template('mission.html').render(
        title=f'{name or "Mission"} · mission map', name=name or 'MISSION', paper=paper, side_in=SIDE_IN, gap_in=GAP_IN,
        locator_w=locator_w, locator_h=round(locator_h, 3), view_w=over.width, view_h=over.height,
        overview={'svg': Markup(drawn[0]['svg']), 'scale': _scale_words(overview['scale']), 'per_cm': _per_cm(overview['scale']),
                  'grid_words': _grid_words(overview_grid), 'squares': ', '.join(overview_grid['squares'])},
        index=[{'n': s['n'], 'covers': s['covers']} for s in sheets],
        pages=shown_pages, scale=_scale_words(scale), per_cm=_per_cm(scale), source_words=SOURCE_WORDS.get(source_id, ''),
        tables=tables, nav_columns=NAV_COLUMNS, threat_columns=THREAT_COLUMNS, lz_columns=LZ_COLUMNS,
        has_threats=bool(geometry['threats']), has_lzs=bool(geometry['lzs']),
        has_lines=bool(geometry['flots'] or geometry['phaseLines']), has_local=bool(geometry['localPoints']),
    )
    bar = {'halves': 1, 'outer': 0.5, 'inner': 0.5}
    header = _env.get_template('strips_header.html').render(mission_name=name or 'MISSION', **bar)
    footer = _env.get_template('strips_footer.html').render(**bar)
    return html, header, footer, files, (str(paper['width']), str(paper['height']))
