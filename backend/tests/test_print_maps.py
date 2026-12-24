"""The maps under what the server prints (the brief's figures and strips, the LZ survey's plan and its book's map): USGS's topographic
map and USDA's NAIP imagery, never Mapbox's, whose Product Terms (§1.7) allow no printed or static digital copy (the owner,
2026-12-06). With the tiles and NAIP's image service stood in for."""

import io
import sys
from pathlib import Path
from unittest import mock

import pytest

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from PIL import Image  # noqa: E402

from brief import figures, pages  # noqa: E402
from survey import figures as survey_figures  # noqa: E402

LZ = [[34.6890, -84.4820], [34.6950, -84.4740]]           # an LZ's figure in north Georgia: framed closer than level 16
ALASKA = [[61.10, -150.00], [61.16, -149.88]]
WIDE = [[34.0, -85.0], [35.0, -84.0]]                     # framed at a level USGS has tiles for


@pytest.fixture(autouse=True)
def _fresh():
    figures._cache.clear()
    figures._naip_rest_until = 0.0
    yield
    figures._cache.clear()
    figures._naip_rest_until = 0.0


def _jpeg(size, colour=(40, 120, 40)):
    out = io.BytesIO()
    Image.new('RGB', size, colour).save(out, format='JPEG')
    return out.getvalue()


class Answer:
    def __init__(self, status=200, content=b'', kind='image/jpeg'):
        self.status_code = status
        self.content = content
        self.headers = {'Content-Type': kind}

    def raise_for_status(self):
        if self.status_code >= 400:
            raise figures.requests.HTTPError(str(self.status_code))


def _by_address(source_id, url, z, x, y):
    """A tile whose colour says where it is, so where an enlarged figure took its pixels from can be read back."""
    return Image.new('RGB', (256, 256), (x % 251, y % 251, z * 10))


def test_nothing_printed_is_drawn_from_mapbox():
    for source in figures.SOURCES.values():
        assert 'mapbox' not in source['url'].lower()
        assert 'mapbox' not in str(source['attribution']).lower()
    assert 'mapbox' not in figures.NAIP_EXPORT.lower()
    assert figures.SOURCES['satellite']['attribution'] == 'USDA NAIP imagery, from USGS The National Map'
    assert figures.SOURCES['topo']['attribution'] == 'USGS The National Map'


def test_a_brief_is_on_the_topographic_map_unless_it_asks_another():
    assert pages._source({'options': {}}) == 'topo'
    assert pages._source({}) == 'topo'
    assert pages._source({'options': {'figureMap': 'mapbox'}}) == 'topo'
    # The ids a saved brief or an older client sends keep their meaning: imagery is still asked for as "satellite".
    assert pages._source({'options': {'figureMap': 'satellite'}}) == 'satellite'
    assert pages._source({'options': {'figureMap': 'sectional'}}) == 'sectional'
    assert pages._strip_source({'options': {}}) == 'topo'


