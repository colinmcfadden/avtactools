"""Imported map layers (docs/MAP_LAYERS.md): an MBTiles, a GeoTIFF or a georeferenced PDF made into an MBTiles of our own, kept by
hash in the Library and in packs, and its tiles served by signed link."""

import hashlib
import io
import json
import math
import os
import shutil
import sqlite3
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

BACKEND_DIR = Path(__file__).resolve().parents[1]
TESTS_DIR = Path(__file__).resolve().parent
for folder in (BACKEND_DIR, TESTS_DIR):
    if str(folder) not in sys.path:
        sys.path.insert(0, str(folder))

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402

import entitlements  # noqa: E402
import map_layer_samples as samples  # noqa: E402
from auth_harness import NativeAuthCase  # noqa: E402
from document_samples import encrypted, pdf_with  # noqa: E402
import requests  # noqa: E402

import storage  # noqa: E402
from fake_s3 import FakeS3  # noqa: E402
from maplayers import access, convert, core, files, jobs, mbtiles, pmtiles_file, serve  # noqa: E402
from maplayers.core import MapLayerError  # noqa: E402
from models import MissionPackItem, SavedMapLayer, User, db  # noqa: E402
from routes.map_layer_routes import complete, map_layers_bp  # noqa: E402
from routes.storage_routes import storage_bp  # noqa: E402
from routes.sync_routes import sync_bp  # noqa: E402
from test_packs import PackCase  # noqa: E402

SECRET = 'test-only-secret-that-is-over-32-bytes'
REPO = BACKEND_DIR.parent
# The sample map's middle, 742000 E and 3848500 N in zone 16: (lat, lon).
MIDDLE = (34.74997, -84.35634)


class Folder:
    def make_folder(self):
        self.folder = tempfile.mkdtemp(prefix='ezpz-map-layers-test-')
        self.addCleanup(shutil.rmtree, self.folder, True)
        return self.folder

    def path(self, name):
        return os.path.join(self.folder, name)

    def make(self, kind, source, name='TEST'):
        return convert.make(kind, source, self.path(f'{os.path.basename(source)}.out.mbtiles'), self.folder, name)

    def refused(self, kind, source):
        with self.assertRaises(MapLayerError) as raised:
            self.make(kind, source)
        return raised.exception


def tiles_of(path):
    db = sqlite3.connect(path)
    try:
        rows = {(z, x, (1 << z) - 1 - row): bytes(data) for z, x, row, data in
                db.execute('SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles')}
        meta = dict(db.execute('SELECT name, value FROM metadata'))
    finally:
        db.close()
    return rows, meta


def lat_lon_tile(lat, lon, z):
    return int(mbtiles.tile_x(lon, z)), int(mbtiles.tile_y(lat, z))


# -- What an upload is --------------------------------------------------------------------------------------------------------

