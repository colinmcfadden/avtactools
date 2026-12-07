"""Strip charts printed on their own (``POST /api/strips/pdf``, the web's Export menu): the person's own map layers over the base
map, the legs' doghouses and the tick marks on a strip, the pages, and the route, with the tiles, the layers' files and Gotenberg
stood in for. The strip is the web's own, from contracts/fixtures/brief/compile.json."""

import copy
import io
import json
import math
import re
import sys
from pathlib import Path
from unittest import mock

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import pytest  # noqa: E402
from PIL import Image  # noqa: E402

from auth_harness import NativeAuthCase  # noqa: E402
from brief import figures, gotenberg, pages  # noqa: E402
from models import User, db  # noqa: E402
from routes import strip_routes  # noqa: E402
from routes.strip_routes import strip_bp  # noqa: E402

FIXTURE = json.loads((BACKEND_DIR.parent / 'contracts' / 'fixtures' / 'brief' / 'compile.json').read_text(encoding='utf-8'))
LAYOUTS = json.loads((BACKEND_DIR.parent / 'contracts' / 'fixtures' / 'brief' / 'strip-layouts.json').read_text(encoding='utf-8'))
MODEL = FIXTURE['cases'][0]['expected']          # OP DK, air movement brief
STRIP = MODEL['strips'][0]                       # ALDERAAN 1/6: 3MILE up the first leg, 031°
GREEN = (60, 90, 60)
LAYER = 'a' * 64
OTHER = 'b' * 64


def _strip(**changes):
    strip = copy.deepcopy(STRIP)
    strip.update(changes)
    return strip


def _sized(paper, per_page, **changes):
    """The fixture's strip cut to a layout's size, as the web cuts it."""
    width, length, _landscape, _most = pages.STRIP_LAYOUTS[paper][per_page]
    return _strip(width=width / 100 * STRIP['scale'], length=length / 100 * STRIP['scale'], **changes)


def _base(*_args, **_kwargs):
    return Image.new('RGB', (256, 256), GREEN)


def _png(colour, size=256):
    out = io.BytesIO()
    Image.new('RGBA', (size, size), colour).save(out, format='PNG')
    return out.getvalue()


@pytest.fixture(autouse=True)
def _base_map():
    with mock.patch.object(figures, '_fetch_tile', side_effect=_base):
        yield


def _pixels(made):
    return Image.open(io.BytesIO(made['jpeg'])).convert('RGB')


def _layer(described=(8, 16, 256), tile=None):
    """The layers' files stood in for: ``described`` what the file holds, ``tile`` what each tile is."""
    tiles = mock.patch.object(figures.maplayer_serve, 'tile', side_effect=tile or (lambda *_a: _png((220, 20, 20, 255))))
    about = mock.patch.object(figures.maplayer_serve, 'describe',
                              side_effect=described if callable(described) else (lambda _d: described))
    return tiles, about


# -- Map layers ---------------------------------------------------------------------------------------------------------

def test_a_map_layer_is_drawn_over_the_base_map_at_its_opacity_and_named():
    tiles, about = _layer()
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 50, 'name': '1:50K SHEET'}])
    r, g, _b = _pixels(made).getpixel((made['width'] // 2, made['height'] // 2))
    # Half the layer's red over the green base.
    assert 130 <= r <= 150 and 45 <= g <= 65
    assert '1:50K SHEET over USGS The National Map' in made['svg']


def test_a_map_layer_at_full_opacity_hides_the_base_map():
    tiles, about = _layer()
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 100, 'name': 'SHEET'}])
    r, g, _b = _pixels(made).getpixel((made['width'] // 2, made['height'] // 2))
    assert r > 200 and g < 40


def test_where_a_layer_has_no_tiles_the_base_map_shows_and_it_is_not_named():
    tiles, about = _layer(tile=lambda *_a: None)
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 100, 'name': 'SHEET'}])
    r, g, _b = _pixels(made).getpixel((made['width'] // 2, made['height'] // 2))
    assert abs(r - GREEN[0]) < 8 and abs(g - GREEN[1]) < 8
    assert 'SHEET' not in made['svg']


def test_a_transparent_layer_leaves_the_base_map():
    tiles, about = _layer(tile=lambda *_a: _png((220, 20, 20, 0)))
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 100, 'name': 'SHEET'}])
    assert 'SHEET' not in made['svg']


