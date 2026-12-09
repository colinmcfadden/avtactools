"""The mission PDF (``POST /api/mission/pdf``, the web's Export menu): a page true to its scale, the plan and the grid drawn over it, the
pages and tables laid out, and the route, with the tiles and Gotenberg stood in for. The request is the web's own, from
contracts/fixtures/brief/mission-body.json, and the papers are held with the web's by contracts/fixtures/brief/mission-layouts.json."""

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
from brief import figures, gotenberg, mission  # noqa: E402
from models import User, db  # noqa: E402
from routes.mission_pdf_routes import mission_pdf_bp  # noqa: E402

FIXTURES = BACKEND_DIR.parent / 'contracts' / 'fixtures' / 'brief'
LAYOUTS = json.loads((FIXTURES / 'mission-layouts.json').read_text(encoding='utf-8'))
BODY = json.loads((FIXTURES / 'mission-body.json').read_text(encoding='utf-8'))
GREEN = (60, 90, 60)


def _base(*_args, **_kwargs):
    return Image.new('RGB', (256, 256), GREEN)


@pytest.fixture(autouse=True)
def _base_map():
    with mock.patch.object(figures, '_fetch_tile', side_effect=_base):
        yield


def _body(**changes):
    body = copy.deepcopy(BODY)
    body.update(changes)
    return body


def _metres(lat1, lon1, lat2, lon2):
    """Great-circle metres on the planner's sphere, near enough over a few kilometres."""
    p1, p2 = math.radians(lat1), math.radians(lat2)
    a = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2
    return 2 * 6371008.8 * math.asin(math.sqrt(a))


LETTER = (mission.PAPERS['letter']['mapWidth'], mission.PAPERS['letter']['mapHeight'])


# -- The papers -------------------------------------------------------------------------------------------------------------

def test_the_papers_are_the_webs():
    """Each page is drawn to the box the web laid the pages out by (contracts/fixtures/brief/mission-layouts.json)."""
    assert mission.PAPERS == LAYOUTS['papers']
    assert list(mission.SCALES) == LAYOUTS['scales']


def test_a_page_fits_its_paper_with_the_column_beside_it():
    for paper in mission.PAPERS.values():
        assert paper['mapWidth'] + mission.GAP_IN + mission.SIDE_IN <= paper['width'] - 1.0 + 1e-9
        assert paper['mapHeight'] <= paper['height'] - 1.24 - 0.1


# -- A page true to its scale -------------------------------------------------------------------------------------------------

@pytest.mark.parametrize('scale', [50000, 100000, 250000])
def test_a_page_is_true_to_its_scale_at_its_middle(scale):
    centre = (34.66, -84.6)
    frame = mission.MapFrame(centre, scale, LETTER, 'topo')
    assert (frame.width, frame.height) == (round(LETTER[0] * mission.PPI), round(LETTER[1] * mission.PPI))
    # A kilometre north and east of the middle, measured on the ground and on the paper.
    for d_lat, d_lon in ((0.009, 0), (0, 0.011)):
        x0, y0 = frame.project(*centre)
        x1, y1 = frame.project(centre[0] + d_lat, centre[1] + d_lon)
        printed_m = math.hypot(x1 - x0, y1 - y0) / mission.PPI * 0.0254
        ground = _metres(centre[0], centre[1], centre[0] + d_lat, centre[1] + d_lon)
        assert abs(printed_m * scale / ground - 1) < 0.005
    assert frame.project(*centre) == pytest.approx((frame.width / 2, frame.height / 2))


def test_a_pages_base_map_is_fetched_at_the_zoom_nearest_its_detail():
    """1:50,000 at 200 px to the inch is 6.35 m a pixel: in north Georgia USGS's level 14 (7.9 m) is nearest, not 15 (4.0 m)."""
    assert mission.MapFrame((34.66, -84.6), 50000, LETTER, 'topo').zoom == 14
    assert mission.MapFrame((34.66, -84.6), 100000, LETTER, 'topo').zoom == 13
    assert mission.MapFrame((34.66, -84.6), 50000, LETTER, 'satellite').zoom == 14
    # The sectional has nothing finer than 12, and is enlarged.
    assert mission.MapFrame((34.66, -84.6), 50000, LETTER, 'sectional').zoom == 12


