"""A survey's one-page PDF, short of Chromium (docs/LZ_SURVEYS.md §5): the page model from LZ DONOVAN's field survey and a measurement over
a synthetic DEM, the figures (the map's tiles stood in for), the CHANGES line, and the slope profile held to the web's own fixture."""

import json
import math
import sys
from pathlib import Path
from unittest.mock import patch

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import pytest  # noqa: E402
from PIL import Image  # noqa: E402

from survey import changes, compile as page, figures, measure, pages, profile  # noqa: E402
from test_survey_measure import DONOVAN, TARGET, Terrain, square  # noqa: E402

PROFILE = json.loads((BACKEND_DIR.parent / 'contracts' / 'fixtures' / 'planning' / 'profile.json').read_text(encoding='utf-8'))
DIAGRAM = {'schemaVersion': 2, 'target': {'lat': TARGET[0], 'lon': TARGET[1]}, 'analysis': {'detectedLZ': square(60)}}
BOOK = {'name': 'AASF 1 HLZ Survey Book', 'unitLine': 'AASF 1'}


def _tile(*_args, **_kwargs):
    return Image.new('RGB', (1024, 1024), (60, 90, 60))


@pytest.fixture(scope='module')
def snapshot():
    with Terrain(east_deg=4.0):
        return measure.measure(DIAGRAM, DONOVAN['field'], 'CW3 Admin')


def source(snapshot, **changes_):
    return {'hlzId': DONOVAN['hlzId'], 'name': DONOVAN['name'], 'status': 'draft', 'nextRevision': 1, 'field': DONOVAN['field'],
            'overrides': {}, 'diagram': DIAGRAM, 'snapshot': snapshot,
            'assets': [{'id': 7, 'kind': 'photo_north', 'taken_on': 'OCT 2023'}, {'id': 8, 'kind': 'photo_approach', 'heading_deg': 360}],
            **changes_}


def _same(got, expected, path=''):
    if isinstance(expected, float) or isinstance(got, float):
        assert got is not None and expected is not None, path
        assert math.isclose(got, expected, rel_tol=1e-9, abs_tol=1e-9), (path, got, expected)
    elif isinstance(expected, dict):
        assert set(got) == set(expected), path
        for key in expected:
            _same(got[key], expected[key], f'{path}.{key}')
    elif isinstance(expected, list):
        assert len(got) == len(expected), path
        for i, (a, b) in enumerate(zip(got, expected)):
            _same(a, b, f'{path}[{i}]')
    else:
        assert got == expected, (path, got, expected)


@pytest.mark.parametrize('case', PROFILE['cases'], ids=lambda c: c['name'])
def test_the_profile_is_the_line_the_web_draws(case):
    ground = PROFILE['ground'].get(case['ground']) if isinstance(case['ground'], str) else case['ground']
    _same(profile.slope_profile_for(ground, case['heading']), case['expected'])


@pytest.mark.parametrize('case', PROFILE['line'], ids=lambda c: f"{c['ground']} {c['heading']}")
def test_one_line_is_the_one_the_web_reads(case):
    _same(profile.profile_line(PROFILE['ground'][case['ground']], case['heading']), case['expected'])


def test_javascript_s_rounding_is_kept():
    assert profile.to_fixed(0.25, 1) == '0.3'          # toFixed rounds a tie up; Python's format would give 0.2
    assert profile.js_round(2.5) == 3 and profile.js_round(-2.5) == -2


def test_the_page_prints_the_measured_values_and_the_field_s_judgements(snapshot):
    model = page.compile_page(source(snapshot), book=BOOK, page={'n': 5, 'of': 44}, version='1.7.6')
    facts = model['facts']
    assert (facts['grid']['value'], facts['grid']['from']) == (snapshot['grid'], 'computed')
    assert facts['latLong']['value'].startswith('N34°') and facts['latLong']['from'] == 'computed'
    assert facts['elevation'] == {'value': f"{snapshot['elevation']['ft']:,}′", 'from': 'computed'}
    assert (facts['approach'], facts['exit'], facts['maxAc']) == ('360°', '360°', '2 DAY / 2 NIGHT')
    assert (facts['pprWho'], facts['ppr']) == ('5th RTB Ops', '706-864-3327 x5233')
    assert facts['surface'] == 'GRASS'
    assert facts['slope']['from'] == 'computed' and '(P95)' in facts['slope']['value']
    assert (model['mark'], model['revision'], model['page'], model['book']['name']) == ('DRAFT', 'REV 1', {'n': 5, 'of': 44},
                                                                                        'AASF 1 HLZ SURVEY BOOK')
    assert model['hazards'][-1] == {'text': 'Tall dead trees in center of LZ.', 'from': 'field'}
    assert model['notes'][0].startswith('To reduce the possibility')            # the field's warning first
    assert any(note.startswith('Area fits ') for note in model['notes'])
    assert model['surveyProfile'] == {'obstacleFt': 100, 'distanceM': 200, 'angleDeg': 8.7, 'who': 'OCT 2023 · CW3 J. SIMPSON, ASO'}
    assert model['profiles']['along']['title'] == 'PROFILE 360° · LEVEL'              # the slope, no more: level along the plane
    assert model['profiles']['across']['title'] == 'INBOUND · LEFT LOW 4.0°'          # rising east, to the right coming in
    assert model['profiles']['across']['start'] == '270°' and model['profiles']['across']['end'] == '090°'
    assert model['terrain']['rows'][0]['label'] == '95th percentile'
    assert [p['caption'] for p in model['photos']] == ['NORTH · OCT 23', 'APCH 360° · OCT 23']


def test_a_choice_of_the_survey_s_value_is_printed_and_said_so(snapshot):
    rows = {r['key']: r for r in page.compare.compare(DONOVAN['field'], snapshot, {})}
    choice = {'elevation': {'choice': 'field', 'reason': 'GPS', 'field': rows['elevation']['field'],
                            'computed': rows['elevation']['computed']}}
    model = page.compile_page(source(snapshot, overrides=choice), book=BOOK)
    assert model['facts']['elevation'] == {'value': '1,850′', 'from': 'field'}


def test_an_unmeasured_survey_prints_the_field_s_values_and_says_so():
    model = page.compile_page(source(None), book=BOOK)
    assert model['measured'] is False
    assert (model['facts']['grid']['value'], model['facts']['grid']['from']) == ('16S GD 6341 3199', 'field')
    assert model['facts']['axis'] == '—'
    assert model['profiles'] is None and model['terrain'] is None


