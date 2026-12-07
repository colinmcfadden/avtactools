"""Route share links (`POST /api/route-share`, `/r/<token>`): a route's GPX and flight plan, or a whole route set's GPX files.

A set is shared as a GPX file for each of its routes, with the one file of every route as an extra: ForeFlight joins the
routes of one GPX into one flight plan, a straight leg from each route's end to the next route's start (the owner,
2026-12-06), so a route has to arrive in a file of its own to come in as itself.
"""

import sys
import unittest
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from auth_harness import NativeAuthCase  # noqa: E402
from route_share_store import RouteShareStore  # noqa: E402
from routes import route_share_routes  # noqa: E402
from routes.route_share_routes import route_share_bp  # noqa: E402

GPX = '<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1"><rte><name>ARIEL</name></rte></gpx>\n'
SET_GPX = '<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1"><rte><name>ARIEL</name></rte><rte><name>BEEMIN</name></rte></gpx>\n'
ARIEL_GPX = '<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1"><rte><name>ARIEL</name></rte></gpx>\n'
BEEMIN_GPX = '<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1"><rte><name>BEEMIN</name></rte></gpx>\n'
ROUTES = [{'name': 'ARIEL', 'gpx': ARIEL_GPX}, {'name': 'BEEMIN', 'gpx': BEEMIN_GPX}]
FPL = '<?xml version="1.0" encoding="utf-8"?>\n<flight-plan><route><route-name>ARIEL</route-name></route></flight-plan>\n'


class RouteShareCase(NativeAuthCase):
    extra_blueprints = (route_share_bp,)

    def setUp(self):
        super().setUp()
        route_share_routes._store.clear()
        self.make_account()
        self.head = {'Authorization': f'Bearer {self.login()["access_token"]}'}

    def share(self, body, head=None):
        return self.client.post('/api/route-share', headers=self.head if head is None else head, json=body)

    def made(self, body):
        response = self.share(body)
        self.assertEqual(response.status_code, 201, response.get_data(as_text=True))
        self.assertEqual(response.headers['Cache-Control'], 'no-store')
        answer = response.get_json()
        self.assertEqual(sorted(answer), ['expiresInSeconds', 'sharePath'])
        self.assertEqual(answer['expiresInSeconds'], 1800)
        return answer['sharePath']


class ARoute(RouteShareCase):
    def test_a_route_is_shared_as_its_gpx_and_its_flight_plan(self):
        path = self.made({'name': 'ARIEL', 'gpx': GPX, 'fpl': FPL})
        page = self.client.get(path)
        self.assertEqual(page.status_code, 200)
        html = page.get_data(as_text=True)
        # The page a route has always had, to the letter.
        self.assertIn('<title>ARIEL — route</title>', html)
        self.assertIn(f'''  <h1>ARIEL</h1>
  <p class="sub">Download a route file, then import it into ForeFlight.</p>
  <a class="btn gpx" href="{path}/route.gpx" download>Download GPX (recommended)</a>
  <a class="btn fpl" href="{path}/route.fpl" download>Download Garmin .fpl</a>
  <p class="sub">To import on the iPad:</p>
  <ol>
    <li>Tap a download above.</li>
    <li>Open the file (Files app or the download banner).</li>
    <li>Share &rarr; <b>ForeFlight</b> (or &ldquo;Copy to ForeFlight&rdquo;).</li>
    <li>Find the route under <b>Flights</b>; the waypoints load into <b>User Waypoints</b>.</li>
  </ol>
  <p class="sub" style="font-size:.75rem">This link expires in 30 minutes.</p>''', html)

        gpx = self.client.get(f'{path}/route.gpx')
        self.assertEqual(gpx.get_data(as_text=True), GPX)
        self.assertEqual(gpx.mimetype, 'application/gpx+xml')
        self.assertIn('ARIEL.gpx', gpx.headers['Content-Disposition'])
        fpl = self.client.get(f'{path}/route.fpl')
        self.assertEqual(fpl.status_code, 200)
        self.assertEqual(fpl.get_data(as_text=True), FPL)
        self.assertIn('ARIEL.fpl', fpl.headers['Content-Disposition'])

    def test_what_is_not_a_route_is_refused_as_it_always_was(self):
        for body in (
            {'name': 'X', 'fpl': FPL},                    # no GPX
            {'name': 'X', 'gpx': '', 'fpl': FPL},
            {'name': 'X', 'gpx': 7, 'fpl': FPL},
            {'name': 'X', 'gpx': GPX, 'fpl': ''},         # a flight plan given, and empty
            {'name': 'X', 'gpx': GPX, 'fpl': 7},
            {'name': 'X', 'gpx': GPX, 'fpl': [FPL]},
            {},
        ):
            self.assertEqual(self.share(body).status_code, 400, body)

    def test_a_token_is_needed_to_make_a_link_and_none_to_use_it(self):
        self.assertEqual(self.share({'name': 'X', 'gpx': GPX, 'fpl': FPL}, head={}).status_code, 401)
        self.assertEqual(self.share({'name': 'X', 'gpx': SET_GPX}, head={}).status_code, 401)
        path = self.made({'name': 'X', 'gpx': SET_GPX})
        self.assertEqual(self.client.get(path).status_code, 200)