class KindTests(unittest.TestCase):
    def test_a_file_is_read_by_its_first_bytes(self):
        for head, kind in ((b'SQLite format 3\x00' + bytes(100), 'mbtiles'), (b'II*\x00' + bytes(8), 'geotiff'),
                           (b'MM\x00*' + bytes(8), 'geotiff'), (b'II+\x00' + bytes(8), 'geotiff'),
                           (b'%PDF-1.7\n', 'pdf'), (b'   %PDF-1.4', 'pdf'), (b'\x89PNG\r\n\x1a\n', None), (b'<kml>', None)):
            with self.subTest(kind=kind, head=head[:8]):
                self.assertEqual(core.kind_of(head), kind)

    def test_names(self):
        self.assertEqual(core.default_name('C:\\maps\\Ellijay 1-50k.pdf'), 'ELLIJAY 1-50K')
        self.assertEqual(core.default_name('.mbtiles'), '.MBTILES')
        self.assertEqual(core.default_name(''), 'MAP LAYER')
        self.assertIsNone(core.clean_name('  '))
        self.assertIsNone(core.clean_name('x' * 101))
        self.assertIsNone(core.clean_name('A\nB'))
        self.assertEqual(core.clean_name('  HAWK  '), 'HAWK')

    def test_a_description_is_checked(self):
        good = {'sha256': 'a' * 64, 'bytes': 10, 'format': 'png', 'minzoom': 3, 'maxzoom': 14,
                'bounds': [-84.4, 34.7, -84.3, 34.8], 'count': 4}
        self.assertEqual(core.check_tiles({**good, 'extra': 1}), good)
        # The tiles' size is kept where it is said (made since 2026-12-06), and a description from before it still holds.
        self.assertEqual(core.check_tiles({**good, 'tile_px': 512}), {**good, 'tile_px': 512})
        for bad in ({'sha256': 'x'}, {'format': 'pbf'}, {'minzoom': 15}, {'bounds': [0, 0, 0, 0]}, {'count': 0},
                    {'bounds': [-84.3, 34.7, -84.4, 34.8]}, {'bytes': True},
                    {'tile_px': 32}, {'tile_px': 2048}, {'tile_px': 256.0}, {'tile_px': True}, {'tile_px': '256'}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                core.check_tiles({**good, **bad})


# -- GeoTIFF -------------------------------------------------------------------------------------------------------------------

class GeoTiffTests(Folder, unittest.TestCase):
    def setUp(self):
        self.make_folder()

    def test_a_utm_picture_is_tiled_where_it_is_at_its_own_detail(self):
        made = self.make('geotiff', samples.geotiff(self.path('map.tif')))
        # 10 m a pixel at 34.75° N is 12.2 Mercator metres: level 14 (9.55) is the first as fine.
        self.assertEqual(made['maxzoom'], 14)
        west, south, east, north = made['bounds']
        # The picture, 740000-744000 E and 3847000-3850000 N in zone 16, is about 84.3786-84.3341 W and 34.7360-34.7640 N.
        self.assertTrue(west <= -84.3786 and east >= -84.3341 and south <= 34.7360 and north >= 34.7640, made['bounds'])
        self.assertTrue(west > -84.40 and east < -84.31 and south > 34.72 and north < 34.78, made['bounds'])
        rows, meta = tiles_of(self.path('map.tif.out.mbtiles'))
        self.assertEqual((meta['format'], meta['type'], meta['scheme'], meta['maxzoom']), ('png', 'overlay', 'tms', '14'))
        self.assertEqual(made['count'], len(rows))
        self.assertEqual(made['tile_px'], 256)
        self.assertEqual(made['sha256'], hashlib.sha256(Path(self.path('map.tif.out.mbtiles')).read_bytes()).hexdigest())
        # Lower levels down to the one where the whole picture is one tile.
        self.assertEqual(len([key for key in rows if key[0] == made['minzoom']]), 1)

        # The colour at the picture's middle (742000 E, 3848500 N) is where its middle is: red half up, green half up.
        lat, lon = MIDDLE
        x, y = lat_lon_tile(lat, lon, 14)
        tile = Image.open(io.BytesIO(rows[(14, x, y)])).convert('RGBA')
        px = int((mbtiles.tile_x(lon, 14) - x) * 256)
        py = int((mbtiles.tile_y(lat, 14) - y) * 256)
        r, g, b, a = tile.getpixel((px, py))
        self.assertEqual(a, 255)
        self.assertLess(abs(r - 128), 20)
        self.assertLess(abs(g - 128), 20)

    def test_outside_the_picture_is_transparent_and_an_opaque_tile_is_jpeg(self):
        made = self.make('geotiff', samples.geotiff(self.path('map.tif')))
        rows, _meta = tiles_of(self.path('map.tif.out.mbtiles'))
        top = [data for (z, _x, _y), data in rows.items() if z == made['maxzoom']]
        self.assertTrue(any(data[:3] == b'\xff\xd8\xff' for data in top))      # inside: every pixel opaque
        edge = [Image.open(io.BytesIO(d)).convert('RGBA') for d in top if d[:4] == b'\x89PNG']
        self.assertTrue(edge and all(image.getextrema()[3][0] == 0 for image in edge))

    def test_nodata_is_transparent(self):
        data = samples.picture()
        data[:, :, :100] = 0
        made = self.make('geotiff', samples.geotiff(self.path('map.tif'), data=data, nodata=0))
        rows, _meta = tiles_of(self.path('map.tif.out.mbtiles'))
        lat, lon = 34.7498, -84.3732                          # 740500 E, 3848500 N: in the western quarter, all nodata
        x, y = lat_lon_tile(lat, lon, 14)
        tile = rows.get((14, x, y))
        if tile is not None:
            image = Image.open(io.BytesIO(tile)).convert('RGBA')
            px = int((mbtiles.tile_x(lon, 14) - x) * 256)
            py = int((mbtiles.tile_y(lat, 14) - y) * 256)
            self.assertEqual(image.getpixel((px, py))[3], 0)
        self.assertEqual(made['maxzoom'], 14)

    def test_a_paletted_picture_keeps_its_colours(self):
        data = np.full((1, 300, 400), 7, dtype=np.uint8)
        colormap = {i: (0, 0, 0, 255) for i in range(256)}
        colormap[7] = (10, 120, 250, 255)
        self.make('geotiff', samples.geotiff(self.path('map.tif'), data=data, colormap=colormap))
        rows, _meta = tiles_of(self.path('map.tif.out.mbtiles'))
        x, y = lat_lon_tile(*MIDDLE, 14)
        tile = rows[(14, x, y)]
        r, g, b, a = Image.open(io.BytesIO(tile)).convert('RGBA').getpixel((128, 128))
        # An opaque tile is kept as JPEG, which moves a colour by a step or two.
        self.assertEqual(a, 255)
        for got, want in zip((r, g, b), (10, 120, 250)):
            self.assertLess(abs(got - want), 4, (r, g, b))

    def test_a_tiff_with_no_georeferencing_is_refused(self):
        error = self.refused('geotiff', samples.geotiff(self.path('plain.tif'), crs=None,
                                                         transform=__import__('rasterio').transform.Affine.identity()))
        self.assertEqual(error.code, 'not_georeferenced')
        self.assertIn('not georeferenced', str(error))

    def test_heights_are_not_a_picture(self):
        data = np.random.rand(1, 50, 50).astype(np.float32) * 300
        error = self.refused('geotiff', samples.geotiff(self.path('dem.tif'), data=data, dtype='float32'))
        self.assertEqual(error.code, 'not_a_picture')

    def test_five_bands_are_refused(self):
        error = self.refused('geotiff', samples.geotiff(self.path('five.tif'), data=np.zeros((5, 20, 20), dtype=np.uint8)))
        self.assertEqual(error.code, 'not_a_picture')

    def test_a_file_that_is_not_a_tiff_is_refused(self):
        Path(self.path('x.tif')).write_bytes(b'II*\x00' + os.urandom(2000))
        self.assertEqual(self.refused('geotiff', self.path('x.tif')).code, 'unreadable')


# -- Georeferenced PDF ---------------------------------------------------------------------------------------------------------

class GeoPdfTests(Folder, unittest.TestCase):
    def setUp(self):
        self.make_folder()

    def placed(self, encoding):
        """The page as rendered and placed: its transform, CRS and alpha."""
        import rasterio

        from maplayers import geopdf
        geopdf.render(samples.geopdf(self.path(f'map-{encoding}.pdf'), encoding), self.path('page.tif'))
        with rasterio.open(self.path('page.tif')) as page:
            return page.transform, page.crs, page.read(4), page.width, page.height

    def test_both_encodings_put_the_neatline_where_it_is(self):
        for encoding in ('ISO32000', 'OGC_BP'):
            with self.subTest(encoding=encoding):
                transform, crs, alpha, width, height = self.placed(encoding)
                self.assertEqual(crs.to_epsg(), 32616)
                inverse = ~transform
                for x, y in samples.NEATLINE:
                    col, row = inverse * (x, y)
                    self.assertTrue(0 <= col <= width and 0 <= row <= height, (encoding, x, y, col, row))
                # The map's 10 m pixels were laid on the page at 150 dpi; rendered at 300, a pixel is 5 m.
                self.assertLess(abs(transform.a - 5) / 5, 0.01, transform)
                self.assertLess(abs(-transform.e - 5) / 5, 0.01, transform)
                # Inside the neatline the map; outside it (the collar) nothing.
                col, row = inverse * (742000, 3848500)
                self.assertEqual(alpha[int(row), int(col)], 255)
                col, row = inverse * (740200, 3849800)
                if 0 <= col < width and 0 <= row < height:
                    self.assertEqual(alpha[int(row), int(col)], 0)

    def test_both_encodings_make_the_same_layer(self):
        iso = self.make('pdf', samples.geopdf(self.path('iso.pdf'), 'ISO32000'))
        ogc = self.make('pdf', samples.geopdf(self.path('ogc.pdf'), 'OGC_BP'))
        self.assertEqual((iso['maxzoom'], iso['bounds']), (ogc['maxzoom'], ogc['bounds']))
        west, south, east, north = iso['bounds']
        # The neatline, 740500-743500 E and 3847500-3849500 N in zone 16, is about 84.3730-84.3397 W and 34.7413-34.7586 N.
        self.assertTrue(west <= -84.3730 and east >= -84.3397 and south <= 34.7413 and north >= 34.7586, iso['bounds'])
        self.assertTrue(west > -84.40 and east < -84.31 and south > 34.72 and north < 34.78, iso['bounds'])

    def test_a_pdf_with_no_georeferencing_is_a_document(self):
        Path(self.path('opord.pdf')).write_bytes(pdf_with('OPORD 24-03', 'Annex C'))
        error = self.refused('pdf', self.path('opord.pdf'))
        self.assertEqual(error.code, 'not_georeferenced')
        self.assertIn('document', str(error))

    def test_a_pdf_behind_a_password_is_refused(self):
        Path(self.path('locked.pdf')).write_bytes(encrypted(pdf_with('MAP'), 'secret'))
        self.assertEqual(self.refused('pdf', self.path('locked.pdf')).code, 'encrypted')

    def test_a_damaged_pdf_is_refused(self):
        Path(self.path('broken.pdf')).write_bytes(b'%PDF-1.7\n' + os.urandom(3000))
        self.assertIn(self.refused('pdf', self.path('broken.pdf')).code, ('unreadable', 'not_georeferenced'))

    def test_a_projection_from_its_codes(self):
        from maplayers import geopdf

        def crs(**fields):
            return geopdf._lgi_crs({f'/{k}': v for k, v in fields.items()})

        self.assertEqual(crs(ProjectionType='UT', Datum='WGE', Zone='16', Hemisphere='N').to_epsg(), 32616)
        self.assertEqual(crs(ProjectionType='UT', Datum='WGE', Zone='55', Hemisphere='S').to_epsg(), 32755)
        self.assertEqual(crs(ProjectionType='UT', Datum='NAR-C', Zone='17').to_epsg(), 26917)
        self.assertEqual(crs(ProjectionType='UT', Datum='NAS-C', Zone='17').to_epsg(), 26717)
        self.assertEqual(crs(ProjectionType='GEOGRAPHIC', Datum='WGE').to_epsg(), 4326)
        tm = crs(ProjectionType='TC', Datum='WGE', CentralMeridian='-84', ScaleFactor='0.9999', FalseEasting='500000')
        self.assertIn('Transverse Mercator', tm.to_wkt())
        for bad in (dict(ProjectionType='UT', Datum='XYZ', Zone='16'), dict(ProjectionType='PG', Datum='WGE'),
                    dict(ProjectionType='UT', Datum='WGE', Zone='99'), dict(ProjectionType='TC', Datum='WGE', Units='FT')):
            with self.subTest(bad=bad), self.assertRaises(MapLayerError):
                crs(**bad)


# -- MBTiles -------------------------------------------------------------------------------------------------------------------

class MbtilesTests(Folder, unittest.TestCase):
    def setUp(self):
        self.make_folder()

    def test_its_tiles_are_copied_and_lower_levels_made(self):
        source = samples.ellijay_tiles(14)
        made = self.make('mbtiles', samples.mbtiles(self.path('in.mbtiles'), source))
        rows, meta = tiles_of(self.path('in.mbtiles.out.mbtiles'))
        for (z, x, row), data in source.items():
            self.assertEqual(rows[(z, x, (1 << z) - 1 - row)], data)
        # Lower levels down to the one where the four are one tile.
        self.assertEqual(made['maxzoom'], 14)
        self.assertLessEqual(made['minzoom'], 13)
        self.assertEqual(len([key for key in rows if key[0] == made['minzoom']]), 1)
        self.assertEqual(len([key for key in rows if key[0] == made['minzoom'] + 1]), 2 if made['minzoom'] < 13 else 4)
        self.assertEqual(meta['minzoom'], str(made['minzoom']))

    def test_the_tiles_size_is_said_and_kept_through_the_lower_levels(self):
        made = self.make('mbtiles', samples.mbtiles(self.path('in.mbtiles'), samples.ellijay_tiles(14)))
        self.assertEqual(made['tile_px'], 256)
        large = {key: samples.tile_png(size=512) for key in samples.ellijay_tiles(14)}
        made = self.make('mbtiles', samples.mbtiles(self.path('large.mbtiles'), large))
        self.assertEqual(made['tile_px'], 512)
        rows, _meta = tiles_of(self.path('large.mbtiles.out.mbtiles'))
        self.assertEqual({Image.open(io.BytesIO(data)).size for data in rows.values()}, {(512, 512)})

    def test_rows_counted_from_the_north_are_read_as_such(self):
        source = samples.ellijay_tiles(14)
        flipped = {(z, x, (1 << z) - 1 - row): data for (z, x, row), data in source.items()}
        tms = self.make('mbtiles', samples.mbtiles(self.path('tms.mbtiles'), source))
        xyz = self.make('mbtiles', samples.mbtiles(self.path('xyz.mbtiles'), flipped, {'name': 'X', 'format': 'png', 'scheme': 'xyz'}))
        self.assertEqual(tms['bounds'], xyz['bounds'])
        self.assertTrue(34.6 < tms['bounds'][1] < 34.8)

    def test_tiles_behind_a_view_are_read(self):
        made = self.make('mbtiles', samples.mbtiles(self.path('view.mbtiles'), samples.ellijay_tiles(14), view=True))
        self.assertEqual(made['maxzoom'], 14)

    def test_what_is_not_a_picture_is_passed_over(self):
        tiles = samples.ellijay_tiles(14)
        z, x, row = next(iter(tiles))
        tiles[(z, x + 5, row)] = b'<html><script>alert(1)</script></html>'
        tiles[(z, x + 6, row)] = b'\x89PNG\r\n\x1a\n' + b'garbage'
        tiles[(30, 0, 0)] = samples.tile_png()                              # a level no map has
        tiles[(3, 99, 0)] = samples.tile_png()                              # a column outside its level
        tiles[(z, x + 7, row)] = samples.tile_png(size=100)                 # not a tile's size
        made = self.make('mbtiles', samples.mbtiles(self.path('junk.mbtiles'), tiles))
        rows, _meta = tiles_of(self.path('junk.mbtiles.out.mbtiles'))
        self.assertEqual(len([k for k in rows if k[0] == 14]), 4)
        self.assertEqual(made['maxzoom'], 14)

    def test_jpeg_tiles_say_so_and_mixed_ones_say_png(self):
        tiles = {key: samples.tile_jpeg() for key in samples.ellijay_tiles(14)}
        made = self.make('mbtiles', samples.mbtiles(self.path('jpeg.mbtiles'), tiles))
        rows, meta = tiles_of(self.path('jpeg.mbtiles.out.mbtiles'))
        self.assertEqual(rows[next(k for k in rows if k[0] == 14)][:3], b'\xff\xd8\xff')
        self.assertIn(made['format'], ('jpg', 'png'))           # the level made below is JPEG where opaque
        self.assertEqual(meta['format'], made['format'])

    def test_vector_tiles_are_refused_in_words(self):
        error = self.refused('mbtiles', samples.mbtiles(self.path('vector.mbtiles'), {(0, 0, 0): b'\x1f\x8b\x08\x00' + bytes(20)},
                                                         {'name': 'V', 'format': 'pbf'}))
        self.assertEqual(error.code, 'vector_tiles')
        self.assertIn('vector tiles', str(error))
        error = self.refused('mbtiles', samples.mbtiles(self.path('vector2.mbtiles'), {(0, 0, 0): b'\x1f\x8b\x08\x00' + bytes(20)}))
        self.assertEqual(error.code, 'vector_tiles')

    def test_a_sqlite_file_that_is_not_an_mbtiles_is_refused(self):
        lps = REPO / 'contracts' / 'fixtures' / 'sqlite' / 'local-points.lps'
        self.assertEqual(self.refused('mbtiles', str(lps)).code, 'not_mbtiles')

    def test_a_damaged_file_is_refused(self):
        source = samples.mbtiles(self.path('cut.mbtiles'), samples.ellijay_tiles(14))
        data = Path(source).read_bytes()
        Path(source).write_bytes(data[:len(data) // 2] + bytes(len(data) // 2))
        self.assertIn(self.refused('mbtiles', source).code, ('unreadable', 'empty', 'not_mbtiles'))

    def test_a_view_that_never_ends_is_stopped(self):
        path = samples.mbtiles(self.path('spin.mbtiles'), samples.ellijay_tiles(14))
        db = sqlite3.connect(path)
        db.execute('DROP TABLE tiles')
        db.execute('CREATE VIEW tiles AS WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) '
                   'SELECT 0 AS zoom_level, 0 AS tile_column, 0 AS tile_row, NULL AS tile_data FROM n')
        db.commit()
        db.close()
        with patch('maplayers.mbtiles._QUERY_BUDGET_S', 1):
            started = time.monotonic()
            error = self.refused('mbtiles', path)
        self.assertLess(time.monotonic() - started, 30)
        self.assertEqual(error.code, 'unreadable')


class ProcessTests(Folder, unittest.TestCase):
    def test_the_conversion_runs_in_a_process_of_its_own_and_answers_in_a_file(self):
        self.make_folder()
        source = samples.geotiff(self.path('map.tif'))
        result = jobs.subprocess.run([sys.executable, '-m', 'maplayers.convert', 'geotiff', source, self.path('out.mbtiles'),
                                      self.folder, 'TEST'], cwd=str(BACKEND_DIR), capture_output=True, timeout=300)
        self.assertEqual(result.returncode, 0, result.stderr.decode()[-2000:])
        answer = json.loads(Path(self.path('result.json')).read_text())
        self.assertTrue(answer['ok'])
        self.assertEqual(core.check_tiles(answer['tiles'])['maxzoom'], 14)
        self.assertTrue(json.loads(Path(self.path('progress.json')).read_text())['stage'])

    def test_a_refusal_comes_back_in_words(self):
        self.make_folder()
        Path(self.path('x.pdf')).write_bytes(pdf_with('NOT A MAP'))
        result = jobs.subprocess.run([sys.executable, '-m', 'maplayers.convert', 'pdf', self.path('x.pdf'), self.path('o.mbtiles'),
                                      self.folder, 'TEST'], cwd=str(BACKEND_DIR), capture_output=True, timeout=300)
        self.assertEqual(result.returncode, 1)
        answer = json.loads(Path(self.path('result.json')).read_text())
        self.assertEqual((answer['ok'], answer['code']), (False, 'not_georeferenced'))
        self.assertFalse(os.path.exists(self.path('o.mbtiles')))


# -- Signed links ---------------------------------------------------------------------------------------------------------------

class TokenTests(unittest.TestCase):
    def test_a_token_names_its_file_and_ends(self):
        digest = 'ab' * 32
        now = 1_800_000_000
        value, ends = serve.token(SECRET, digest, 7, now=now)
        self.assertTrue(serve.check(SECRET, digest, value, now=now))
        self.assertTrue(6 * 3600 <= ends - now <= 12 * 3600)
        self.assertEqual(serve.token(SECRET, digest, 7, now=now + 3000)[0], value)       # the same all through a window
        self.assertFalse(serve.check(SECRET, digest, value, now=ends))
        self.assertFalse(serve.check(SECRET, 'cd' * 32, value, now=now))
        self.assertFalse(serve.check('another-secret-that-is-long-enough!!', digest, value, now=now))
        ends_hex, user, signature = value.split('.')
        self.assertFalse(serve.check(SECRET, digest, f'{ends_hex}.8.{signature}', now=now))
        later = format(int(ends_hex, 16) + 6 * 3600, 'x')
        self.assertFalse(serve.check(SECRET, digest, f'{later}.{user}.{signature}', now=now))
        self.assertFalse(serve.check(SECRET, digest, 'nonsense', now=now))


# -- The routes -----------------------------------------------------------------------------------------------------------------

class LayerStore:
    """A store of its own for each test (``MAP_LAYERS_DIR``), small pieces, and jobs run here rather than on a thread. With
    ``in_the_bucket``, the layers' files and uploads are kept in a fake S3 (``tests/fake_s3.py``), ``MAP_LAYERS_DIR`` being scratch:
    every test of the routes runs both ways (docs/STORAGE.md)."""

    in_the_bucket = False

    def use_a_store(self):
        self.store_dir = tempfile.mkdtemp(prefix='ezpz-map-layers-store-')
        self.addCleanup(shutil.rmtree, self.store_dir, True)
        environ = {'MAP_LAYERS_DIR': self.store_dir, 'MAP_LAYERS_RESERVE_GB': '0', 'STORAGE_BACKEND': 'local'}
        self.bucket = None
        if self.in_the_bucket:
            self.bucket = FakeS3(min_part=1).start()
            self.addCleanup(self.bucket.stop)
            environ.update(self.bucket.env())
        storage.reset()
        self.addCleanup(storage.reset)
        for patcher in (patch.dict(os.environ, environ),
                        patch('maplayers.core.CHUNK_BYTES', 64 * 1024), patch('maplayers.jobs._wake', lambda: None),
                        patch('maplayers.jobs.STORAGE_RETRY_S', (0,)), patch('storage.s3.RETRY_AFTER_S', (0, 0, 0))):
            patcher.start()
            self.addCleanup(patcher.stop)
        jobs.reset()
        jobs.configure(self.app, complete)
        self.addCleanup(jobs.reset)
        serve.reset()
        self.addCleanup(serve.reset)
        self.samples = tempfile.mkdtemp(prefix='ezpz-map-layers-samples-')
        self.addCleanup(shutil.rmtree, self.samples, True)

    def sample(self, name, maker, *args, **kwargs):
        return Path(maker(os.path.join(self.samples, name), *args, **kwargs)).read_bytes()

    def kept(self):
        """The MBTiles kept, by name; each has its PMTiles beside it."""
        if self.bucket is not None:
            names = [key[len('maplayers/'):] for key in self.bucket.keys('maplayers/')]
        else:
            names = [name for _folder, _dirs, found in os.walk(os.path.join(self.store_dir, 'files')) for name in found]
        layers = sorted(name for name in names if name.endswith('.mbtiles'))
        self.assertEqual(sorted(name for name in names if name.endswith('.pmtiles')),
                         [name[:-len('.mbtiles')] + '.pmtiles' for name in layers])
        return layers

    def plant(self, name, data=b'x', age_s=0):
        """A file in the layers' store that nothing names (a crash's leftover)."""
        if self.bucket is not None:
            self.bucket.objects[f'maplayers/{name}'] = {'data': data, 'type': None, 'disposition': None,
                                                        'modified': time.time() - age_s, 'etag': '"x"'}
            return
        os.makedirs(os.path.join(self.store_dir, 'files', name[:2]), exist_ok=True)
        path = Path(self.store_dir, 'files', name[:2], name)
        path.write_bytes(data)
        os.utime(path, (time.time() - age_s, time.time() - age_s))

    def get_file(self, link, headers=None):
        """A link's answer as ``(status, bytes, headers)``: under the API's base, or in the bucket, followed there as a browser does."""
        if link.startswith('http'):
            answer = requests.get(link, headers=headers or {})
            return answer.status_code, answer.content, answer.headers
        answer = self.client.get('/api' + link, headers=headers or {})
        if answer.status_code == 302 and answer.headers['Location'].startswith('http'):
            followed = requests.get(answer.headers['Location'], headers=headers or {})
            return followed.status_code, followed.content, followed.headers
        return answer.status_code, answer.data, answer.headers

    def upload(self, head, data, file_name='map.tif', run=True, order=None, **body):
        """Upload ``data`` in pieces (in ``order``), finish it, and run its job. The upload's last status."""
        made = self.client.post('/api/map-layers/uploads', headers=head, json={'file_name': file_name, 'size': len(data), **body})
        self.assertIn(made.status_code, (200, 201), made.get_data(as_text=True))
        upload = made.get_json()
        if upload.get('state') == 'done':
            return upload
        size = upload['chunk_bytes']
        self.assertEqual(upload['direct'], self.bucket is not None)
        for index in order or range(upload['chunks']):
            piece = data[index * size:(index + 1) * size]
            if upload['direct']:
                # Straight to the bucket, as the browser sends it, at a presigned address held to the piece's length.
                links = self.client.post(f"/api/map-layers/uploads/{upload['id']}/parts", headers=head, json={'parts': [index]})
                self.assertEqual(links.status_code, 200, links.get_data(as_text=True))
                put = requests.put(links.get_json()['parts'][str(index)], data=piece)
                self.assertEqual(put.status_code, 200, put.text)
                continue
            put = self.client.put(f"/api/map-layers/uploads/{upload['id']}/chunks/{index}", headers=head, data=piece,
                                  content_type='application/octet-stream')
            self.assertEqual(put.status_code, 200, put.get_data(as_text=True))
        finished = self.client.post(f"/api/map-layers/uploads/{upload['id']}/finish", headers=head)
        if finished.status_code != 202:
            return {'status_code': finished.status_code, **finished.get_json()}
        if run:
            with self.app.app_context():
                jobs.run_queue()
        return self.client.get(f"/api/map-layers/uploads/{upload['id']}", headers=head).get_json()

    def links(self, head, *digests, whole=False):
        response = self.client.post('/api/map-layers/links', headers=head, json={'files': list(digests)})
        self.assertEqual(response.status_code, 200, response.get_data(as_text=True))
        return response.get_json() if whole else response.get_json()['links']

    def tile(self, template, z, x, y):
        return self.client.get('/api' + template.replace('{z}', str(z)).replace('{x}', str(x)).replace('{y}', str(y)))


class LibraryCase(LayerStore, NativeAuthCase):
    extra_blueprints = (map_layers_bp, sync_bp, storage_bp)

    def setUp(self):
        super().setUp()
        self.use_a_store()
        self.make_account()
        self.head = {'Authorization': f'Bearer {self.login()["access_token"]}'}
        self.turn(map_layers=True)

    def turn(self, email='pilot@example.com', **features):
        with self.app.app_context():
            user = User.query.filter_by(email=email).one()
            user.features = features
            db.session.commit()

    def upload_layer(self, data=None, **body):
        data = data or self.sample('map.tif', samples.geotiff)
        status = self.upload(self.head, data, client_uuid=str(uuid.uuid4()), **body)
        self.assertEqual(status['state'], 'done', status)
        return self.client.get(f"/api/map-layers/{status['result']['id']}", headers=self.head).get_json()


class LibraryTests(LibraryCase):
    def test_off_until_it_launches(self):
        self.assertIn('map_layers', entitlements.DEFAULT_OFF)
        self.turn()
        for method, url in (('get', '/api/map-layers'), ('post', '/api/map-layers/uploads'), ('get', '/api/map-layers/uploads'),
                            ('get', '/api/map-layers/1'), ('put', '/api/map-layers/1'), ('delete', '/api/map-layers/1')):
            response = getattr(self.client, method)(url, headers=self.head, json={})
            self.assertEqual(response.status_code, 403, f'{method} {url}')
            self.assertEqual(response.get_json()['code'], 'feature_disabled')

    def test_a_geotiff_is_uploaded_in_pieces_tiled_kept_and_served(self):
        data = self.sample('map.tif', samples.geotiff)
        self.assertGreater(len(data), 3 * 64 * 1024)          # in four pieces or more
        chunks = -(-len(data) // (64 * 1024))
        order = list(reversed(range(chunks))) + [0]          # any order, and a piece sent again is the same piece
        status = self.upload(self.head, data, client_uuid=str(uuid.uuid4()), order=order, file_name='Ellijay 1-50k.tif')
        self.assertEqual((status['state'], status['kind']), ('done', 'geotiff'), status)
        layer = self.client.get(f"/api/map-layers/{status['result']['id']}", headers=self.head).get_json()
        self.assertEqual((layer['name'], layer['source_type'], layer['data']['source']['name']),
                         ('ELLIJAY 1-50K', 'geotiff', 'Ellijay 1-50k.tif'))
        tiles = layer['data']['tiles']
        self.assertEqual(self.kept(), [f"{tiles['sha256']}.mbtiles"])
        self.assertEqual(layer['bytes'], tiles['bytes'])
        listed = self.client.get('/api/map-layers', headers=self.head)
        self.assertEqual([one['id'] for one in listed.get_json()], [layer['id']])
        self.assertIn('private', listed.headers['Cache-Control'])
        # Nothing of the upload is left but its state, kept to be asked about.
        # Sorted: os.listdir gives a folder's names in the file system's order, which on CI's Linux is not the Mac's.
        self.assertIn(sorted(os.listdir(os.path.join(self.store_dir, 'incoming', status['id']))),
                      (['upload.json'], ['convert.log', 'upload.json']))

        link = self.links(self.head, tiles['sha256'])[tiles['sha256']]
        self.assertTrue(link['tiles'].startswith(f"/map-layer-tiles/{tiles['sha256']}/"))
        x, y = lat_lon_tile(34.7509, -84.3639, 14)
        tile = self.tile(link['tiles'], 14, x, y)
        self.assertEqual((tile.status_code, tile.mimetype), (200, 'image/jpeg'))
        self.assertEqual(tile.headers['Cache-Control'], 'private, max-age=86400')
        self.assertEqual(tile.headers['X-Content-Type-Options'], 'nosniff')
        self.assertEqual(self.tile(link['tiles'], 14, x + 50, y).status_code, 404)      # not in the layer
        tampered = link['tiles'].replace(link['tiles'].split('/')[3], link['tiles'].split('/')[3][:-2] + 'xx')
        refused = self.tile(tampered, 14, x, y)
        self.assertEqual((refused.status_code, refused.get_json()['code']), (403, 'link_expired'))

        status_code, whole, answered = self.get_file(link['file'] + '?name=ELLIJAY 1-50K')
        self.assertEqual(status_code, 200)
        self.assertEqual(hashlib.sha256(whole).hexdigest(), tiles['sha256'])
        self.assertIn('attachment', answered['Content-Disposition'])
        self.assertIn('ELLIJAY 1-50K.mbtiles', answered['Content-Disposition'])
        status_code, part, _answered = self.get_file(link['file'], headers={'Range': 'bytes=0-15'})
        self.assertEqual((status_code, part), (206, b'SQLite format 3\x00'))

        # The browser reads the PMTiles by range, wherever it is kept, and finds the same tile.
        self.assertEqual(link['pmtiles'].startswith('http'), self.bucket is not None)

        def read(start, length):
            status_code, data, _answered = self.get_file(link['pmtiles'], headers={'Range': f'bytes={start}-{start + length - 1}'})
            self.assertIn(status_code, (200, 206))
            return data

        archive = pmtiles_file.Archive(read)
        # Its header says the layer's format; a layer of opaque JPEG and transparent PNG tiles says PNG, as its MBTiles does.
        self.assertEqual(archive.header['tile_type'], pmtiles_file.TYPES[tiles['format']])
        self.assertEqual(archive.tile(14, x, y), tile.data)
        self.assertIsNone(archive.tile(14, x + 50, y))

    def test_a_link_that_has_ended_is_refused(self):
        layer = self.upload_layer()
        digest = layer['data']['tiles']['sha256']
        link = self.links(self.head, digest)[digest]
        with patch('maplayers.serve.time.time', return_value=time.time() + 13 * 3600):
            self.assertEqual(self.tile(link['tiles'], 14, 0, 0).status_code, 403)

    def test_an_mbtiles_and_a_geopdf_are_layers_too(self):
        mb = self.upload_layer(self.sample('in.mbtiles', samples.mbtiles, samples.ellijay_tiles(14)), name='CHARTS')
        self.assertEqual((mb['name'], mb['source_type'], mb['data']['tiles']['maxzoom']), ('CHARTS', 'mbtiles', 14))
        pdf = self.upload_layer(self.sample('map.pdf', samples.geopdf), file_name='map.pdf')
        self.assertEqual(pdf['source_type'], 'pdf')

    def test_what_is_not_a_layer_is_refused_in_words(self):
        not_a_layer = self.upload(self.head, b'just some text, nothing more' * 100, client_uuid=str(uuid.uuid4()))
        self.assertEqual((not_a_layer['status_code'], not_a_layer['code']), (415, 'not_a_layer'))
        plain = self.sample('plain.tif', samples.geotiff, crs=None, transform=__import__('rasterio').transform.Affine.identity())
        failed = self.upload(self.head, plain, client_uuid=str(uuid.uuid4()))
        self.assertEqual((failed['state'], failed['code']), ('failed', 'not_georeferenced'))
        self.assertIn('not georeferenced', failed['error'])
        self.assertEqual(self.kept(), [])

    def test_an_upload_asked_again_is_the_same_upload_and_then_its_layer(self):
        data = self.sample('map.tif', samples.geotiff)
        client_uuid = str(uuid.uuid4())
        first = self.client.post('/api/map-layers/uploads', headers=self.head,
                                 json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': client_uuid})
        again = self.client.post('/api/map-layers/uploads', headers=self.head,
                                 json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': client_uuid})
        self.assertEqual((first.status_code, again.status_code), (201, 200))
        self.assertEqual(first.get_json()['id'], again.get_json()['id'])
        done = self.upload(self.head, data, client_uuid=client_uuid)
        self.assertEqual(done['state'], 'done')
        after = self.client.post('/api/map-layers/uploads', headers=self.head,
                                 json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': client_uuid})
        self.assertEqual((after.status_code, after.get_json()['state']), (200, 'done'))
        self.assertEqual(len(self.client.get('/api/map-layers', headers=self.head).get_json()), 1)

    def test_pieces_are_checked(self):
        data = self.sample('map.tif', samples.geotiff)
        upload = self.client.post('/api/map-layers/uploads', headers=self.head,
                                  json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': str(uuid.uuid4())}).get_json()
        url = f"/api/map-layers/uploads/{upload['id']}"
        short = self.client.put(f'{url}/chunks/0', headers=self.head, data=b'x' * 10, content_type='application/octet-stream')
        self.assertEqual((short.status_code, short.get_json()['code']), (400, 'bad_chunk'))
        beyond = self.client.put(f"{url}/chunks/{upload['chunks']}", headers=self.head, data=b'x',
                                 content_type='application/octet-stream')
        self.assertEqual(beyond.status_code, 400)
        early = self.client.post(f'{url}/finish', headers=self.head)
        self.assertEqual((early.status_code, early.get_json()['code']), (409, 'incomplete'))
        cancelled = self.client.delete(url, headers=self.head)
        self.assertEqual(cancelled.get_json()['state'], 'cancelled')
        self.assertFalse(os.path.exists(os.path.join(self.store_dir, 'incoming', upload['id'], 'source')))
        if self.bucket is not None:
            self.assertEqual(self.bucket.uploads, {})               # its parts let go in the bucket too

    def test_size_and_limits(self):
        too_big = self.client.post('/api/map-layers/uploads', headers=self.head,
                                   json={'file_name': 'x', 'size': core.MAX_UPLOAD_BYTES + 1, 'client_uuid': str(uuid.uuid4())})
        self.assertEqual((too_big.status_code, too_big.get_json()['code']), (413, 'file_too_large'))
        self.assertEqual(self.client.post('/api/map-layers/uploads', headers=self.head,
                                          json={'file_name': 'x', 'size': 10}).get_json()['code'], 'invalid_client_uuid')
        self.upload_layer()
        with patch('maplayers.core.LIBRARY_MAX_LAYERS', 1):
            full = self.client.post('/api/map-layers/uploads', headers=self.head,
                                    json={'file_name': 'x', 'size': 10, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual((full.status_code, full.get_json()['code']), (413, 'library_full'))
        with patch('maplayers.core.MAX_OPEN_UPLOADS', 1):
            self.client.post('/api/map-layers/uploads', headers=self.head,
                             json={'file_name': 'x', 'size': 10, 'client_uuid': str(uuid.uuid4())})
            second = self.client.post('/api/map-layers/uploads', headers=self.head,
                                      json={'file_name': 'x', 'size': 10, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual((second.status_code, second.get_json()['code']), (429, 'too_many_uploads'))
        with patch.dict(os.environ, {'MAP_LAYERS_RESERVE_GB': '100000000'}):
            no_room = self.client.post('/api/map-layers/uploads', headers=self.head,
                                       json={'file_name': 'x', 'size': 10, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual((no_room.status_code, no_room.get_json()['code']), (503, 'no_room'))

    def test_a_rename_and_a_delete_whose_file_then_goes(self):
        layer = self.upload_layer()
        renamed = self.client.put(f"/api/map-layers/{layer['id']}", headers={**self.head, 'If-Match': f'"{layer["revision"]}"'},
                                  json={'name': 'HAWK AO'})
        self.assertEqual((renamed.status_code, renamed.get_json()['name']), (200, 'HAWK AO'))
        stale = self.client.put(f"/api/map-layers/{layer['id']}", headers={**self.head, 'If-Match': f'"{layer["revision"]}"'},
                                json={'name': 'X'})
        self.assertEqual(stale.status_code, 409)
        self.assertEqual(self.client.put(f"/api/map-layers/{layer['id']}", headers=self.head, json={'name': ''}).status_code, 400)
        digest = layer['data']['tiles']['sha256']
        self.assertEqual(self.client.delete(f"/api/map-layers/{layer['id']}", headers=self.head).status_code, 200)
        self.assertEqual(self.kept(), [])
        # Deleted, it is no longer the caller's to see: left out, not said to be missing.
        self.assertEqual(self.links(self.head, digest, whole=True)['missing'], [])
        self.assertEqual(self.links(self.head, digest), {})
        self.assertEqual(self.client.get(f"/api/map-layers/{layer['id']}", headers=self.head).status_code, 404)

    def test_a_file_lost_with_a_redeploy_is_said_to_be_missing(self):
        layer = self.upload_layer()
        digest = layer['data']['tiles']['sha256']
        self.assertEqual(self.links(self.head, digest, whole=True)['missing'], [])
        # The store was the container's own disk: the record stays (the database), its file does not.
        shutil.rmtree(os.path.join(self.store_dir, 'files'))
        serve.reset()
        answer = self.links(self.head, digest, 'c' * 64, whole=True)
        self.assertEqual((answer['links'], answer['missing']), ({}, [digest]))

    def test_no_layer_is_made_where_it_would_not_last(self):
        start = {'file_name': 'x.tif', 'size': 10}
        production = {'TRUSTED_PROXY': 'cloudflare', 'MAP_LAYERS_DIR': self.store_dir}
        with patch.dict(os.environ, production), patch('data_admin.volumes.on_container_disk', return_value=True):
            self.assertIsNotNone(files.store_problem())
            refused = self.client.post('/api/map-layers/uploads', headers=self.head, json={**start, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual((refused.status_code, refused.get_json()['code']), (503, 'no_store'))
            self.assertIn('Ask an administrator', refused.get_json()['error'])
        with patch.dict(os.environ, production), patch.dict(os.environ, {'MAP_LAYERS_DIR': ''}):
            self.assertEqual(files.store_problem(), 'MAP_LAYERS_DIR is not set')
        with patch.dict(os.environ, production), patch('data_admin.volumes.on_container_disk', return_value=False):
            self.assertIsNone(files.store_problem())
            made = self.client.post('/api/map-layers/uploads', headers=self.head, json={**start, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual(made.status_code, 201, made.get_data(as_text=True))
        # A local run keeps them wherever it can.
        with patch('data_admin.volumes.on_container_disk', return_value=True):
            self.assertIsNone(files.store_problem({'MAP_LAYERS_DIR': self.store_dir}))

    def test_the_same_file_twice_is_one_file_kept_while_either_names_it(self):
        data = self.sample('map.tif', samples.geotiff)
        one, two = self.upload_layer(data), self.upload_layer(data)
        self.assertEqual(one['data']['tiles']['sha256'], two['data']['tiles']['sha256'])
        self.assertEqual(len(self.kept()), 1)
        self.client.delete(f"/api/map-layers/{one['id']}", headers=self.head)
        self.assertEqual(len(self.kept()), 1)
        self.client.delete(f"/api/map-layers/{two['id']}", headers=self.head)
        self.assertEqual(self.kept(), [])

    def test_the_change_feed_carries_layers(self):
        layer = self.upload_layer()
        changes = self.client.get('/api/sync/changes?since=0', headers=self.head).get_json()['changes']
        entry = next(c for c in changes if c['type'] == 'maplayer')
        self.assertEqual((entry['id'], entry['data']['tiles']['sha256']), (layer['id'], layer['data']['tiles']['sha256']))

    def test_another_persons_layer_is_neither_found_nor_linked(self):
        layer = self.upload_layer()
        self.make_account('other@example.com')
        other = {'Authorization': f'Bearer {self.login(email="other@example.com")["access_token"]}'}
        self.turn('other@example.com', map_layers=True)
        self.assertEqual(self.client.get(f"/api/map-layers/{layer['id']}", headers=other).status_code, 404)
        self.assertEqual(self.links(other, layer['data']['tiles']['sha256']), {})
        self.assertEqual(self.client.get('/api/map-layers/uploads', headers=other).get_json(), [])

    def test_uploads_are_listed_so_a_page_reloaded_finds_them(self):
        data = self.sample('map.tif', samples.geotiff)
        status = self.upload(self.head, data, client_uuid=str(uuid.uuid4()), run=False)
        listed = self.client.get('/api/map-layers/uploads', headers=self.head).get_json()
        self.assertEqual([(u['id'], u['state'], u['ahead']) for u in listed], [(status['id'], 'queued', 0)])

    def test_a_job_taken_up_again_after_a_restart(self):
        data = self.sample('map.tif', samples.geotiff)
        status = self.upload(self.head, data, client_uuid=str(uuid.uuid4()), run=False)
        jobs.reset()                                    # the API restarted: nothing queued in memory
        with patch('maplayers.jobs._start_housekeeping'):
            jobs.start(self.app, complete)
        with self.app.app_context():
            jobs.run_queue()
        again = self.client.get(f"/api/map-layers/uploads/{status['id']}", headers=self.head).get_json()
        self.assertEqual(again['state'], 'done')

    def test_the_sweep(self):
        data = self.sample('map.tif', samples.geotiff)
        done = self.upload(self.head, data, client_uuid=str(uuid.uuid4()))
        unfinished = self.client.post('/api/map-layers/uploads', headers=self.head,
                                      json={'file_name': 'x', 'size': 10, 'client_uuid': str(uuid.uuid4())}).get_json()
        self.assertEqual(jobs.sweep(), 0)
        self.assertEqual(jobs.sweep(now=time.time() + 2 * 24 * 3600), 2)
        self.assertFalse(os.path.exists(os.path.join(self.store_dir, 'incoming', done['id'])))
        self.assertFalse(os.path.exists(os.path.join(self.store_dir, 'incoming', unfinished['id'])))
        # The kept file is named, so the files' sweep leaves it; one nothing names goes.
        self.plant('f' * 64 + '.mbtiles')
        with self.app.app_context():
            self.assertEqual(files.sweep(min_age_s=0), 1)
        self.assertEqual(len(self.kept()), 1)
        if self.bucket is not None:
            self.assertEqual(self.bucket.keys('trash/'), [f"trash/{time.strftime('%Y-%m-%d', time.gmtime())}/maplayers/{'f' * 64}.mbtiles"])


# -- Mission packs --------------------------------------------------------------------------------------------------------------

class PackLayerCase(LayerStore, PackCase):
    extra_blueprints = PackCase.extra_blueprints + (map_layers_bp, storage_bp)

    def setUp(self):
        super().setUp()
        self.use_a_store()
        for who in (self.colin, self.sam, self.alex):
            with self.app.app_context():
                db.session.get(User, who['id']).features = {'mission_packs': True, 'map_layers': True}
                db.session.commit()
        self.uuid = self.new_pack()['uuid']
        self.member(self.uuid, self.sam)
        self.member(self.uuid, self.alex, role='viewer')
        self.data = self.sample('map.tif', samples.geotiff)

    def into_pack(self, who=None, item='layer-1', **body):
        return self.upload((who or self.colin)['head'], self.data, pack=self.uuid, item=item, **body)

    def item_of(self, item='layer-1'):
        return self.item(self.pack(self.uuid), item)


class PackLayerTests(PackLayerCase):
    def test_a_layer_is_uploaded_into_the_pack(self):
        status = self.into_pack(name='HAWK AO')
        self.assertEqual((status['state'], status['result']), ('done', {'kind': 'pack', 'pack': self.uuid, 'item': 'layer-1'}))
        item = self.item_of()
        self.assertEqual((item['kind'], item['name'], item['data']['source']['type']), ('maplayer', 'HAWK AO', 'geotiff'))
        event = self.events(self.uuid)[-1]
        self.assertEqual((event['op']['type'], event['summary']), ('item.create', 'Colin added the map layer "HAWK AO".'))
        again = self.into_pack()
        self.assertEqual(again['state'], 'done')
        self.assertEqual(len(self.kept()), 1)

    def test_every_member_is_linked_and_nobody_else(self):
        self.into_pack()
        digest = self.item_of()['data']['tiles']['sha256']
        for who in (self.colin, self.sam, self.alex):
            self.assertIn(digest, self.links(who['head'], digest))
        stranger = self.person('stranger@example.com', 'Stranger')
        self.assertEqual(self.links(stranger['head'], digest), {})
        # The same question asked without the routes, as other work drawn on the server asks it (the strip charts).
        with self.app.app_context():
            for who, sees in ((self.alex, {digest}), (stranger, set())):
                self.assertEqual(access.files_seen_by(db.session.get(User, who['id']), [digest, 'b' * 64, 'not a hash']), sees)

    def test_a_viewer_and_a_finished_pack_add_nothing(self):
        refused = self.client.post('/api/map-layers/uploads', headers=self.alex['head'],
                                   json={'file_name': 'x.tif', 'size': 10, 'pack': self.uuid, 'item': 'l-2'})
        self.assertEqual((refused.status_code, refused.get_json()['code']), (403, 'pack_read_only'))
        status = self.upload(self.colin['head'], self.data, pack=self.uuid, item='layer-1', run=False)
        self.ok(self.call(self.colin, 'post', f'/api/packs/{self.uuid}/finish'))
        with self.app.app_context():
            jobs.run_queue()
        failed = self.client.get(f"/api/map-layers/uploads/{status['id']}", headers=self.colin['head']).get_json()
        self.assertEqual((failed['state'], failed['code']), ('failed', 'pack_finished'))
        self.assertEqual(self.kept(), [])
        finished = self.client.post('/api/map-layers/uploads', headers=self.colin['head'],
                                    json={'file_name': 'x.tif', 'size': 10, 'pack': self.uuid, 'item': 'l-3'})
        self.assertEqual(finished.status_code, 423)

    def test_a_client_renames_and_removes_a_layer_and_nothing_else(self):
        create = self.send(self.uuid, self.op('item.create', 'l-9', kind='maplayer', name='X', data={'version': 1}))
        self.assertEqual(self.ok(create, 400)['reason'], 'bad_kind')
        self.into_pack()
        patch_op = self.send(self.uuid, self.op('patch', 'layer-1', path=[], value={'tiles': {}}))
        self.assertEqual(self.ok(patch_op, 400)['reason'], 'bad_kind')
        self.ok(self.send(self.uuid, self.op('item.rename', 'layer-1', name='RENAMED')))
        self.assertEqual(self.item_of()['name'], 'RENAMED')
        self.ok(self.send(self.uuid, self.op('item.delete', 'layer-1'), who=self.sam))
        self.assertIsNone(self.item_of())
        self.assertEqual(self.kept(), [])

    def test_copied_in_from_the_library_and_saved_back_with_the_same_file(self):
        mine = self.upload(self.sam['head'], self.data, client_uuid=str(uuid.uuid4()))
        with self.app.app_context():
            db.session.get(User, self.sam['id']).features = {'mission_packs': True, 'map_layers': True, 'cloud_save': True}
            db.session.commit()
        copy_in = self.ok(self.call(self.sam, 'post', f'/api/packs/{self.uuid}/items',
                                    json={'item': 'copied', 'source': {'kind': 'maplayer', 'id': mine['result']['id']}}), 201)
        self.assertEqual((copy_in['item']['kind'], copy_in['item']['source']['kind']), ('maplayer', 'maplayer'))
        self.assertEqual(len(self.kept()), 1)
        saved = self.ok(self.call(self.colin, 'post', f'/api/packs/{self.uuid}/items/copied/library', json={}), 201)
        self.assertEqual(saved['kind'], 'maplayer')
        with self.app.app_context():
            names = {layer.user_id: layer.tiles_sha256 for layer in SavedMapLayer.query.filter_by(deleted_at=None)}
        self.assertEqual(names[self.colin['id']], names[self.sam['id']])
        # Kept while anything names it: the item and two Library records.
        self.client.delete(f"/api/map-layers/{mine['result']['id']}", headers=self.sam['head'])
        self.ok(self.send(self.uuid, self.op('item.delete', 'copied')))
        self.assertEqual(len(self.kept()), 1)
        self.client.delete(f"/api/map-layers/{saved['id']}", headers=self.colin['head'])
        self.assertEqual(self.kept(), [])

    def test_the_pack_limits(self):
        with patch('maplayers.core.PACK_MAX_LAYERS', 1):
            self.into_pack()
            full = self.client.post('/api/map-layers/uploads', headers=self.colin['head'],
                                    json={'file_name': 'x.tif', 'size': 10, 'pack': self.uuid, 'item': 'l-2'})
            self.assertEqual((full.status_code, full.get_json()['code']), (413, 'pack_full'))

    def test_deleting_the_pack_lets_its_file_go(self):
        self.into_pack()
        self.ok(self.call(self.colin, 'delete', f'/api/packs/{self.uuid}'))
        self.assertEqual(self.kept(), [])

    def test_a_duplicated_pack_names_the_same_file(self):
        self.into_pack()
        copy = self.ok(self.call(self.colin, 'post', f'/api/packs/{self.uuid}/duplicate', json={}), 201)
        self.ok(self.call(self.colin, 'delete', f'/api/packs/{self.uuid}'))
        self.assertEqual(len(self.kept()), 1)
        self.ok(self.call(self.colin, 'delete', f"/api/packs/{copy['uuid']}"))
        self.assertEqual(self.kept(), [])


class AccountDeletionTests(LibraryCase):
    def test_deleting_the_account_lets_its_files_go(self):
        self.upload_layer()
        self.assertEqual(len(self.kept()), 1)
        response = self.client.delete('/api/auth/me', headers=self.head, json={'password': __import__('auth_harness').PASSWORD, 'confirm': 'DELETE'})
        self.assertEqual(response.status_code, 200, response.get_data(as_text=True))
        self.assertEqual(self.kept(), [])


# -- The same, with the files in a bucket (docs/STORAGE.md) -----------------------------------------------------------------------

class BucketLibraryTests(LibraryTests):
    in_the_bucket = True

    def test_a_file_lost_with_a_redeploy_is_said_to_be_missing(self):
        # In a bucket nothing is lost with a container; an object gone from it (deleted by hand) is said the same way.
        layer = self.upload_layer()
        digest = layer['data']['tiles']['sha256']
        self.assertEqual(self.links(self.head, digest, whole=True)['missing'], [])
        for key in [key for key in self.bucket.objects if key.startswith(f'maplayers/{digest}')]:
            del self.bucket.objects[key]
        storage.reset()
        serve.reset()
        answer = self.links(self.head, digest, 'c' * 64, whole=True)
        self.assertEqual((answer['links'], answer['missing']), ({}, [digest]))

    def test_no_layer_is_made_where_it_would_not_last(self):
        # With a bucket the layers last there: MAP_LAYERS_DIR is only the conversions' scratch, and no mount over it is asked for.
        production = {'TRUSTED_PROXY': 'cloudflare', 'MAP_LAYERS_DIR': self.store_dir}
        with patch.dict(os.environ, production), patch('data_admin.volumes.on_container_disk', return_value=True):
            self.assertIsNone(files.store_problem())
            made = self.client.post('/api/map-layers/uploads', headers=self.head,
                                    json={'file_name': 'x.tif', 'size': 10, 'client_uuid': str(uuid.uuid4())})
            self.assertEqual(made.status_code, 201, made.get_data(as_text=True))
        with patch.dict(os.environ, {**production, 'STORAGE_BACKEND': 'local'}), \
                patch('data_admin.volumes.on_container_disk', return_value=True):
            self.assertIsNotNone(files.store_problem())

    def test_an_upload_waits_for_the_bucket_to_hold_every_piece_at_its_size(self):
        data = self.sample('map.tif', samples.geotiff)
        upload = self.client.post('/api/map-layers/uploads', headers=self.head,
                                  json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': str(uuid.uuid4())}).get_json()
        url = f"/api/map-layers/uploads/{upload['id']}"
        size = upload['chunk_bytes']
        links = self.client.post(f'{url}/parts', headers=self.head, json={'parts': list(range(upload['chunks']))}).get_json()['parts']
        # A piece of another size is refused by the bucket: its address signs the length.
        self.assertEqual(requests.put(links['0'], data=data[:size] + b'more').status_code, 403)
        for index in range(1, upload['chunks']):
            self.assertEqual(requests.put(links[str(index)], data=data[index * size:(index + 1) * size]).status_code, 200)
        # A page reloaded part way learns from the bucket what it holds.
        listed = self.client.get(url, headers=self.head).get_json()
        self.assertEqual(listed['received'], list(range(1, upload['chunks'])))
        early = self.client.post(f'{url}/finish', headers=self.head)
        self.assertEqual((early.status_code, early.get_json()['code']), (409, 'incomplete'))
        # Even where a bucket takes a piece of the wrong size, the finish does not.
        self.bucket.enforce_length = False
        links = self.client.post(f'{url}/parts', headers=self.head, json={'parts': [0]}).get_json()['parts']
        self.assertEqual(requests.put(links['0'], data=data[:size - 1]).status_code, 403)       # the length is in the signature
        self.bucket.enforce_length = True
        self.assertEqual(requests.put(links['0'], data=data[:size]).status_code, 200)
        self.assertEqual(self.client.post(f'{url}/finish', headers=self.head).status_code, 202)
        with self.app.app_context():
            jobs.run_queue()
        done = self.client.get(url, headers=self.head).get_json()
        self.assertEqual(done['state'], 'done', done)
        self.assertEqual(self.bucket.keys('uploads/'), [])                    # the source goes once the layer is made
        self.assertEqual(len(self.kept()), 1)

    def test_a_piece_sent_through_the_api_is_passed_on_to_the_bucket(self):
        data = self.sample('map.tif', samples.geotiff)
        upload = self.client.post('/api/map-layers/uploads', headers=self.head,
                                  json={'file_name': 'map.tif', 'size': len(data), 'client_uuid': str(uuid.uuid4())}).get_json()
        size = upload['chunk_bytes']
        for index in range(upload['chunks']):
            put = self.client.put(f"/api/map-layers/uploads/{upload['id']}/chunks/{index}", headers=self.head,
                                  data=data[index * size:(index + 1) * size], content_type='application/octet-stream')
            self.assertEqual(put.status_code, 200)
        self.assertFalse(os.path.exists(os.path.join(self.store_dir, 'incoming', upload['id'], 'source')))
        self.assertEqual(self.client.post(f"/api/map-layers/uploads/{upload['id']}/finish", headers=self.head).status_code, 202)
        with self.app.app_context():
            jobs.run_queue()
        self.assertEqual(self.client.get(f"/api/map-layers/uploads/{upload['id']}", headers=self.head).get_json()['state'], 'done')

    def test_the_bucket_away(self):
        self.bucket.down = True
        refused = self.client.post('/api/map-layers/uploads', headers=self.head,
                                   json={'file_name': 'x.tif', 'size': 10, 'client_uuid': str(uuid.uuid4())})
        self.assertEqual((refused.status_code, refused.get_json()['code']), (503, 'storage_unavailable'))
        self.assertEqual(os.listdir(os.path.join(self.store_dir, 'incoming')) if os.path.isdir(
            os.path.join(self.store_dir, 'incoming')) else [], [])                              # nothing made here
        self.bucket.down = False
        data = self.sample('map.tif', samples.geotiff)
        status = self.upload(self.head, data, client_uuid=str(uuid.uuid4()), run=False)
        # Made while the bucket is away: tried again, then failed in words, the made files gone from scratch.
        real_stage = files.stage

        def away(*args, **kwargs):
            self.bucket.down = True
            try:
                return real_stage(*args, **kwargs)
            finally:
                self.bucket.down = False

        with patch('maplayers.files.stage', side_effect=away), patch('storage.s3.RETRY_AFTER_S', (0,)):
            with self.app.app_context():
                jobs.run_queue()
        failed = self.client.get(f"/api/map-layers/uploads/{status['id']}", headers=self.head).get_json()
        self.assertEqual((failed['state'], failed['code']), ('failed', 'storage_unavailable'))
        self.assertEqual(self.kept(), [])
        self.assertEqual(sorted(os.listdir(os.path.join(self.store_dir, 'incoming', status['id']))),
                         sorted(n for n in ['upload.json', 'convert.log'] if os.path.exists(
                             os.path.join(self.store_dir, 'incoming', status['id'], n))))

    def test_abandoned_uploads_are_let_go_in_the_bucket(self):
        upload = self.client.post('/api/map-layers/uploads', headers=self.head,
                                  json={'file_name': 'x.tif', 'size': 10, 'client_uuid': str(uuid.uuid4())}).get_json()
        self.assertEqual(len(self.bucket.uploads), 1)
        self.bucket.uploads['stray'] = {'key': 'uploads/gone/source', 'parts': {}, 'initiated': time.time() - 3 * 24 * 3600,
                                        'type': None, 'disposition': None}
        self.bucket.objects['uploads/old/source'] = {'data': b'x', 'type': None, 'disposition': None,
                                                     'modified': time.time() - 3 * 24 * 3600, 'etag': '"x"'}
        self.assertEqual(jobs.sweep(), 2)                    # what nothing here accounts for, two days old
        self.assertEqual(list(self.bucket.uploads), [upload['multipart'] if 'multipart' in upload else next(iter(self.bucket.uploads))])
        self.assertEqual(jobs.sweep(now=time.time() + 2 * 24 * 3600), 1)
        self.assertEqual(self.bucket.uploads, {})

    def test_the_sweep_holds_back_rather_than_empty_the_bucket(self):
        for index in range(25):
            self.plant(f'{index:064x}.pmtiles', age_s=7200)
        with self.app.app_context():
            self.assertEqual(files.sweep(), 0)
        self.assertEqual(len(self.bucket.keys('maplayers/')), 25)
        from storage import sweep as storage_sweep

        self.assertIn('25 of 25 files would have gone', storage_sweep.last()['maplayers']['held_back'])


class BucketPackLayerTests(PackLayerTests):
    in_the_bucket = True


class BucketAccountDeletionTests(AccountDeletionTests):
    in_the_bucket = True


class PackOpsFixtureTests(unittest.TestCase):
    def test_the_kind_is_known_to_the_rules(self):
        import pack_ops
        self.assertIn('maplayer', pack_ops.ITEM_KINDS)


if __name__ == '__main__':
    unittest.main()