def test_a_published_page_carries_its_signoff_and_no_mark(snapshot):
    signoff = {'name': 'J. Doe', 'rank': 'cw4', 'title': 'Standardization IP', 'date': '27 OCT 2026'}
    model = page.compile_page(source(snapshot, status='published', revision=3, signoff=signoff, changes='Grid refined.'), book=BOOK)
    assert (model['mark'], model['revision']) == (None, 'REV 3')
    assert model['footer'] == {'changes': 'Grid refined.', 'signoff': 'APPROVED: CW4 J. DOE, STANDARDIZATION IP · 27 OCT 2026'}


@pytest.mark.parametrize('typed, words', [('360', '360°'), ('0', '360°'), ('045°', '045°'), ('270 deg', '270°'), ('north', None),
                                          ('400', None)])
def test_a_heading_as_the_page_prints_it(typed, words):
    assert page.heading_words(typed) == words


@pytest.mark.parametrize('typed, who, number', [
    ('5th RTB Ops 706-864-3327 x5233', '5th RTB Ops', '706-864-3327 x5233'),
    ('5th RTB Ops: (706) 864-3327', '5th RTB Ops', '(706) 864-3327'),
    ('Call range control on 38.90', '', 'Call range control on 38.90'),
])
def test_a_ppr_line_is_split_into_who_and_the_number(typed, who, number):
    assert page.split_ppr(typed) == (who, number)


def test_the_first_changes_line_is_against_the_old_book(snapshot):
    line = changes.first(DONOVAN['field'], snapshot, {})
    assert line == 'New format. Grid refined; lat/long recomputed; elevation, size and slope from LZ/PZ.'
    assert changes.first(DONOVAN['field'], None, {}) == 'New format.'


def test_measured_values_are_unmarked_and_the_terrain_table_says_max(snapshot):
    # The owner's (2026-12-02): no LZ/PZ boxes ("we know what this is"), no fine print under the clearance, and the steepest any way
    # is the slope's maximum.
    model = page.compile_page(source(snapshot), book=BOOK)
    assert model['terrain']['columns'] == ['Nose up', 'Nose down', 'Cross', 'Max']
    assert 'caveat' not in (model['clearance'] or {})
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'LZ/PZ</span>' not in html and '(LZ/PZ)' not in html and 'PLAN · LZ/PZ' not in html and 'Any way' not in html
    assert 'Not every obstacle' not in html and 'wires and poles' not in html
    rows = {r['key']: r for r in page.compare.compare(DONOVAN['field'], snapshot, {})}
    choice = {'elevation': {'choice': 'field', 'reason': 'GPS', 'field': rows['elevation']['field'], 'computed': rows['elevation']['computed']}}
    field = page.compile_page(source(snapshot, overrides=choice), book=BOOK)
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(field, lambda _id: None)
    assert '<span class="src field">FIELD</span>' in html                         # what the field gave in its place is still marked


def test_the_plan_has_a_key_to_the_slope_map_s_colours(snapshot):
    # The owner's (2026-12-02): a key, low profile, upright on the plan's right edge, in place of the colours in words in the notes. Its colours
    # are the raster's own, band by band.
    import base64
    import io

    import numpy as np
    import terrain_provider

    slopes = np.array([[1.0, 4.0, 8.0, 12.0, 20.0]])
    png = terrain_provider._render_slope_png(slopes, np.ones(slopes.shape, dtype=bool))
    pixels = Image.open(io.BytesIO(base64.b64decode(png.split(',', 1)[1]))).convert('RGBA')
    drawn = ['#%02x%02x%02x' % pixels.getpixel((x, 0))[:3] for x in range(5)]
    assert [k['colour'] for k in page.SLOPE_KEY] == drawn
    model = page.compile_page(source(snapshot), book=BOOK)
    assert [k['words'] for k in model['plan']['slopeKey']] == ['<3', '3–6', '6–10', '10–15', '15+°']
    assert not any('green under 3°' in note for note in model['notes'])
    assert any(note.startswith('Plan: ') and 'LZ boundary dashed' in note for note in model['notes'])
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'class="slope-key"' in html and 'background: #ef4444' in html and '15+°' in html
    # No contour height is printed under the key, in the plan's top right corner.
    spec = {**model['plan'], 'contours': {'lines': [{'points': [[34.6, -84.2], [34.5, -84.0]], 'elevationFt': 2250, 'major': True,
                                                     'inside': True, 'label': [34.6, -84.2]}]}}
    with patch('brief.figures._fetch_tile', _tile):
        frame = figures.brief_figures.Frame(figures.brief_figures.bounds_around(
            [tuple(p) for p in spec['boundary']] + [(spec['target']['lat'], spec['target']['lon'])], pad_m=90.0), 'satellite', 783, 786)
        corner = figures.plan({**spec, 'contours': {'lines': [{**spec['contours']['lines'][0],
                                                                'label': list(figures._unproject(frame, 760, 180))}]}})
        without = figures.plan({**spec, 'slopeKey': None, 'contours': {'lines': [{**spec['contours']['lines'][0],
                                                                                   'label': list(figures._unproject(frame, 760, 180))}]}})
    assert '2250′' not in corner['svg'] and '2250′' in without['svg']
    # No slope map drawn, no key.
    bare = json.loads(json.dumps(snapshot))
    bare['terrain']['overlay'] = None
    assert page.compile_page(source(bare), book=BOOK)['plan']['slopeKey'] is None


def test_an_lz_marked_unauthorized_still_prints_under_an_alert(snapshot):
    assert page.compile_page(source(snapshot), book=BOOK)['alert'] is None
    marked = {**DONOVAN['field'], 'landing': 'unauthorized', 'landingReason': 'Landowner withdrew permission, Nov 2026'}
    model = page.compile_page(source(snapshot, field=marked), book=BOOK)
    assert model['alert'] == {'title': 'UNAUTHORIZED FOR LANDING', 'reason': 'LANDOWNER WITHDREW PERMISSION, NOV 2026'}
    assert model['facts']['grid']['value'] == snapshot['grid']                     # the rest of the page as ever
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'class="frame alerted"' in html and 'WARNING · UNAUTHORIZED FOR LANDING' in html
    assert 'LANDOWNER WITHDREW PERMISSION, NOV 2026' in html and 'PROFILE 360°' in html
    # With no reason the alert still stands; anything but "unauthorized" is no mark.
    bare = page.compile_page(source(snapshot, field={**DONOVAN['field'], 'landing': ' Unauthorized '}), book=BOOK)
    assert bare['alert'] == {'title': 'UNAUTHORIZED FOR LANDING', 'reason': ''}
    assert page.compile_page(source(snapshot, field={**DONOVAN['field'], 'landing': 'yes'}), book=BOOK)['alert'] is None
    # The CHANGES line says it, and says when it is lifted.
    before, after = source(snapshot, status='published', revision=1), source(snapshot, field=marked, status='published', revision=2)
    assert changes.later(before, after, BOOK).startswith('Unauthorized for landing')
    assert changes.later(after, before, BOOK).startswith('Authorized for landing again')