def test_closer_than_usgs_has_tiles_the_level_16_tiles_are_enlarged_where_they_lie():
    frame = figures.Frame(LZ, 'topo')
    assert frame.zoom > 16
    with mock.patch.object(figures, '_fetch_tile', side_effect=_by_address) as fetch:
        image, missing = figures.base_image(frame, 'topo')
    assert missing == 0
    assert image.size == (frame.width, frame.height)
    assert {call.args[2] for call in fetch.call_args_list} == {16}
    # The figure's middle comes from the level-16 tile under it, not from one beside it.
    lat = (LZ[0][0] + LZ[1][0]) / 2
    lon = (LZ[0][1] + LZ[1][1]) / 2
    x, y = figures.world_px(lat, lon, 16, 256)
    tile_x, tile_y = int(x // 256), int(y // 256)
    r, g, _b = image.getpixel((frame.width // 2, frame.height // 2))
    assert abs(r - tile_x % 251) <= 2 and abs(g - tile_y % 251) <= 2
    assert figures._attribution(frame) == 'USGS The National Map'


def test_a_wide_figure_uses_the_tiles_at_their_own_level_and_never_asks_naip(monkeypatch):
    monkeypatch.delenv('NAIP_PRINT')
    frame = figures.Frame(WIDE, 'satellite')
    assert frame.zoom <= 16
    with mock.patch.object(figures, '_fetch_tile', side_effect=_by_address) as fetch, \
            mock.patch.object(figures._session, 'get') as get:
        figures.base_image(frame, 'satellite')
    get.assert_not_called()
    assert {call.args[0] for call in fetch.call_args_list} == {'satellite'}
    assert all('USGSImageryOnly' in call.args[1] for call in fetch.call_args_list)


def test_close_imagery_is_one_request_of_naips_image_service_over_the_figure(monkeypatch):
    monkeypatch.delenv('NAIP_PRINT')
    frame = figures.Frame(LZ, 'satellite')
    answer = Answer(content=_jpeg((frame.width, frame.height), (10, 200, 30)))
    with mock.patch.object(figures._session, 'get', return_value=answer) as get, \
            mock.patch.object(figures, '_fetch_tile') as fetch:
        image, missing = figures.base_image(frame, 'satellite')
    fetch.assert_not_called()
    assert get.call_count == 1 and missing == 0
    url, params = get.call_args.args[0], get.call_args.kwargs['params']
    assert url == figures.NAIP_EXPORT
    assert params['size'] == f'{frame.width},{frame.height}' and params['bboxSR'] == 3857 and params['f'] == 'image'
    # The box asked is the frame's, in Web Mercator metres: its middle is the figure's middle.
    west, south, east, north = (float(v) for v in params['bbox'].split(','))
    span = 2 * 3.141592653589793 * 6378137
    world = 256 * 2 ** frame.zoom
    assert west == pytest.approx(frame.left / world * span - span / 2, abs=0.01)
    assert north == pytest.approx(span / 2 - frame.top / world * span, abs=0.01)
    assert (east - west) / (north - south) == pytest.approx(frame.width / frame.height, rel=1e-5)     # the box is sent to the centimetre
    assert image.size == (frame.width, frame.height)
    assert image.getpixel((5, 5))[1] > 150
    assert figures._attribution(frame) == 'USDA NAIP imagery, from USGS The National Map'


@pytest.mark.parametrize('answer', [
    Answer(status=504, content=b'<html>gateway</html>', kind='text/html'),
    Answer(content=b'{"error": {"code": 500}}', kind='application/json'),      # a fault comes back as a 200 with JSON in it
    Answer(content=_jpeg((100, 100))),                                         # not the size asked
])
def test_when_naip_does_not_answer_the_tiles_are_enlarged_and_the_figure_says_so(monkeypatch, answer):
    monkeypatch.delenv('NAIP_PRINT')
    frame = figures.Frame(LZ, 'satellite')
    with mock.patch.object(figures._session, 'get', return_value=answer), \
            mock.patch.object(figures, '_fetch_tile', side_effect=_by_address) as fetch:
        image, missing = figures.base_image(frame, 'satellite')
    assert image.size == (frame.width, frame.height) and missing == 0
    assert {call.args[2] for call in fetch.call_args_list} == {16}
    assert figures._attribution(frame) == ("USDA NAIP imagery, from USGS The National Map · "
                                           "enlarged: NAIP's image service did not answer")


def test_after_naip_fails_the_next_figures_do_not_wait_for_it(monkeypatch):
    monkeypatch.delenv('NAIP_PRINT')
    with mock.patch.object(figures._session, 'get', side_effect=figures.requests.Timeout()) as get, \
            mock.patch.object(figures, '_fetch_tile', side_effect=_by_address):
        for _ in range(3):
            figures.base_image(figures.Frame(LZ, 'satellite'), 'satellite')
    assert get.call_count == 1


def test_naip_print_off_never_asks_the_service():
    frame = figures.Frame(LZ, 'satellite')
    with mock.patch.object(figures._session, 'get') as get, mock.patch.object(figures, '_fetch_tile', side_effect=_by_address):
        figures.base_image(frame, 'satellite')
    get.assert_not_called()
    assert "did not answer" in figures._attribution(frame)


def test_imagery_outside_the_lower_48_is_drawn_on_the_topographic_map_and_says_so():
    source = figures._figure_source('satellite', ALASKA)
    assert source['url'] == figures.SOURCES['topo']['url']
    with mock.patch.object(figures, '_fetch_tile', side_effect=_by_address) as fetch:
        made = figures.draw({'kind': 'overview', 'bounds': ALASKA}, {}, 'satellite')
    assert made is not None
    assert {call.args[0] for call in fetch.call_args_list} == {'topo'}
    assert 'USGS The National Map (no public-domain imagery here)' in made['svg']
    # Inside, the imagery stays.
    assert figures._figure_source('satellite', LZ) == 'satellite'
    assert figures._figure_source('topo', ALASKA) == 'topo'


def test_a_strip_on_imagery_in_hawaii_is_on_the_topographic_map_with_its_grid_colours():
    strip = {'centre': [20.8, -156.3], 'course': 30, 'width': 5500, 'length': 21500}
    source = figures._strip_source('satellite', strip)
    assert source['id'] == 'topo'
    assert figures._strip_source('satellite', {**strip, 'centre': [34.69, -84.48]}) == 'satellite'


def test_the_survey_plan_is_on_naip_imagery_and_says_whose(monkeypatch):
    spec = {'target': {'lat': 34.6920, 'lon': -84.4780},
            'boundary': [[34.6915, -84.4785], [34.6925, -84.4785], [34.6925, -84.4775], [34.6915, -84.4775]]}
    with mock.patch.object(figures, '_fetch_tile', side_effect=_by_address):
        plan = survey_figures.plan(spec)
    assert 'USDA NAIP imagery, from USGS The National Map' in plan['svg']
    assert 'Mapbox' not in plan['svg']