def test_a_layer_whose_file_is_not_here_is_left_out():
    def gone(_digest):
        raise LookupError(_digest)
    tiles, about = _layer(described=gone)
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 100, 'name': 'SHEET'}])
    assert made is not None and 'SHEET' not in made['svg']


def test_a_layer_is_read_at_the_strips_detail_or_its_own_finest():
    """At 1:100,000 a strip wants level 13 or so at 256 px; a layer whose finest is 11 is read at 11 and enlarged, one finer than
    the strip at the strip's own level."""
    asked = []

    def tile(digest, z, x, y):
        asked.append(z)
        return _png((220, 20, 20, 255))
    natural = figures.StripFrame(STRIP, {'tile_px': 256, 'max_zoom': 22, 'native_zoom': 22, 'attribution': ''}).zoom
    for finest, expected in ((natural - 2, natural - 2), (natural + 3, natural)):
        asked.clear()
        tiles, about = _layer(described=(5, finest, 256), tile=tile)
        with tiles, about:
            figures.layer_image(STRIP, LAYER, 100)
        assert set(asked) == {expected}


def test_a_layer_coarser_than_its_own_coarsest_level_is_read_at_that_level_or_left_out():
    asked = []

    def tile(digest, z, x, y):
        asked.append(z)
        return _png((220, 20, 20, 255))
    natural = figures.StripFrame(STRIP, {'tile_px': 256, 'max_zoom': 22, 'native_zoom': 22, 'attribution': ''}).zoom
    tiles, about = _layer(described=(natural + 1, natural + 4, 256), tile=tile)
    with tiles, about:
        assert figures.layer_image(STRIP, LAYER, 100) is not None
    assert set(asked) == {natural + 1}
    # Far too fine for the strip: more tiles than a strip may take, so it is not drawn rather than the server held for it.
    asked.clear()
    tiles, about = _layer(described=(natural + 6, natural + 8, 256), tile=tile)
    with tiles, about:
        assert figures.layer_image(STRIP, LAYER, 100) is None
    assert asked == []