def test_the_plan_figure_is_drawn_over_the_map(snapshot):
    model = page.compile_page(source(snapshot), book=BOOK)
    with patch('brief.figures._fetch_tile', _tile):
        drawn = figures.plan(model['plan'])
    assert drawn['jpeg'][:2] == b'\xff\xd8'
    for words in ('APCH 360°', 'EXIT 360°', 'stroke-dasharray="16 10"'):
        assert words in drawn['svg']
    # The LZ's name is the page's title, not a box over the LZ (the owner, 2026-12-01).
    assert 'DONOVAN' not in drawn['svg'] and 'label' not in model['plan']
    assert figures.plan({'target': None}) is None


def test_a_profile_with_no_ground_is_not_drawn():
    line = {'distancesFt': [0, 10], 'elevationsFt': [None, 100], 'lz': None, 'start': 'A', 'end': 'B'}
    assert figures.profile(line, 'side') is None


def test_the_page_escapes_what_was_typed_and_has_its_pictures(snapshot):
    model = page.compile_page(source(snapshot, name='LZ <b>X</b>', field={**DONOVAN['field'], 'hazards': '<img src=x onerror=1>'}),
                              book=BOOK)
    with patch('brief.figures._fetch_tile', _tile):
        html, files = pages.build(model, lambda asset_id: (b'\xff\xd8photo', 'image/jpeg') if asset_id == 7 else None)
    assert '<b>X</b>' not in html and '&lt;img src=x' in html
    assert sorted(files) == ['photo-1.jpg', 'plan.jpg']                              # the approach photo is gone from the store
    # The plate the whole width and height (the owner, 2026-12-01): no classification lines, side bands, page number or EZ/PZ marks;
    # the date and revision in the header and the CHANGES line at its foot.
    assert 'UNCLASSIFIED' not in html and 'EZ/PZ' not in html and 'class="band' not in html and 'class="pg"' not in html
    assert f"<span>{model['printedOn']}</span><span>REV 1</span>" in html and 'CHANGES: Not published.' in html
    assert 'No photo.' in html


# -- What the LiDAR found (step L4) -----------------------------------------------------------------------------------

def lidar(snapshot, **over):
    """``snapshot`` with what survey/obstacles.py would find: on the approach (flown north, so its lane lies south) a 98 ft tree 200 m out
    that sets its angle over open ground (8.5°, and 10.7° to pass 25 ft over it), and a 131 ft one 600 m out; a 39 ft tree in the LZ, a building 50 m outside it, and a treetop
    line along the profile."""
    bins = [{'groundFt': 2200.0, 'topFt': 2200.0, 'tallestFt': None} for _ in range(100)]
    bins[20] = {'groundFt': 2200.0, 'topFt': 2298.4, 'tallestFt': 98.4}
    bins[60] = {'groundFt': 2200.0, 'topFt': 2331.2, 'tallestFt': 131.2}
    spot = {'lat': TARGET[0], 'lon': TARGET[1]}
    steps = len(snapshot['terrain']['profiles']['lines'][0]['elevationsFt'])
    above = [None] * steps
    above[3], above[4] = 98.4, 2.0                                                 # a tree line, and a bush under a metre
    tree = {**spot, 'heightFt': 98.4, 'topFt': 2298.4, 'bearingDeg': 180.0, 'distanceM': 200.0, 'kind': 'vegetation',
            'fromTargetM': 200.0, 'offsetM': 4.0, 'riseFt': 98.4, 'baseFt': 2200.0}
    found = {
        'status': 'measured', 'words': None, 'survey': {'name': 'GA_Statewide_B3_2018', 'year': 2018}, 'points': 1000, 'pieces': 12,
        'approach': {'headingDeg': 360.0, 'bearingDeg': 180.0, 'start': {'groundFt': 2200.0},
                     'edge': {**spot, 'fromTargetM': 60.0, 'groundFt': 2200.0},
                     'lengthM': 1000.0, 'halfWidthM': 10.0, 'binM': 10.0, 'bins': bins, 'covered': 100,
                     'clearance': {'angleDeg': 8.5, 'obstacle': tree},
                     'cleared': {'angleDeg': 10.7, 'obstacle': tree, 'byFt': 25.0}, 'missing': None},
        'exit': None,
        'inside': {**spot, 'heightFt': 39.4, 'topFt': 2240.0, 'bearingDeg': 33.7, 'distanceM': 36.1, 'kind': 'vegetation'},
        'around': {**spot, 'heightFt': 26.2, 'topFt': 2226.0, 'bearingDeg': 0.0, 'distanceM': 110.0, 'kind': 'building', 'fromEdgeM': 50.0},
        'standing': {'overM': 2.0, 'count': 40},
        'trees': [{**spot, 'heightFt': 39.4}],
        'heightMap': None,
        'profileTops': {'heading': 0, 'aboveFt': above},
    }
    return {**snapshot, 'obstacles': {**found, **over}}


def descent_of(lane, angle=None):
    """Where survey/flightpath.py puts the descent at ``angle`` (the LiDAR's where None) for ``lane``'s steps, the approach flown about
    50 ft over the treetops."""
    from survey import flightpath

    return flightpath.plan(lane, typed=angle)['descent']


def typed_over(found, value):
    """The editor's choice of ``value`` degrees for the approach, made on the values the comparison has for ``found``."""
    from survey import compare

    row = next(r for r in compare.compare(DONOVAN['field'], found, {}) if r['key'] == 'approach')
    return {'approach': {'choice': 'typed', 'value': value, 'reason': 'The tree line 200 m out was cut in 2024.', 'by': 'CW3 Admin',
                         'at': '2026-10-27T12:00:00Z', 'field': row['field'], 'computed': row['computed']}}