class ARouteSet(RouteShareCase):
    def test_a_set_is_shared_as_its_one_gpx_and_no_flight_plan(self):
        path = self.made({'name': '260818 Multi', 'gpx': SET_GPX})
        page = self.client.get(path)
        self.assertEqual(page.status_code, 200)
        self.assertEqual(page.headers['Cache-Control'], 'no-store')
        html = page.get_data(as_text=True)
        self.assertIn('<title>260818 Multi — routes</title>', html)
        self.assertIn('<h1>260818 Multi</h1>', html)
        self.assertIn('Every route of the set is in the one GPX file.', html)
        self.assertIn(f'<a class="btn gpx" href="{path}/route.gpx" download>Download GPX</a>', html)
        # Nothing on the page offers or speaks of a flight plan, or of where one route lands.
        body = html.split('</style>')[1]
        self.assertNotIn('fpl', body)
        self.assertNotIn('Flights', body)
        self.assertEqual(body.count('<a '), 1)

        gpx = self.client.get(f'{path}/route.gpx')
        self.assertEqual(gpx.status_code, 200)
        self.assertEqual(gpx.get_data(as_text=True), SET_GPX)
        self.assertEqual(gpx.mimetype, 'application/gpx+xml')
        self.assertIn('attachment', gpx.headers['Content-Disposition'])
        self.assertIn('260818_Multi.gpx', gpx.headers['Content-Disposition'])

        fpl = self.client.get(f'{path}/route.fpl')
        self.assertEqual(fpl.status_code, 404)
        self.assertEqual(fpl.headers['Cache-Control'], 'no-store')
        self.assertEqual(fpl.get_json(), {'error': 'This link has no .fpl file'})

    def test_a_null_flight_plan_is_none(self):
        path = self.made({'name': 'S', 'gpx': SET_GPX, 'fpl': None})
        self.assertNotIn('route.fpl', self.client.get(path).get_data(as_text=True))
        self.assertEqual(self.client.get(f'{path}/route.fpl').status_code, 404)

    def test_a_set_s_name_is_escaped_on_its_page(self):
        path = self.made({'name': '<script>alert(1)</script> & "x"', 'gpx': SET_GPX})
        html = self.client.get(path).get_data(as_text=True)
        self.assertNotIn('<script>alert(1)</script>', html)
        self.assertIn('&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;x&quot;', html)

    def test_a_set_with_no_name_is_called_route(self):
        path = self.made({'gpx': SET_GPX})
        self.assertIn('<h1>Route</h1>', self.client.get(path).get_data(as_text=True))
        self.assertIn('Route.gpx', self.client.get(f'{path}/route.gpx').headers['Content-Disposition'])

    def test_a_set_too_large_is_refused(self):
        big = '<gpx>' + 'x' * (512 * 1024) + '</gpx>'
        self.assertEqual(self.share({'name': 'BIG', 'gpx': big}).status_code, 413)
        # As large as a route's may be, and no more.
        fits = '<gpx>' + 'x' * (512 * 1024 - 11) + '</gpx>'
        self.assertEqual(len(fits.encode()), 512 * 1024)
        self.made({'name': 'FITS', 'gpx': fits})

    def test_a_link_that_is_gone_says_so(self):
        path = self.made({'name': 'S', 'gpx': SET_GPX})
        route_share_routes._store.clear()
        self.assertEqual(self.client.get(path).status_code, 410)
        self.assertEqual(self.client.get(f'{path}/route.gpx').status_code, 410)
        self.assertEqual(self.client.get(f'{path}/route.fpl').status_code, 410)
        self.assertEqual(self.client.get(f'{path}/route.kml').status_code, 404)