def test_layers_are_laid_bottom_first():
    def tile(digest, *_a):
        return _png((220, 20, 20, 255) if digest == LAYER else (20, 20, 220, 255))
    tiles, about = _layer(tile=tile)
    with tiles, about:
        made = figures.draw_strip(STRIP, 'topo', [{'sha256': LAYER, 'opacity': 100, 'name': 'RED'},
                                                  {'sha256': OTHER, 'opacity': 100, 'name': 'BLUE'}])
    r, _g, b = _pixels(made).getpixel((made['width'] // 2, made['height'] // 2))
    assert b > 200 and r < 40
    assert 'RED, BLUE over' in made['svg']


# -- Doghouses and ticks ------------------------------------------------------------------------------------------------

def _at_px(frame, x, y):
    """The place at a strip pixel, by Newton's method on the frame's projection (it has no inverse)."""
    lat, lon = STRIP['centre']
    for _ in range(20):
        px, py = frame.project(lat, lon)
        ax, ay = frame.project(lat + 1e-5, lon)
        bx, by = frame.project(lat, lon + 1e-5)
        det = (ax - px) * (by - py) - (bx - px) * (ay - py)
        dx, dy = x - px, y - py
        if abs(dx) < 0.01 and abs(dy) < 0.01:
            break
        lat += 1e-5 * ((by - py) * dx - (bx - px) * dy) / det
        lon += 1e-5 * (-(ay - py) * dx + (ax - px) * dy) / det
    return lat, lon


BOX = {'id': 'CP3', 'heading': '031', 'minutes': '07', 'seconds': '19', 'distance': '30.2', 'airspeed': '120'}


def _translate(svg):
    return [(float(x), float(y)) for x, y in re.findall(r'<g transform="translate\(([\d.-]+) ([\d.-]+)\) rotate\([\d.-]+\) scale', svg)]


def _houses(svg):
    """Each doghouse drawn: its middle and its turn."""
    return [(float(x), float(y), float(a)) for x, y, a in
            re.findall(r'<g transform="translate\(([\d.-]+) ([\d.-]+)\) rotate\(([\d.-]+)\) scale', svg)]


def _covers(house, p, q, pad=0.0):
    """Whether a doghouse drawn at ``house`` covers any of the segment p–q (within ``pad`` px)."""
    cx, cy, angle = house
    a = math.radians(angle)

    def own(x, y):
        dx, dy = x - cx, y - cy
        return dx * math.cos(a) + dy * math.sin(a), -dx * math.sin(a) + dy * math.cos(a)
    half_w, half_h = (h * figures.DOGHOUSE_K for h in figures.DOGHOUSE_HALF)
    return figures._reaches(own(*p), own(*q), half_w + pad, half_h + pad)


def _bare(base=None, **changes):
    """A strip (the fixture's, unless ``base``) with nothing of the plan on it but what a test puts there."""
    strip = copy.deepcopy(base or STRIP)
    strip.update({'path': [], 'stops': [], 'points': [], 'threats': [], **changes})
    return strip


def test_a_doghouse_stands_on_the_right_of_the_way_flown_turned_to_its_leg():
    frame = figures.StripFrame(STRIP, 'topo')
    lat, lon = _at_px(frame, frame.width / 2 - 60, frame.height / 2)
    strip = _bare(doghouses=[{'lat': lat, 'lon': lon, 'course': STRIP['course'] + 10, 'box': BOX}])
    svg = figures.strip_overlay_svg(frame, strip, 'topo')
    (x, y), = _translate(svg)
    assert x > frame.width / 2 - 60 + 40 and abs(y - frame.height / 2) < 20
    assert re.search(r'rotate\(10\.00\)', svg)
    for words in ('CP3', '031°', '07+19', '30.2 km', '120 kts'):
        assert words in svg


def test_a_doghouse_that_would_run_off_the_right_edge_stands_on_the_left():
    frame = figures.StripFrame(STRIP, 'topo')
    lat, lon = _at_px(frame, frame.width - 40, frame.height / 2)
    svg = figures.strip_overlay_svg(frame, _bare(doghouses=[{'lat': lat, 'lon': lon, 'course': STRIP['course'], 'box': BOX}]), 'topo')
    (x, _y), = _translate(svg)
    assert x < frame.width - 40


def test_a_doghouse_never_covers_the_route_it_stands_beside():
    # A strip as the export cuts it, two kneeboard cards a page, its route up the middle with a dog-leg in it.
    strip = _sized('letter', 2)
    frame = figures.StripFrame(strip, 'topo')
    w, h = frame.width, frame.height
    # Up the middle, a short leg turning hard right, then up again near the top end: the old place for the first leg's
    # doghouse, beside it on its right, was over the turn, and the last one's over the line where it came back.
    route = [(w / 2 - 60, h - 10), (w / 2 - 60, h * 0.5), (w / 2 + 100, h * 0.5), (w / 2 + 100, h * 0.12),
             (w / 2 - 80, h * 0.12), (w / 2 - 80, 10)]
    path = [list(_at_px(frame, x, y)) for x, y in route]
    houses = [{'lat': lat, 'lon': lon, 'course': strip['course'] + turn, 'box': BOX}
              for (lat, lon), turn in ((_at_px(frame, w / 2 - 60, h * 0.55), 0), (_at_px(frame, w / 2 + 20, h * 0.5), 90),
                                       (_at_px(frame, w / 2 + 100, h * 0.3), 0), (_at_px(frame, w / 2 - 80, h * 0.06), 0))]
    svg = figures.strip_overlay_svg(frame, _bare(strip, path=path, doghouses=houses), 'topo')
    drawn = _houses(svg)
    assert len(drawn) == 4
    for house in drawn:
        assert not any(_covers(house, p, q, pad=4.5) for p, q in zip(route, route[1:]))
    # Nor one another.
    for i, one in enumerate(drawn):
        for other in drawn[i + 1:]:
            assert math.hypot(one[0] - other[0], one[1] - other[1]) > 2 * figures.DOGHOUSE_HALF[0] * figures.DOGHOUSE_K


def test_a_doghouse_keeps_off_the_ticks_bars_and_times():
    # The line near the strip's right edge, so its doghouse stands on its left, where the ticks' times are: it goes
    # between them, never over one.
    strip = _sized('letter', 2)
    frame = figures.StripFrame(strip, 'topo')
    w, h = frame.width, frame.height
    route = [(w - 60, h - 10), (w - 60, 10)]
    path = [list(_at_px(frame, x, y)) for x, y in route]
    ticks = [{'lat': lat, 'lon': lon, 'bearing': strip['course'], 'label': f'14:3{i}:00'}
             for i, (lat, lon) in enumerate(_at_px(frame, w - 60, h * f) for f in (0.25, 0.5, 0.75))]
    lat, lon = _at_px(frame, w - 60, h / 2)
    houses = [{'lat': lat, 'lon': lon, 'course': strip['course'], 'box': BOX}]
    svg = figures.strip_overlay_svg(frame, _bare(strip, path=path, ticks=ticks, doghouses=houses), 'topo')
    (house,) = _houses(svg)
    assert house[0] < w - 60
    bars = [tuple(float(v) for v in m) for m in
            re.findall(r'<line x1="([\d.]+)" y1="([\d.]+)" x2="([\d.]+)" y2="([\d.]+)" stroke="#0b0f14"', svg)]
    assert len(bars) == 3
    for x1, y1, x2, y2 in bars:
        assert not _covers(house, (x1, y1), (x2, y2), pad=2)
    pills = [(float(x), float(y), float(bw), float(bh)) for x, y, bw, bh in
             re.findall(r'<rect x="([\d.]+)" y="([\d.]+)" width="([\d.]+)" height="([\d.]+)" rx="3"', svg)]
    assert len(pills) == 3
    for x, y, bw, bh in pills:
        corners = [(x, y), (x + bw, y), (x + bw, y + bh), (x, y + bh), (x, y)]
        assert not any(_covers(house, p, q) for p, q in zip(corners, corners[1:]))


def test_a_doghouse_with_no_clear_place_covers_a_name_before_the_route():
    # Checkpoints all the way up the line, their names on either side: nowhere is clear, so the doghouse covers a name,
    # never the line or a checkpoint.
    frame = figures.StripFrame(STRIP, 'topo')
    w, h = frame.width, frame.height
    route = [(w / 2, h - 10), (w / 2, 10)]
    path = [list(_at_px(frame, x, y)) for x, y in route]
    dots = [(w / 2 + (0.01 if i % 2 else -0.01), h * i / 20) for i in range(1, 20)]
    points = [{'lat': lat, 'lon': lon, 'name': 'CHECKPOINT'} for lat, lon in (_at_px(frame, x, y) for x, y in dots)]
    lat, lon = _at_px(frame, w / 2, h / 2)
    svg = figures.strip_overlay_svg(frame, _bare(path=path, points=points, doghouses=[{'lat': lat, 'lon': lon,
                                                                                          'course': STRIP['course'], 'box': BOX}]), 'topo')
    (house,) = _houses(svg)
    assert not _covers(house, *route, pad=4.5)
    assert not any(_covers(house, dot, dot, pad=7) for dot in dots)
    size = figures.POINT_PT * figures.PT
    names = [figures._label_box(x + (12 if x < w / 2 else -12), y + 7, 'CHECKPOINT', size, 'start' if x < w / 2 else 'end')
             for x, y in dots]
    assert any(_covers(house, (x0, y0), (x1, y1)) or _covers(house, (x1, y0), (x0, y1)) for x0, y0, x1, y1 in names)


def test_a_doghouse_off_the_strip_or_without_a_course_is_not_drawn_and_its_words_are_escaped():
    frame = figures.StripFrame(STRIP, 'topo')
    lat, lon = _at_px(frame, frame.width / 2, frame.height / 2)
    far = {'lat': lat + 1, 'lon': lon, 'course': 0, 'box': BOX}
    no_course = {'lat': lat, 'lon': lon, 'course': 'north', 'box': BOX}
    named = {'lat': lat, 'lon': lon, 'course': STRIP['course'], 'box': {**BOX, 'id': '<b>'}}
    svg = figures.strip_overlay_svg(frame, _strip(doghouses=[far, no_course, named]), 'topo')
    assert len(_translate(svg)) == 1
    assert '<b>' not in svg and '&lt;b&gt;' in svg


def test_a_tick_is_a_bar_across_the_line_with_its_time_off_its_left_end():
    frame = figures.StripFrame(STRIP, 'topo')
    lat, lon = _at_px(frame, frame.width / 2, frame.height / 2)
    svg = figures.strip_overlay_svg(frame, _strip(ticks=[{'lat': lat, 'lon': lon, 'bearing': STRIP['course'], 'label': '14:32:30'}]), 'topo')
    bar = re.search(r'<line x1="([\d.]+)" y1="([\d.]+)" x2="([\d.]+)" y2="([\d.]+)" stroke="#0b0f14"', svg)
    x1, y1, x2, y2 = (float(v) for v in bar.groups())
    # Across the line: level on a course-up strip, either side of the point.
    assert abs(y1 - y2) < 0.5 and x1 < frame.width / 2 < x2
    pill = re.search(r'<rect x="([\d.]+)" y="[\d.]+" width="([\d.]+)"[^>]*rx="3"', svg)
    assert float(pill.group(1)) + float(pill.group(2)) < x1
    assert '14:32:30' in svg


def test_a_ticks_time_that_would_cover_another_is_left_out_its_bar_kept():
    frame = figures.StripFrame(STRIP, 'topo')
    lat, lon = _at_px(frame, frame.width / 2, frame.height / 2)
    lat2, lon2 = _at_px(frame, frame.width / 2, frame.height / 2 - 4)
    ticks = [{'lat': lat, 'lon': lon, 'bearing': STRIP['course'], 'label': '+05:30'},
             {'lat': lat2, 'lon': lon2, 'bearing': STRIP['course'], 'label': '+06:00'}]
    svg = figures.strip_overlay_svg(frame, _strip(ticks=ticks), 'topo')
    assert svg.count('stroke="#0b0f14" stroke-width="4"') == 2
    assert '+05:30' in svg and '+06:00' not in svg


def test_a_strip_whose_doghouses_or_ticks_are_not_lists_is_not_drawn():
    assert figures.valid_strip(_strip(doghouses=[{'lat': 1}], ticks=[]))
    assert not figures.valid_strip(_strip(doghouses={'lat': 1}))
    assert not figures.valid_strip(_strip(ticks=['x']))
    assert not figures.valid_strip(_strip(ticks=[{}] * (figures.STRIP_MAX_ITEMS + 1)))


# -- The pages ------------------------------------------------------------------------------------------------------------

def test_a_routes_strips_are_three_to_a_page_and_the_next_route_starts_a_page():
    other = _strip(ref='route:x/2', name='ROUTE 2', part=1, parts=1)
    body = {'name': 'OP <DK>', 'map': 'nonsense', 'strips': [_strip(part=i, parts=4) for i in range(1, 5)] + [other]}
    with mock.patch.object(figures, 'draw_strip', wraps=figures.draw_strip) as drawn:
        html, header, _footer, files, paper = pages.build_strips(body)
    assert html.count('<section class="page">') == 3
    assert [len(re.findall(r'<figure class="strip">', p)) for p in html.split('<section class="page">')[1:]] == [3, 1, 1]
    assert 'ROUTE 2' in html and len(files) == 5
    assert all(call.args[1] == 'topo' for call in drawn.call_args_list)
    assert 'OP &lt;DK&gt;' in header
    assert paper == ('8.5', '11')


def test_strips_that_cannot_be_printed_are_refused():
    for body in (None, {}, {'strips': []}, {'strips': 'x'}, {'strips': [_strip(width=1)]},
                 {'strips': [_strip()] * 61}, {'perPage': 1, 'strips': [_sized('letter', 1)] * 21}):
        with pytest.raises(pages.BadModel):
            pages.build_strips(body)


def test_the_layouts_are_the_webs():
    """The server lays the pages out by the table the web cuts the strips to (contracts/fixtures/brief/strip-layouts.json)."""
    ours = {paper: {str(n): {'width': w, 'length': l, 'landscape': landscape, 'max': most}
                    for n, (w, l, landscape, most) in layouts.items()}
            for paper, layouts in pages.STRIP_LAYOUTS.items()}
    assert ours == LAYOUTS['layouts']


def test_a_strip_is_drawn_at_the_size_it_was_cut_to_and_only_where_that_size_is_asked():
    card = _sized('letter', 2)
    assert not figures.valid_strip(card)                       # the brief takes its own strip only
    assert figures.valid_strip(card, ((12.0, 16.0),))
    assert figures.draw_strip(card, 'topo') is None
    made = figures.draw_strip(card, 'topo', sizes=((12.0, 16.0),))
    assert (made['width'], made['height']) == (round(12 * figures.STRIP_PX_PER_CM), round(16 * figures.STRIP_PX_PER_CM))
    assert _pixels(made).size == (made['width'], made['height'])
    frame = figures.StripFrame(card, 'topo')
    assert frame.metres_per_px == pytest.approx(STRIP['scale'] * 2.54 / 100 / 200, rel=1e-3)   # 200 px to the inch, to the pixel


def test_one_a_page_fills_a_portrait_page():
    body = {'paper': 'a4', 'perPage': 1, 'strips': [_sized('a4', 1, part=i, parts=3) for i in (1, 2, 3)]}
    html, header, footer, files, paper = pages.build_strips(body)
    assert paper == ('8.27', '11.69') and 'size: A4;' in html
    assert [len(re.findall(r'<figure class="strip">', p)) for p in html.split('<section class="page">')[1:]] == [1, 1, 1]
    assert 'width: 18.0cm; height: 24.0cm' in html
    # No name sent: the header is blank (the owner, 2026-12-07: the operation's name, and nothing else, at its top left).
    assert 'STRIP CHARTS' not in header and 'Not an official form' in footer


def test_two_a_page_are_cards_on_a_landscape_page_each_with_the_operations_name_over_it():
    body = {'paper': 'letter', 'perPage': 2, 'name': 'OP DK', 'strips': [_sized('letter', 2, part=i, parts=3) for i in (1, 2, 3)]}
    html, header, footer, files, paper = pages.build_strips(body)
    assert paper == ('11', '8.5') and 'size: letter landscape;' in html
    assert [len(re.findall(r'<figure class="strip">', p)) for p in html.split('<section class="page">')[1:]] == [2, 1]
    assert 'width: 12.0cm; height: 16.0cm' in html
    # Each card's own header and footer, its edges the card's: 0.5 in outside, and inside what is left of the half.
    assert header.count('OP DK') == 2 and footer.count('Not an official form') == 2
    inner = 11 / 2 - 0.5 - 12 / 2.54
    assert f'padding: 0 {inner:.3f}in 0 0.5in' in header and f'padding: 0 0.5in 0 {inner:.3f}in' in header


def test_the_pages_carry_no_heading_or_marking_only_the_operations_name_and_each_strips_line():
    """The owner, 2026-12-07: no format's name, time, route heading or classification marking; the operation's name at the top
    left of each page (or card), and each strip's own line (course, scale, part, route) over it."""
    for per_page in (1, 2, 3):
        body = {'paper': 'letter', 'perPage': per_page, 'name': 'OP OKTOBERFEST',
                'strips': [_sized('letter', per_page, part=i, parts=2) for i in (1, 2)]}
        html, header, footer, _files, _paper = pages.build_strips(body)
        for words in ('UNCLASSIFIED', 'Strip charts ·', 'STRIP CHARTS', 'direction of flight', '<h2>', 'kicker'):
            assert words not in html and words not in header and words not in footer, (per_page, words)
        assert 'OP OKTOBERFEST' in header
        assert html.count('<figcaption>') == 2 and '1/2' in html and '2/2' in html


def test_strips_drawn_at_once_keep_their_order():
    """Strips are drawn a few at a time (the tiles are most of the wait); the pages hold them in the order they were sent."""
    strips = [_sized('letter', 2, part=i, parts=7, name=f'ROUTE {i}', ref='route:x/1') for i in range(1, 8)]
    with mock.patch.object(figures, 'draw_strip', wraps=figures.draw_strip) as drawn:
        html, *_rest = pages.build_strips({'perPage': 2, 'strips': strips})
    assert drawn.call_count == 7
    assert re.findall(r'(\d)/7</b>', html) == [str(i) for i in range(1, 8)]


def test_a_strip_not_cut_to_the_page_asked_is_left_out_and_three_is_the_brief_strip():
    with pytest.raises(pages.BadModel):
        pages.build_strips({'perPage': 2, 'strips': [_strip()]})
    for per_page in (None, 0, 4, True, '2'):
        html, *_rest, paper = pages.build_strips({'perPage': per_page, 'strips': [_strip()]})
        assert paper == ('8.5', '11') and 'width: 5.5cm; height: 21.5cm' in html


def test_a4_and_the_sectional_when_asked():
    with mock.patch.object(figures, 'draw_strip', wraps=figures.draw_strip) as drawn:
        html, *_rest, paper = pages.build_strips({'strips': [_strip()], 'paper': 'a4', 'map': 'sectional'})
    assert paper == ('8.27', '11.69') and 'size: A4' in html
    assert drawn.call_args.args[1] == 'sectional'


# -- The route --------------------------------------------------------------------------------------------------------------

class FakeAnswer:
    def __init__(self, status=200, content=b'%PDF-1.7\n%fake\n'):
        self.status_code = status
        self.content = content


class StripPdfRouteTests(NativeAuthCase):
    extra_blueprints = (strip_bp,)

    def setUp(self):
        super().setUp()
        self.make_account()
        session = self.login()
        self.head = {'Authorization': f'Bearer {session["access_token"]}'}
        env = mock.patch.dict('os.environ', {'GOTENBERG_URL': 'http://gotenberg.internal:3000'})
        env.start()
        self.addCleanup(env.stop)
        tiles = mock.patch.object(figures, '_fetch_tile', side_effect=_base)
        tiles.start()
        self.addCleanup(tiles.stop)

    def post(self, body):
        return self.client.post('/api/strips/pdf', headers=self.head, json=body)

    def test_the_pdf_comes_back(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()) as sent:
            response = self.post({'name': 'OP DK', 'strips': [_strip()]})
        self.assertEqual(response.status_code, 200, response.get_data(as_text=True))
        self.assertEqual(response.mimetype, 'application/pdf')
        self.assertEqual(response.headers['Cache-Control'], 'no-store')
        self.assertIn('OP DK strips.pdf', response.headers['Content-Disposition'])
        names = [part[1][0] for part in sent.call_args.kwargs['files']]
        self.assertEqual(names, ['index.html', 'header.html', 'footer.html', 'strip-1.jpg'])

    def test_only_the_layers_the_person_may_see_are_drawn(self):
        layers = [{'sha256': LAYER, 'opacity': 60, 'name': 'MINE'}, {'sha256': OTHER, 'opacity': 100, 'name': 'NOT MINE'},
                  {'sha256': 'nope', 'name': 'BAD'}, 'junk']
        with mock.patch.object(strip_routes.layer_access, 'files_seen_by', return_value={LAYER}) as seen, \
                mock.patch.object(figures, 'draw_strip', wraps=figures.draw_strip) as drawn, \
                mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()):
            response = self.post({'strips': [_strip()], 'layers': layers})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(sorted(seen.call_args.args[1]), [LAYER, OTHER])
        self.assertEqual(drawn.call_args.args[2], [{'sha256': LAYER, 'opacity': 60, 'name': 'MINE'}])

    def test_a_layer_of_someone_elses_is_never_drawn(self):
        # No such layer in this person's Library or packs (and Map layers not launched for them).
        with mock.patch.object(figures, 'draw_strip', wraps=figures.draw_strip) as drawn, \
                mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()):
            self.post({'strips': [_strip()], 'layers': [{'sha256': LAYER, 'opacity': 100, 'name': 'X'}]})
        self.assertEqual(drawn.call_args.args[2], [])

    def test_without_gotenberg_the_pdf_is_unavailable(self):
        with mock.patch.dict('os.environ', {'GOTENBERG_URL': ''}):
            response = self.post({'strips': [_strip()]})
        self.assertEqual((response.status_code, response.get_json()['code']), (503, 'pdf_unavailable'))

    def test_gotenberg_failing_is_said_as_such(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer(500, b'oops')):
            response = self.post({'strips': [_strip()]})
        self.assertEqual((response.status_code, response.get_json()['code']), (502, 'pdf_failed'))

    def test_a_body_with_no_strips_is_refused(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()) as sent:
            response = self.post({'strips': []})
        self.assertEqual((response.status_code, response.get_json()['code']), (400, 'invalid_strips'))
        sent.assert_not_called()

    def test_without_exports_there_is_no_pdf(self):
        with self.app.app_context():
            user = User.query.filter_by(email='pilot@example.com').one()
            user.features = {'exports': False}
            db.session.commit()
        response = self.post({'strips': [_strip()]})
        self.assertEqual((response.status_code, response.get_json()['code']), (403, 'feature_disabled'))

    def test_too_much_is_refused_before_anything_is_drawn(self):
        big = {'strips': [_strip()], 'padding': 'x' * (5 * 1024 * 1024)}
        response = self.client.post('/api/strips/pdf', headers={**self.head, 'Content-Type': 'application/json'}, data=json.dumps(big))
        self.assertEqual(response.status_code, 413)