TAN_30 = math.tan(math.radians(30.0))
TAN_8_5 = math.tan(math.radians(8.5))


def test_the_approach_is_planned_25_ft_over_what_stands(snapshot):
    found = lidar(snapshot)
    model = page.compile_page(source(found), book=BOOK)
    clearance = model['clearance']
    assert (clearance['status'], clearance['survey'], clearance['printed']) == ('measured', 'GA_STATEWIDE_B3_2018', 'computed')
    approach = clearance['approach']
    # At the shallowest angle that passes 25 ft over the tree line (the owner, 2026-12-02; 2026-12-01 it was the LiDAR's own, which
    # grazed the trees): the 98 ft tree 200 m out needs 8.5° to clear it and 10.7° to pass 25 ft over it. Flown about 50 ft over the
    # treetops (the ground where nothing stands), smoothed, the path at 10.7° meets that line just past the tree line, 237 m out, 147 ft
    # over the ground: not out past the 131 ft tree 600 m out.
    descent = descent_of(found['obstacles']['approach'])
    assert approach['descentM'] == descent['fromTargetM'] == 236.9
    words = 'DESCEND 50′ OVER TREES AT 237 M'
    assert (approach['angle'], approach['climb'], approach['what']) == ('APCH 360° · 10.7°', words, '25′ OVER 98′ TREE AT 200 M')
    assert approach['words'] == f'APCH 360° · 10.7° · {words} · 25′ OVER 98′ TREE AT 200 M'
    assert (approach['angleDeg'], approach['minimumDeg'], approach['typed'], approach['raised'], approach['heightFt']) == (
        10.7, 8.5, False, False, 50.0)
    assert approach['aboveGroundFt'] == 146.9
    # Over the tree, 200 m out, the path is at least 25 ft over its top.
    assert 200.0 * math.tan(math.radians(10.7)) * 3.28084 - 98.4 >= 25.0
    # The path from the touchdown point to its descent, then the line flown: up over the 131 ft tree and down to 50 ft over the
    # ground past it, smoothly.
    assert approach['path'] == [[0.0, 2200.0], [approach['descentM'], 2346.9]]
    assert approach['level'][0] == [approach['descentM'], 2346.9] and approach['level'][-1] == [995.0, 2250.0]
    assert max(height for _m, height in approach['level']) == 2381.2
    assert 'tall' not in approach
    assert approach['obstacle'] == {'fromTargetM': 200.0, 'riseFt': 98.4, 'kind': 'vegetation'}
    assert 'exit' not in clearance                                                 # the exit is neither measured nor shown
    assert clearance['inside'] == '39′ TREE AT 034° 36 M'
    assert clearance['around'] == '26′ BUILDING AT 360° 110 M (50 M OUT)'
    assert (clearance['standing'], clearance['trees']) == (40, 1)
    assert model['hazards'][0] == {
        'text': 'LiDAR: 39 ft tree in the LZ, 36 m at 034° from the touchdown point; 1 tree of 5 m or more.', 'from': 'computed'}
    # Flown 50 ft over the treetops, nothing stands in the way past the descent: no note, no hazard says otherwise.
    assert not any('AHO' in n or 'AGL' in n for n in model['notes'])
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'CLEARANCE · 2018 · GA_STATEWIDE_B3_2018' in html and 'SURVEY PROFILE' not in html       # the year before a name cut short
    assert 'class="clearance"' in html and 'NO LIDAR RETURNS' not in html
    assert 'APCH 360° · 10.7°' in html and words in html and '25′ OVER 98′ TREE AT 200 M' in html
    assert '100 M: 26′ BUILDING AT 360° 110 M (50 M OUT)' in html and 'Within 100 m' not in html
    assert 'LZ: 39′ TREE AT 034° 36 M · 1 TREE' in html and 'In the LZ' not in html


def test_the_approach_descends_50_ft_over_the_trees_whatever_the_survey_s_height(snapshot):
    # The owner's (2026-12-01): the descent starts at the tree line, about 50 ft over it, not at the survey's own height (LZ DEERLICK's
    # 140 ft) above the tallest in the lane. A snapshot measured with an exit keeps its lane, which nothing draws.
    found = lidar(snapshot)
    found['obstacles']['exit'] = {**json.loads(json.dumps(found['obstacles']['approach'])), 'headingDeg': 180.0, 'bearingDeg': 180.0}
    for typed in ('140 ft', '', 'about', '0', '-140'):
        field = {**DONOVAN['field'], 'profileObstacleFt': typed}
        model = page.compile_page(source(found, field=field), book=BOOK)
        approach = model['clearance']['approach']
        assert (approach['heightFt'], approach['climb']) == (50.0, 'DESCEND 50′ OVER TREES AT 237 M'), typed
    assert 'exit' not in model['clearance'] and 'EXIT 180°' not in figures.clearance(model['clearance'])


def test_a_steep_way_is_planned_at_the_lidar_s_angle(snapshot):
    # A 171 ft stand 60 m out, as round LZ LITTLE SAL: nothing shallower than 41° clears it.
    found = lidar(snapshot)
    lane = found['obstacles']['approach']
    lane['bins'][6] = {'groundFt': 2200.0, 'topFt': 2370.6, 'tallestFt': 170.6}
    stand = {**lane['clearance']['obstacle'], 'heightFt': 170.6, 'riseFt': 170.6, 'fromTargetM': 60.0, 'distanceM': 60.0}
    lane['clearance'] = {'angleDeg': 41.0, 'obstacle': stand}
    model = page.compile_page(source(found), book=BOOK)
    approach = model['clearance']['approach']
    assert (approach['angle'], approach['what']) == ('APCH 360° · 41.0°', 'CLEARS 171′ TREE AT 60 M')
    assert (approach['angleDeg'], approach['minimumDeg'], approach['typed'], approach['raised']) == (41.0, 41.0, False, False)
    assert approach['descentM'] == descent_of(lane)['fromTargetM'] == 77.3                        # 50 ft over the stand's 171 ft
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'APCH 360° · 41.0°' in html and 'STEEPER' not in html