class ARouteSetAFileEachRoute(RouteShareCase):
    def test_a_set_is_shared_as_a_file_for_each_route_and_the_one_file_as_an_extra(self):
        path = self.made({'name': '260818 Multi', 'gpx': SET_GPX, 'routes': ROUTES})
        page = self.client.get(path)
        self.assertEqual(page.status_code, 200)
        self.assertEqual(page.headers['Cache-Control'], 'no-store')
        html = page.get_data(as_text=True)
        self.assertIn('<title>260818 Multi — routes</title>', html)
        self.assertIn(f'''  <h1>260818 Multi</h1>
  <p class="sub">A GPX file for each of the 2 routes. Import each into ForeFlight: each comes in as a flight plan of its own.</p>
  <a class="btn gpx" href="{path}/routes/1.gpx" download>ARIEL</a>
  <a class="btn gpx" href="{path}/routes/2.gpx" download>BEEMIN</a>
  <p class="sub">To import on the iPad:</p>
  <ol>
    <li>Tap a route above.</li>
    <li>Open the file (Files app or the download banner).</li>
    <li>Share &rarr; <b>ForeFlight</b> (or &ldquo;Copy to ForeFlight&rdquo;).</li>
    <li>Do the same for the next route.</li>
  </ol>
  <p class="sub">For other apps, every route in one file. ForeFlight joins the routes of one file into one flight plan, with a straight line from each route&rsquo;s end to the next route&rsquo;s start, so send it the routes above one at a time.</p>
  <a class="btn fpl" href="{path}/route.gpx" download>All 2 routes in one GPX</a>
  <p class="sub" style="font-size:.75rem">This link expires in 30 minutes.</p>''', html)

        for number, (name, gpx) in enumerate((('ARIEL', ARIEL_GPX), ('BEEMIN', BEEMIN_GPX)), start=1):
            served = self.client.get(f'{path}/routes/{number}.gpx')
            self.assertEqual(served.status_code, 200)
            self.assertEqual(served.headers['Cache-Control'], 'no-store')
            self.assertEqual(served.get_data(as_text=True), gpx)
            self.assertEqual(served.mimetype, 'application/gpx+xml')
            self.assertIn('attachment', served.headers['Content-Disposition'])
            self.assertIn(f'{name}.gpx', served.headers['Content-Disposition'])

        # The one file is still there, named for the set; no flight plan, and no route past the last.
        whole = self.client.get(f'{path}/route.gpx')
        self.assertEqual(whole.get_data(as_text=True), SET_GPX)
        self.assertIn('260818_Multi.gpx', whole.headers['Content-Disposition'])
        self.assertEqual(self.client.get(f'{path}/route.fpl').status_code, 404)
        for missing in ('0', '3', '-1', 'x'):
            answer = self.client.get(f'{path}/routes/{missing}.gpx')
            self.assertEqual(answer.status_code, 404, missing)

    def test_a_route_s_name_is_escaped_on_the_page_and_made_a_file_name(self):
        routes = [{'name': '<b>A&B</b> "x"', 'gpx': ARIEL_GPX}, {'name': '', 'gpx': BEEMIN_GPX}]
        path = self.made({'name': 'S', 'gpx': SET_GPX, 'routes': routes})
        html = self.client.get(path).get_data(as_text=True)
        self.assertNotIn('<b>A&B</b>', html)
        self.assertIn('>&lt;b&gt;A&amp;B&lt;/b&gt; &quot;x&quot;</a>', html)
        # A route with no name is called by its place in the set.
        self.assertIn(f'href="{path}/routes/2.gpx" download>Route 2</a>', html)
        self.assertIn('_b_A_B_b_x_.gpx', self.client.get(f'{path}/routes/1.gpx').headers['Content-Disposition'])
        self.assertIn('Route_2.gpx', self.client.get(f'{path}/routes/2.gpx').headers['Content-Disposition'])

    def test_a_set_of_one_route_says_route(self):
        path = self.made({'name': 'ONE', 'gpx': ARIEL_GPX, 'routes': ROUTES[:1]})
        html = self.client.get(path).get_data(as_text=True)
        self.assertIn('A GPX file for the one route.', html)
        self.assertIn('All 1 route in one GPX', html)

    def test_what_is_not_a_list_of_route_files_is_refused(self):
        for routes in (
            [],                                            # a list of nothing
            'ARIEL',
            {'name': 'ARIEL', 'gpx': ARIEL_GPX},
            [ARIEL_GPX],
            [{'name': 'ARIEL'}],                           # no file
            [{'name': 'ARIEL', 'gpx': ''}],
            [{'name': 'ARIEL', 'gpx': 7}],
            [{'name': 7, 'gpx': ARIEL_GPX}],
            ROUTES + [None],
        ):
            self.assertEqual(self.share({'name': 'S', 'gpx': SET_GPX, 'routes': routes}).status_code, 400, routes)
        # The files of a set come with its one file, and a route's flight plan never with them.
        self.assertEqual(self.share({'name': 'S', 'routes': ROUTES}).status_code, 400)
        self.assertEqual(self.share({'name': 'S', 'gpx': SET_GPX, 'routes': ROUTES, 'fpl': FPL}).status_code, 400)
        # Null is none, as for a flight plan.
        path = self.made({'name': 'S', 'gpx': SET_GPX, 'routes': None})
        self.assertNotIn('/routes/', self.client.get(path).get_data(as_text=True))

    def test_too_many_routes_or_too_large_a_file_is_refused(self):
        many = [{'name': f'R{n}', 'gpx': ARIEL_GPX} for n in range(101)]
        self.assertEqual(self.share({'name': 'S', 'gpx': SET_GPX, 'routes': many}).status_code, 413)
        self.made({'name': 'S', 'gpx': SET_GPX, 'routes': many[:100]})
        big = '<gpx>' + 'x' * (512 * 1024) + '</gpx>'
        self.assertEqual(self.share({'name': 'S', 'gpx': SET_GPX, 'routes': [{'name': 'BIG', 'gpx': big}]}).status_code, 413)
        # A route's file may be as large as a route's always could, beside a set's file as large.
        fits = '<gpx>' + 'x' * (512 * 1024 - 11) + '</gpx>'
        self.made({'name': 'S', 'gpx': fits, 'routes': [{'name': 'A', 'gpx': fits}, {'name': 'B', 'gpx': fits}]})
        # A link holds at most 2 MB, whatever each file is.
        four = [{'name': f'R{n}', 'gpx': fits} for n in range(4)]
        self.assertEqual(self.share({'name': 'S', 'gpx': SET_GPX, 'routes': four}).status_code, 413)

    def test_a_link_that_is_gone_says_so_for_a_route_s_file_too(self):
        path = self.made({'name': 'S', 'gpx': SET_GPX, 'routes': ROUTES})
        route_share_routes._store.clear()
        self.assertEqual(self.client.get(f'{path}/routes/1.gpx').status_code, 410)