def test_a_page_is_drawn_at_its_size_on_the_base_map():
    geometry = mission._geometry(BODY)
    page = BODY['pages'][0]
    made = mission.draw_page(page['centre'], 50000, LETTER, 'topo', geometry, mission._grid(page['grid']))
    image = Image.open(io.BytesIO(made['jpeg'])).convert('RGB')
    assert image.size == (made['frame'].width, made['frame'].height)
    r, g, b = image.getpixel((image.width // 2, image.height // 2))
    assert abs(r - GREEN[0]) < 12 and abs(g - GREEN[1]) < 12
    assert made['svg'].startswith('<svg') and 'USGS The National Map' in made['svg']


# -- The plan over a page ----------------------------------------------------------------------------------------------------

def _svg(page_index=0, geometry=None, **kwargs):
    page = BODY['pages'][page_index]
    frame = mission.MapFrame(page['centre'], 50000, LETTER, 'topo')
    return frame, mission.map_svg(frame, geometry or mission._geometry(BODY), mission._grid(page['grid']), 'topo', **kwargs)


def _page_with(name):
    """The first page the web says a route point or LZ/PZ of ``name`` is on."""
    return next(i for i, page in enumerate(BODY['pages']) if any(name in line for line in page['covers']))


def test_a_route_and_its_named_points_are_drawn_where_they_are():
    i = _page_with('TGT')
    frame, svg = _svg(i)
    assert '>TGT<' in svg and '>LZ HAWK<' in svg
    assert 'stroke="#3b82f6"' in svg and 'stroke="#f97316"' in svg
    x, y = frame.project(34.7, -84.43)
    assert 0 <= x <= frame.width and 0 <= y <= frame.height


def test_only_what_comes_near_a_page_is_written_into_it():
    """A long route is cut into the runs near the page, so twenty pages do not each carry it whole."""
    frame = mission.MapFrame((34.66, -84.6), 50000, LETTER, 'topo')
    line = [(34.0 + k * 0.001, -86.0 + k * 0.002) for k in range(1500)]           # 1.5° of line, a few km of it near the page
    runs = mission._runs(frame, line)
    assert sum(len(run) for run in runs) < 200
    far = mission._runs(frame, [(40.0, -100.0), (40.1, -100.1)])
    assert far == []


def test_the_grids_digits_are_at_the_edges_eastings_top_and_bottom_northings_left_and_right():
    frame, svg = _svg(0)
    digits = re.findall(r'<text x="([\d.]+)" y="([\d.]+)" font-size="19.4" text-anchor="(\w+)"[^>]*>(\d\d)</text>', svg)
    assert digits
    tops = [d for d in digits if float(d[1]) < 40]
    sides = [d for d in digits if d[2] in ('start', 'end')]
    assert tops and sides
    for x, _y, anchor, _text in sides:
        assert float(x) < 20 if anchor == 'start' else float(x) > frame.width - 20


def test_threat_rings_and_control_measures_are_drawn():
    geometry = mission._geometry(BODY)
    overview = mission.MapFrame(BODY['overview']['centre'], BODY['overview']['scale'], LETTER, 'topo')
    svg = mission.map_svg(overview, geometry, mission._grid(BODY['overview']['grid']), 'topo')
    assert 'stroke="#fbbf24"' in svg and 'stroke-dasharray="16 10"' in svg        # detection, dashed
    assert 'stroke="#ef4444" stroke-width="3.2"/>' in svg                         # engagement, solid
    assert '>PL RED<' in svg and '>FLOT<' in svg and ' A' in svg                   # the FLOT's scallops are arcs
    assert '>WELL<' in svg and '>SA-8<' in svg


def test_the_overview_carries_the_index_of_pages():
    geometry = mission._geometry(BODY)
    overview = mission.MapFrame(BODY['overview']['centre'], BODY['overview']['scale'], LETTER, 'topo')
    index = [{'n': e['n'], 'corners': [tuple(c) for c in e['corners']]} for e in BODY['overview']['index']]
    svg = mission.map_svg(overview, geometry, mission._grid(BODY['overview']['grid']), 'topo', index=index)
    for page in BODY['pages']:
        assert f'>{page["n"]}</text>' in svg


def test_a_neighbouring_pages_number_is_at_its_edge():
    page = next(p for p in BODY['pages'] if p['neighbours'])
    frame = mission.MapFrame(page['centre'], 50000, LETTER, 'topo')
    svg = mission.map_svg(frame, mission._geometry(BODY), mission._grid(page['grid']), 'topo', neighbours=page['neighbours'])
    for direction, n in page['neighbours'].items():
        assert f'{mission.NEIGHBOUR_ARROWS[direction]} {n}' in svg


def test_words_are_escaped_and_colours_are_only_colours():
    geometry = mission._geometry(_body(geometry={
        'routes': [{'name': 'X', 'color': 'red" onload="x', 'line': [[34.66, -84.6], [34.67, -84.59]],
                    'points': [{'name': '<script>', 'lat': 34.66, 'lon': -84.6, 'shape': 'square'}]}],
        'threats': [{'name': 'A&B', 'lat': 34.665, 'lon': -84.6, 'color': 'url(x)', 'rings': [{'kind': 'other', 'nm': 3}]}],
    }))
    frame = mission.MapFrame((34.66, -84.6), 50000, LETTER, 'topo')
    svg = mission.map_svg(frame, geometry, mission._grid(None), 'topo')
    assert '<script>' not in svg and '&lt;script&gt;' in svg and 'A&amp;B' in svg
    assert 'onload' not in svg and 'url(x)' not in svg
    assert geometry['threats'][0]['rings'] == []


def test_what_cannot_be_read_is_left_out_never_guessed():
    geometry = mission._geometry({'geometry': {
        'routes': [{'line': [[34.6, -84.6]]}, {'line': [[34.6, -84.6], ['x', 1]]}, {'line': [[34.6, -84.6], [91, 0]]}, 'junk'],
        'lzs': [{'lat': 34.6, 'lon': None}, {'lat': 34.6, 'lon': -84.6, 'boundary': [[1, 2]]}],
        'localPoints': [{'lat': 'a', 'lon': 1}],
    }})
    assert geometry['routes'] == [] and geometry['localPoints'] == []
    assert geometry['lzs'] == [{'at': (34.6, -84.6), 'name': '', 'boundary': None}]


# -- The pages and tables ----------------------------------------------------------------------------------------------------

def test_the_webs_request_is_laid_out_overview_pages_then_tables():
    html, header, footer, files, paper = mission.build(BODY)
    assert paper == ('11.0', '8.5')
    assert list(files) == ['overview.jpg'] + [f'page-{p["n"]}.jpg' for p in BODY['pages']]
    assert html.count('<section class="sheet">') == 1 + len(BODY['pages'])
    assert '@page { size: 11.0in 8.5in;' in html
    assert 'width: 7.85in; height: 7.14in;' in html
    assert '1:200,000' in html and '1:50,000' in html
    # The index on the overview says what each page covers.
    for page in BODY['pages']:
        assert f'<b>{page["n"]}</b>' in html
    # The tables: a nav log for each route, the threats and the LZ/PZs.
    assert 'Nav log · ALPHA' in html and 'Nav log · BRAVO' in html
    assert '>SA-8<' in html and '>LZ HAWK<' in html and '1,650&#39; MSL' in html
    assert 'OP DK' in header and 'pageNumber' in footer


def test_each_page_knows_where_it_lies_and_what_adjoins_it():
    html, *_ = mission.build(BODY)
    assert html.count('class="locator"') == len(BODY['pages'])
    assert html.count('<table class="adjoining">') == len(BODY['pages'])
    assert '<td class="here">' in html


def test_a_mission_with_no_routes_is_its_overview_and_tables():
    body = _body(pages=[], overview={**BODY['overview'], 'index': []})
    html, _h, _f, files, _p = mission.build(body)
    assert list(files) == ['overview.jpg']
    assert html.count('<section class="sheet">') == 1


@pytest.mark.parametrize('changes, words', [
    ({'paper': 'legal'}, 'Choose Letter'),
    ({'scale': 25000}, '1:50,000 or 1:100,000'),
    ({'scale': True}, '1:50,000 or 1:100,000'),
    ({'overview': {'centre': [34, -84], 'scale': 5}}, 'no overview'),
    ({'overview': None}, 'no overview'),
    ({'pages': 'x'}, 'not readable'),
])
def test_a_body_this_server_cannot_print_is_refused(changes, words):
    with pytest.raises(mission.BadMission, match=words):
        mission.build(_body(**changes))


def test_more_pages_than_the_paper_prints_at_once_are_refused():
    page = BODY['pages'][0]
    with pytest.raises(mission.BadMission, match='At most 24 pages'):
        mission.check(_body(pages=[{**page, 'n': n} for n in range(2, 27)]))
    mission.check(_body(paper='tabloid', pages=[{**page, 'n': n} for n in range(2, 14)]))
    with pytest.raises(mission.BadMission, match='At most 12 pages'):
        mission.check(_body(paper='tabloid', pages=[{**page, 'n': n} for n in range(2, 15)]))


def test_nothing_planned_is_refused():
    with pytest.raises(mission.BadMission, match='Nothing is planned'):
        mission.build(_body(geometry={}, pages=[]))


def test_a_table_row_of_the_wrong_width_is_left_out():
    tables = mission._tables({'tables': {'threats': [['A', 'B', 'C', 'D', 'E'], ['short'], ['A', 'B', 'C', 'D', 5]]}})
    assert tables['threats'] == [['A', 'B', 'C', 'D', 'E']]


def test_pages_are_drawn_at_once_and_keep_their_order():
    order = []

    def drawn(centre, *_args, **_kwargs):
        order.append(tuple(centre))
        return {'jpeg': b'\xff\xd8', 'svg': '<svg/>', 'frame': mission.MapFrame(centre, 50000, LETTER, 'topo')}
    with mock.patch.object(mission, 'draw_page', side_effect=drawn):
        _html, _h, _f, files, _p = mission.build(BODY)
    assert list(files)[1:] == [f'page-{p["n"]}.jpg' for p in BODY['pages']]
    assert len(order) == 1 + len(BODY['pages'])


# -- The route ----------------------------------------------------------------------------------------------------------------

class FakeAnswer:
    def __init__(self, status=200, content=b'%PDF-1.7\n%fake\n'):
        self.status_code = status
        self.content = content


class MissionPdfRouteTests(NativeAuthCase):
    extra_blueprints = (mission_pdf_bp,)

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
        return self.client.post('/api/mission/pdf', headers=self.head, json=body)

    def test_the_pdf_comes_back(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()) as sent:
            response = self.post(BODY)
        self.assertEqual(response.status_code, 200, response.get_data(as_text=True))
        self.assertEqual(response.mimetype, 'application/pdf')
        self.assertEqual(response.headers['Cache-Control'], 'no-store')
        self.assertIn('OP DK map.pdf', response.headers['Content-Disposition'])
        names = [part[1][0] for part in sent.call_args.kwargs['files']]
        self.assertEqual(names[:4], ['index.html', 'header.html', 'footer.html', 'overview.jpg'])
        form = sent.call_args.kwargs['data']
        self.assertEqual((form['paperWidth'], form['paperHeight']), ('11.0', '8.5'))

    def test_without_gotenberg_the_pdf_is_unavailable(self):
        with mock.patch.dict('os.environ', {'GOTENBERG_URL': ''}):
            response = self.post(BODY)
        self.assertEqual((response.status_code, response.get_json()['code']), (503, 'pdf_unavailable'))

    def test_gotenberg_failing_is_said_as_such(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer(500, b'oops')):
            response = self.post(BODY)
        self.assertEqual((response.status_code, response.get_json()['code']), (502, 'pdf_failed'))

    def test_a_body_it_cannot_print_is_refused_before_gotenberg(self):
        with mock.patch.object(gotenberg.requests, 'post', return_value=FakeAnswer()) as sent:
            response = self.post({**BODY, 'paper': 'legal'})
        self.assertEqual((response.status_code, response.get_json()['code']), (400, 'invalid_mission'))
        sent.assert_not_called()

    def test_without_exports_there_is_no_pdf(self):
        with self.app.app_context():
            user = User.query.filter_by(email='pilot@example.com').one()
            user.features = {'exports': False}
            db.session.commit()
        response = self.post(BODY)
        self.assertEqual((response.status_code, response.get_json()['code']), (403, 'feature_disabled'))

    def test_too_much_is_refused_before_anything_is_drawn(self):
        big = {**BODY, 'padding': 'x' * (9 * 1024 * 1024)}
        with mock.patch.object(mission, 'build') as build:
            response = self.client.post('/api/mission/pdf', headers={**self.head, 'Content-Type': 'application/json'}, data=json.dumps(big))
        self.assertEqual(response.status_code, 413)
        build.assert_not_called()

    def test_signed_out_there_is_no_pdf(self):
        response = self.client.post('/api/mission/pdf', json=BODY)
        self.assertEqual(response.status_code, 401)