def test_an_angle_the_editor_typed_is_planned_in_place_of_the_lidar_s(snapshot):
    from survey import compare

    found = lidar(snapshot)
    choice = typed_over(found, 12.0)
    model = page.compile_page(source(found, overrides=choice), book=BOOK)
    assert model['clearance']['printed'] == 'typed'
    approach = model['clearance']['approach']
    descent = descent_of(found['obstacles']['approach'], 12.0)                  # 50 ft over the 98 ft tree, at 12.0°
    assert abs(descent['fromTargetM'] - (98.4 + 50.0) * 0.3048 / math.tan(math.radians(12.0))) < 0.1
    assert (approach['angle'], approach['climb'], approach['what']) == (
        'APCH 360° · 12.0°', f'DESCEND 50′ OVER TREES AT {profile.js_round(descent["fromTargetM"])} M', "EDITOR'S · LIDAR MIN 8.5°")
    assert (approach['angleDeg'], approach['minimumDeg'], approach['typed'], approach['raised']) == (12.0, 8.5, True, False)
    assert approach['descentM'] == descent['fromTargetM']
    assert approach['obstacle'] == {'fromTargetM': 200.0, 'riseFt': 98.4, 'kind': 'vegetation'}   # the LiDAR's still drawn
    assert 'set by the editor' in changes.first(DONOVAN['field'], found, choice)
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert '<b>APCH 360° · 12.0°</b> · EDITOR&#39;S · LIDAR MIN 8.5°' in html and 'SURVEY PROFILE' not in html
    # Measured again to another angle, the editor's no longer stands: the LiDAR's is printed, and it is to be looked at again.
    again = lidar(snapshot)
    again['obstacles']['approach']['clearance']['angleDeg'] = 9.0
    again['obstacles']['approach']['cleared']['angleDeg'] = 11.2
    row = next(r for r in compare.compare(DONOVAN['field'], again, choice) if r['key'] == 'approach')
    assert (row['printed'], row['overrideStands'], row['open'], row['disagrees']) == ('computed', False, True, False)
    approach = page.compile_page(source(again, overrides=choice), book=BOOK)['clearance']['approach']
    assert (approach['angle'], approach['what']) == ('APCH 360° · 11.2°', '25′ OVER 98′ TREE AT 200 M')


def test_the_approach_follows_the_treetops_loosely_50_ft_over_them_not_each_tree(snapshot):
    # The owners' (2026-10-27, 2026-12-01): a forest from 60 m out, 98 ft and 40 ft trees by turns with a gap at 80-90 m, over ground
    # rising 1 ft every 10 m. The approach is flown 50 ft over the treetops on a smooth line that rises with the ground: never up and
    # down over each tree, nor down into the gap. The path at 26.6° meets it.
    found = lidar(snapshot)
    lane = found['obstacles']['approach']
    for k in range(100):
        ground = 2200.0 + k
        tree = (98.4 if k % 2 else 40.0) if k >= 6 and k != 8 else None
        lane['bins'][k] = {'groundFt': ground, 'topFt': ground + (tree or 0.0), 'tallestFt': tree}
    lane['clearance'] = {'angleDeg': 26.6, 'obstacle': {**lane['clearance']['obstacle'], 'fromTargetM': 60.0, 'distanceM': 60.0}}
    approach = page.compile_page(source(found), book=BOOK)['clearance']['approach']
    tan = math.tan(math.radians(26.6))
    grounds = {(k + 0.5) * 10.0: 2200.0 + k for k in range(100)}
    level = approach['level']
    # 50 ft over the tallest trees at least, and as smooth as the ground: no step of it rises or falls more than a foot and a half.
    assert all(height - grounds[m] >= 148.4 - 0.05 for m, height in level[1:])
    assert all(abs(b[1] - a[1]) <= 1.5 for a, b in zip(level[1:], level[2:]))
    # The path at 26.6° from the touchdown point meets the line flown where the descent begins, and that is where the climb says.
    at, height = approach['path'][-1]
    assert (at, height) == tuple(level[0]) and abs(2200.0 + at * tan * 3.28084 - height) < 0.2
    assert approach['climb'] == f'DESCEND 50′ OVER TREES AT {profile.js_round(at)} M'


def test_a_descent_past_the_lane_is_said_so(snapshot):
    # Typed as shallow as 0.5°, the path is still within 50 ft of the ground at 1,000 m.
    found = lidar(snapshot)
    lane = found['obstacles']['approach']
    choice = typed_over(found, 0.5)
    approach = page.compile_page(source(found, overrides=choice), book=BOOK)['clearance']['approach']
    assert approach['climb'] == 'DESCEND 50′ OVER TREES PAST 1,000 M'
    assert approach['path'] == [[0.0, 2200.0], [1000.0, 2200.0 + 1000.0 * math.tan(math.radians(0.5)) * 3.28084]]
    assert (approach['level'], approach['descentM']) == ([], None)
    lane['covered'] = 31
    for k in range(31, 100):
        lane['bins'][k] = {'groundFt': None, 'topFt': None, 'tallestFt': None}
    approach = page.compile_page(source(found, overrides=choice), book=BOOK)['clearance']['approach']
    assert approach['climb'] == 'DESCEND 50′ OVER TREES PAST 310 M'                 # the survey covers 310 m


def test_a_lane_measured_by_an_earlier_ez_pz_is_not_printed_as_this_one(snapshot):
    from survey import compare

    found = lidar(snapshot)
    del found['obstacles']['approach']['start']                                  # a version 4 snapshot's, from the LZ's edge
    row = next(r for r in compare.compare(DONOVAN['field'], found, {}) if r['key'] == 'approach')
    assert (row['computed'], row['printed']) == ('', 'field')
    model = page.compile_page(source(found), book=BOOK)
    assert (model['clearance']['printed'], model['clearance']['note']) == ('field', 'LiDAR: APCH 360° · MEASURED BY AN EARLIER EZ/PZ')