class TheStore(unittest.TestCase):
    def test_a_share_with_no_flight_plan_is_kept_and_counted_by_its_gpx(self):
        store = RouteShareStore(max_entry_bytes=10, max_total_bytes=20)
        token = store.create('S', b'12345678')
        share = store.get(token)
        self.assertEqual((share.name, share.gpx, share.fpl), ('S', b'12345678', None))
        with self.assertRaises(ValueError):
            store.create('S', b'12345678901')
        # Two fit the total; a third puts the oldest out.
        second = store.create('T', b'1234567890')
        self.assertIsNotNone(store.get(token))
        third = store.create('U', b'123')
        self.assertIsNone(store.get(token))
        self.assertIsNotNone(store.get(second))
        self.assertIsNotNone(store.get(third))

    def test_a_route_s_share_is_what_it_was(self):
        store = RouteShareStore()
        share = store.get(store.create('R', b'gpx', b'fpl'))
        self.assertEqual((share.name, share.gpx, share.fpl, share.routes), ('R', b'gpx', b'fpl', ()))

    def test_a_set_s_route_files_are_kept_and_counted(self):
        store = RouteShareStore(max_entry_bytes=10, max_total_bytes=20)
        token = store.create('S', b'1234', routes=[('A', b'12'), ('B', b'345')])
        share = store.get(token)
        self.assertEqual((share.gpx, share.fpl, share.routes), (b'1234', None, (('A', b'12'), ('B', b'345'))))
        with self.assertRaises(ValueError):
            store.create('S', b'1234', routes=[('A', b'12'), ('B', b'34567')])


if __name__ == '__main__':
    unittest.main()