def test_the_profile_s_treetops_stand_on_the_ground_it_draws(snapshot):
    model = page.compile_page(source(lidar(snapshot)), book=BOOK)
    ground = model['profiles']['along']['elevationsFt']
    tops = model['clearance']['alongTreetopsFt']
    assert tops[3] == ground[3] + 98.4                                             # on the DEM's ground, whatever the LiDAR's is
    assert tops[4] is None and tops[0] is None                                     # under a metre, and nothing: no line
    backwards = page._along_tops({'heading': 0, 'aboveFt': [None, 50.0, None]},
                                 {'along': {'heading': 180, 'elevationsFt': [10.0, 20.0, 30.0], 'distancesFt': [-20.0, -10.0, 0.0],
                                            'lz': None}})
    assert backwards == [None, 70.0, None]
    assert page._along_tops({'heading': 2, 'aboveFt': [50.0]},
                            {'along': {'heading': 0, 'elevationsFt': [10.0], 'distancesFt': [0.0], 'lz': None}}) is None
    # Nothing inside the LZ (the owner, 2026-12-01): the profile depicts the ground, and the trees in the LZ are the hazards' to say.
    lz = page._along_tops({'heading': 0, 'aboveFt': [50.0] * 5},
                          {'along': {'heading': 0, 'elevationsFt': [10.0] * 5, 'distancesFt': [-200.0, -100.0, 0.0, 100.0, 200.0],
                                     'lz': [-100.0, 100.0]}})
    assert lz == [60.0, None, None, None, 60.0]
    line = {'distancesFt': [0, 10, 20, 30, 40], 'elevationsFt': [100, 100, 100, 100, 100], 'lz': [10, 20], 'start': 'A', 'end': 'B'}
    drawn = figures.profile(line, 'side', treetops=[None, 150, 160, None, 140])
    assert drawn.count(f'fill="{figures.TREE_FILL}"') == 1                          # two stands, not one shade across the gap:
    assert drawn.count(f'stroke="{figures.TREETOPS}" stroke-width="1.4"') == 1      # one shaded, one a single step's line


def test_the_profile_draws_the_approach_as_flown_over_the_trees(snapshot):
    # The owner's (2026-12-01): not the treetops' line, too exact with the ground, but the approach a crew flies: a smooth line about
    # 50 ft over the treetops (the ground where nothing stands), down at the planned angle to the LZ's middle.
    found = json.loads(json.dumps(lidar(snapshot)))
    line = found['terrain']['profiles']['lines'][0]
    n = len(line['elevationsFt'])
    line['elevationsFt'] = [2200.0 + 30.0 * math.sin(i / 4.0) for i in range(n)]
    found['obstacles']['profileTops'] = {'heading': 0, 'aboveFt': [80.0 if i % 5 else None for i in range(n)]}
    model = page.compile_page(source(found, overrides=typed_over(found, 30.0)), book=BOOK)
    along, clearance = model['profiles']['along'], model['clearance']
    flight = clearance['alongFlightFt']
    ground = {round(d, 1): g for d, g in zip(along['distancesFt'], along['elevationsFt'])}
    tops = {round(d, 1): t for d, t in zip(along['distancesFt'], clearance['alongTreetopsFt'])}
    assert flight[0][0] == round(along['distancesFt'][0], 1) and flight[-1][0] == 0.0     # from the approach end to the LZ's middle
    level = [(d, h) for d, h in flight[:-1] if d in ground]
    assert len(level) > 3                                                          # flown level for a while before the descent
    for d, h in level:
        assert h >= ground[d] + 50.0 - 0.2                                         # 50 ft over the ground at least
        assert tops[d] is None or h >= tops[d] + 50.0 - 0.2                        # and over every treetop
    # Smooth: where the ground swings 30 ft each way between steps a few apart, the line flown changes far less.
    assert max(abs(b[1] - a[1]) for a, b in zip(level, level[1:])) < 6.0
    (d0, h0), (d1, h1) = flight[-2], flight[-1]
    assert abs((h0 - h1) / (d1 - d0) - TAN_30) < 0.01                               # down at the planned angle
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    drawn = figures.profile(along, 'side', treetops=clearance['alongTreetopsFt'], flight=flight)
    assert f'stroke="{figures.FLIGHT}"' in drawn and f'fill="{figures.TREE_FILL}"' in drawn and f'stroke="{figures.FLIGHT}"' in html
    # The field's profile printed instead, or no plan: no path is drawn.
    assert page.compile_page(source(found, overrides={'approach': {'choice': 'field', 'reason': 'Cut', 'field': '8.7° (100 ft at 200 m)',
                                                                    'computed': '8.5° (LiDAR: 98 ft tree 200 m out)'}}),
                             book=BOOK)['clearance']['alongFlightFt'] is None
    assert page._along_flight(model['profiles'], None, None) is None


def test_without_lidar_numbers_the_field_s_profile_is_printed_and_why(snapshot):
    model = page.compile_page(source(snapshot), book=BOOK)                          # this server reads no LiDAR
    assert (model['clearance']['status'], model['clearance']['words']) == (
        'unavailable', 'This server does not read the USGS LiDAR, so nothing standing is measured.')
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'SURVEY PROFILE' in html and 'LiDAR: This server does not read the USGS LiDAR' in html


def test_an_editor_s_choice_of_the_survey_s_profile_is_printed(snapshot):
    choice = {'approach': {'choice': 'field', 'reason': 'The tree line was cut in 2024.', 'field': '8.7° (100 ft at 200 m)',
                           'computed': '8.5° (LiDAR: 98 ft tree 200 m out)'}}
    model = page.compile_page(source(lidar(snapshot), overrides=choice), book=BOOK)
    assert model['clearance']['printed'] == 'field'
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'SURVEY PROFILE' in html and 'Printed over the LiDAR&#39;s by the survey&#39;s editor.' in html


def test_the_survey_profile_s_angle_is_held_against_the_lidar_s(snapshot):
    from survey import compare

    def approach(field, snap, overrides=None):
        return next(r for r in compare.compare(field, snap, overrides or {}) if r['key'] == 'approach')

    # The profile's "100 ft at 200 m": 100 ft up 200 m out, so 8.7°.
    row = approach(DONOVAN['field'], lidar(snapshot))
    assert (row['label'], row['field'], row['computed'], row['apart'], row['disagrees']) == (
        'Approach angle', '8.7° (100 ft at 200 m)', '8.5° (LiDAR: 98 ft tree 200 m out)', '0.2° apart', False)
    steeper = lidar(snapshot)
    steeper['obstacles']['approach']['clearance']['angleDeg'] = 14.0
    row = approach(DONOVAN['field'], steeper)
    assert (row['apart'], row['disagrees'], row['printed']) == ('5.3° apart', True, 'computed')
    row = approach({**DONOVAN['field'], 'profileObstacleFt': '0'}, lidar(snapshot))
    assert (row['field'], row['apart'], row['disagrees']) == ('0 ft at 200 m', 'cannot be read', True)
    row = approach(DONOVAN['field'], snapshot)
    assert (row['computed'], row['printed']) == ('', 'field')                      # no LiDAR here: the survey's own is printed


def test_with_no_approach_measured_the_field_s_profile_is_printed_and_why(snapshot):
    model = page.compile_page(source(lidar(snapshot, approach=None)), book=BOOK)
    clearance = model['clearance']
    assert (clearance['printed'], clearance['note']) == ('field', 'LiDAR: no best approach to measure along.')
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'SURVEY PROFILE' in html and 'LiDAR: no best approach to measure along.' in html
    assert {'text': 'LiDAR: 39 ft tree in the LZ, 36 m at 034° from the touchdown point; 1 tree of 5 m or more.',
            'from': 'computed'} in model['hazards']                                   # what stands in the LZ is still said
    # Without a profile of the field's either, the LiDAR's box says what stands in and round the LZ.
    bare = source(lidar(snapshot, approach=None))
    bare['field'] = {**bare['field'], 'profileObstacleFt': '', 'profileDistanceM': ''}
    model = page.compile_page(bare, book=BOOK)
    assert model['clearance']['printed'] == 'computed'
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'CLEARANCE · 2018 · GA_STATEWIDE_B3_2018' in html and 'LZ: 39′ TREE AT 034° 36 M' in html


def test_an_approach_with_no_clearance_prints_the_field_s_profile_and_says_why(snapshot):
    # The review's case: the approach was measured, but the LiDAR has no ground at the touchdown point to measure from. The page said
    # "no LiDAR returns in its corridor" and dropped the field's own profile.
    found = lidar(snapshot)
    found['obstacles']['approach'].update({'clearance': None, 'missing': 'no_target_ground'})
    model = page.compile_page(source(found), book=BOOK)
    clearance = model['clearance']
    assert clearance['printed'] == 'field'
    assert clearance['note'] == 'LiDAR: APCH 360° · NO GROUND AT THE TOUCHDOWN POINT'
    with patch('brief.figures._fetch_tile', _tile):
        html, _files = pages.build(model, lambda _id: None)
    assert 'SURVEY PROFILE' in html and '100′' in html and 'LiDAR: APCH 360° · NO GROUND AT THE TOUCHDOWN POINT' in html


def test_nothing_in_the_way_is_said_and_held_against_the_field_s(snapshot):
    from survey import compare

    found = lidar(snapshot)
    for step in found['obstacles']['approach']['bins']:                           # open ground all the way out
        step.update({'topFt': step['groundFt'], 'tallestFt': None})
    found['obstacles']['approach'].update({'clearance': {'angleDeg': 0.0, 'obstacle': None},
                                           'cleared': {'angleDeg': 0.0, 'obstacle': None, 'byFt': 25.0}})
    model = page.compile_page(source(found), book=BOOK)
    # Nothing clears at 0°: the approach is planned at 3°, and the LiDAR's own said beside it.
    assert model['clearance']['approach']['words'] == (
        'APCH 360° · 3.0° · DESCEND 50′ OVER TREES AT 291 M · LIDAR MIN 0.0°: NOTHING IN THE WAY')
    assert model['clearance']['approach']['raised'] is True
    assert model['clearance']['approach']['obstacle'] is None
    row = next(r for r in compare.compare(DONOVAN['field'], found, {}) if r['key'] == 'approach')
    assert (row['computed'], row['apart'], row['disagrees']) == ('0.0° (LiDAR: nothing in the way)', '8.7° apart', True)


def test_a_lane_the_survey_covers_in_part_says_so(snapshot):
    found = lidar(snapshot)
    found['obstacles']['approach']['covered'] = 31
    model = page.compile_page(source(found), book=BOOK)
    assert model['clearance']['approach']['partial'] == 'LIDAR OVER 310 OF 1,000 M'
    assert 'LIDAR OVER 310 OF 1,000 M' in figures.clearance(model['clearance'])           # in its corner, in place of 1 KM


def test_low_vegetation_is_brush_and_the_figure_draws_the_obstacle_s_rise(snapshot):
    import re

    found = lidar(snapshot)
    found['obstacles']['inside'].update({'heightFt': 9.8})
    obstacle = found['obstacles']['approach']['clearance']['obstacle']
    obstacle.update({'heightFt': 49.2, 'riseFt': 114.0, 'fromTargetM': 95.0, 'distanceM': 95.0})   # on ground 65 ft up, 95 m out
    # Typed at 20°, so the box is drawn close in: the plan's 10.7° would put the descent 237 m out.
    choice = typed_over(found, 20.0)
    model = page.compile_page(source(found, overrides=choice), book=BOOK)
    assert model['clearance']['inside'] == '10′ BRUSH AT 034° 36 M'
    spec = model['clearance']['approach']
    assert spec['what'] == "EDITOR'S · LIDAR MIN 8.5°"
    assert page.compile_page(source(found), book=BOOK)['clearance']['approach']['what'] == '25′ OVER 49′ TREE AT 95 M'
    assert spec['obstacle'] == {'fromTargetM': 95.0, 'riseFt': 114.0, 'kind': 'vegetation'}
    drawn = figures.clearance(model['clearance'])
    # Its words are the page's, above the box, never over the drawing (the owner, 2026-12-01).
    assert 'APCH' not in drawn and 'DESCEND' not in drawn and 'CLEARS' not in drawn and "EDITOR'S" not in drawn
    # Close in, as the old book's survey profile: the LZ at the left, the approach in from the right, out to 150 m (1.3 times the
    # descent's 112 m, 10 m at a time). Over it the ground (2,200 ft), the path up to the line flown, and that line past it.
    at = spec['descentM']
    left, right, top, bottom = 4 + 30.0, 512 - 4 - 36.0, 12.0, 128 - 32.0

    def scale(spec):
        """The box's metres and feet as the figure lays them out for ``spec``: how far out it reaches, x and y."""
        shown = figures.close_range(spec, 1000.0)
        inside = [v for k, v in enumerate(spec['groundFt'] + spec['topsFt']) if ((k % 100) + 0.5) * 10 <= shown]
        values = inside + [h for m, h in spec['level'] if m <= shown] + [h for _m, h in spec['path']] + [2200.0]
        span = max(max(values) - min(values), 60.0)
        floor = min(values) - span * 0.04
        return (shown, lambda metres: left + metres / shown * (right - left),
                lambda height: bottom - (height - floor) / (span * 1.04) * (bottom - top))

    shown, sx, sy = scale(spec)
    assert (round(at), shown) == (112, 150.0)

    # The triangle's tip stands over the touchdown point's ground and the obstacle's rise (2314 ft), where the angle sees it.
    tips = [(float(x), float(y)) for x, y in re.findall(r'<polygon points="([-0-9.]+),([-0-9.]+) ', drawn)]
    assert any(abs(x - sx(95.0)) < 0.1 and abs(y - (sy(2314.0) - 6)) < 0.1 for x, y in tips)
    lz_x, lz_y = (float(v) for v in re.search(r'<rect x="([-0-9.]+)" y="([-0-9.]+)"', drawn).groups())
    assert (lz_x, round(lz_y, 1)) == (4.0, round(sy(2200.0) - 3, 1))
    ground = re.search(r'<polyline points="([^"]+)" fill="none" stroke="#[0-9a-f]+" stroke-width="1.6"', drawn).group(1).split()
    assert abs(float(ground[0].split(',')[0]) - left) < 0.1                                  # the touchdown point, by the LZ
    assert abs(float(ground[-1].split(',')[0]) - sx(145.0)) < 0.1                           # the last step in the box, 145 m out
    # The helicopter where the descent begins, nose to the LZ, and the old profile's distance and height over the ground at the box's
    # end.
    heli = re.search(r'<g transform="translate\(([-0-9.]+) ([-0-9.]+)\) scale\(-1.15 1.15\)"', drawn)
    assert abs(float(heli.group(1)) - 14 * 1.15 - sx(at)) < 0.15
    assert abs(float(heli.group(2)) + 8 * 1.15 - sy(spec['path'][-1][1])) < 0.15
    end = [h for m, h in spec['level'] if m <= shown][-1]
    assert f'>{round(at)} M</text>' in drawn and f'>{profile.js_round(end - 2200.0)}′</text>' in drawn and '>AGL</text>' in drawn
    assert '<circle' not in drawn and '1 KM' not in drawn and 'LIDAR OVER' not in drawn
    # Nothing past the box is drawn: the 98 ft tree 200 m out and the 131 ft one 600 m out are beyond it.
    lines = ' '.join(re.findall(r'<polyline points="([^"]+)"', drawn)).split()
    assert lines and all(float(point.split(',')[0]) <= right + 0.1 for point in lines)
    assert figures.TREE_FILL not in drawn
    stand = found['obstacles']['approach']['bins']
    for k in (12, 13):                                                               # a 60 ft stand 120-140 m out
        stand[k] = {'groundFt': 2200.0, 'topFt': 2260.0, 'tallestFt': 60.0}
    model = page.compile_page(source(found, overrides=choice), book=BOOK)
    _shown, sx, _sy = scale(model['clearance']['approach'])
    drawn = figures.clearance(model['clearance'])
    shade = re.search(f'<polygon points="([^"]+)" fill="{figures.TREE_FILL}"/>', drawn).group(1).split()
    assert [round(float(xy.split(',')[0]), 1) for xy in shade] == [round(sx(m), 1) for m in (125.0, 135.0, 135.0, 125.0)]


def test_the_clearance_box_reaches_a_little_past_the_descent(snapshot):
    import re

    for descent, length, shown in ((122.06, 1000.0, 160.0), (94.9, 1000.0, 130.0), (20.0, 1000.0, 60.0), (900.0, 1000.0, 1000.0),
                                   (None, 1000.0, 200.0), (None, 150.0, 150.0)):
        assert figures.close_range({'descentM': descent}, length) == shown, descent
    # Typed at 30°, the tree that sets the LiDAR's angle, 200 m out, is past the box's 160 m: nothing is drawn past its end.
    found = lidar(snapshot)
    drawn = figures.clearance(page.compile_page(source(found, overrides=typed_over(found, 30.0)), book=BOOK)['clearance'])
    marks = ' '.join(re.findall(r'<polygon points="([^"]+)"', drawn)).split()
    assert marks and all(float(xy.split(',')[0]) <= 512 - 4 - 36.0 + 7 for xy in marks)
    # A descent past the lane: the path as far as the box goes, no helicopter and no measures.
    found = lidar(snapshot)
    choice = typed_over(found, 0.5)
    clearance = page.compile_page(source(found, overrides=choice), book=BOOK)['clearance']
    drawn = figures.clearance(clearance)
    assert 'scale(-1.15' not in drawn and '>AGL</text>' not in drawn
    assert not re.search(r'text-anchor="middle">[0-9,]+ M</text>', drawn)
    assert clearance['approach']['climb'] == 'DESCEND 50′ OVER TREES PAST 1,000 M'
    x1, y1 = (float(v) for v in re.search(r'<line x1="([-0-9.]+)" y1="([-0-9.]+)"', drawn).groups())
    assert abs(x1 - (512 - 4 - 36.0)) < 0.1                                           # the path cut at the box's end, 200 m out


def test_the_page_s_3d_view_is_the_newest_capture_named_for_its_survey(snapshot):
    assets = [{'id': 3, 'kind': 'view_3d', 'heading_deg': 270.0, 'pose': None},
              {'id': 9, 'kind': 'view_3d', 'heading_deg': 89.6, 'pose': {'survey': {'name': 'GA_Statewide_B3_2018', 'year': 2018}}}]
    model = page.compile_page(source(snapshot, assets=assets), book=BOOK)
    assert model['view3d'] == {'assetId': 9, 'caption': '3D · HEADING 090°T · LIDAR 2018'}       # the year, a short tag over the picture
    model = page.compile_page(source(snapshot, assets=assets[:1]), book=BOOK)
    assert model['view3d'] == {'assetId': 3, 'caption': '3D · HEADING 270°T'}
    # Rounded as the editor rounds it (halves up), and a survey with no year named, cut at a word's length.
    assets[1].update({'heading_deg': 90.5, 'pose': {'survey': {'name': 'USGS_LPC_TN_27County_blk2_2015', 'year': None}}})
    model = page.compile_page(source(snapshot, assets=assets), book=BOOK)
    assert model['view3d']['caption'] == '3D · HEADING 091°T · LIDAR USGS_LPC_TN_27COUNTY_BL…'
    assert page.heading_words(0.4) == '360°' and page.heading_words(359.5) == '360°' and page.heading_words(2.5) == '003°'
