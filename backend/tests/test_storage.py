"""Users' files in a bucket (docs/STORAGE.md): the signer, the client, the cache, the stores, the sweep, the migration command and the
local file route. Each is tried against ``tests/fake_s3.py``, which checks every signature as the bucket does; the signer is also held to
AWS's own published examples and to what botocore signs for the same requests, so the fake and the client cannot agree on a mistake."""

import io
import os
import shutil
import sqlite3
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qsl, urlsplit

import requests

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import storage  # noqa: E402
from fake_s3 import ACCESS_KEY, SECRET, FakeS3  # noqa: E402
from map_layer_samples import ellijay_tiles, mbtiles  # noqa: E402
from storage import migrate, s3, sigv4, stores  # noqa: E402
from storage import sweep as storage_sweep  # noqa: E402
from storage.cache import DiskCache  # noqa: E402


def sha(data):
    import hashlib
    return hashlib.sha256(data).hexdigest()


# -- The signer ----------------------------------------------------------------------------------------------------------------------

AWS_KEY, AWS_SECRET = 'AKIAIOSFODNN7EXAMPLE', 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'
AWS_AT = datetime(2013, 5, 24, tzinfo=timezone.utc)

# What botocore 1.44.20 signed for the same requests (S3SigV4Auth, S3SigV4QueryAuth, the time fixed at BOTO_AT), so the signer is held to
# a second implementation besides AWS's examples: a presigned part with its length signed, a presigned download with a name and a key
# that needs encoding, a header-signed PUT, a listing with a token that needs encoding, a ranged GET.
BOTO_KEY, BOTO_SECRET = 'AKIDEXAMPLE', 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY'
BOTO_AT = datetime(2026, 12, 7, 14, 30, 5, tzinfo=timezone.utc)
BOTO_HOST = 'acct.r2.cloudflarestorage.com'
BOTO = {
    'part': '7ac5465950bcb74d2c013b3e412637221b24072cf6274a32a523db0fdc7d1c42',
    'download': 'd1b26289f2206c19ded0f17c3513853e7bada9517a743619884a85e121ac9b7d',
    'put': 'fb43c9e74e9fe4c60413bc056747e57973de17886781f630a5e913c4dae18531',
    'list': '42d41d1d9cd48f7704a87fc138a294cd03e21f1a1ad4c8d9d2dfd4c255e53f13',
    'range': '17249327acd055a8a1e29de855e8db3c0392cdf612bf9993b48ea6c582611446',
}


def signature_of(query_or_header):
    if 'X-Amz-Signature=' in query_or_header:
        return dict(parse_qsl(query_or_header))['X-Amz-Signature']
    return query_or_header.rsplit('Signature=', 1)[1]


class SignerTests(unittest.TestCase):
    def test_awss_presigned_example(self):
        # https://docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html
        query = sigv4.presign(method='GET', path='/test.txt', params=[], headers={'host': 'examplebucket.s3.amazonaws.com'},
                              access_key=AWS_KEY, secret=AWS_SECRET, region='us-east-1', expires=86400, at=AWS_AT)
        self.assertEqual(signature_of(query), 'aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404')

    def test_awss_header_example(self):
        # https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html, "GET Object"
        signed = sigv4.sign_headers(method='GET', path='/test.txt', params=[],
                                    headers={'host': 'examplebucket.s3.amazonaws.com', 'Range': 'bytes=0-9'},
                                    payload_hash=sigv4.EMPTY_SHA256, access_key=AWS_KEY, secret=AWS_SECRET, region='us-east-1',
                                    at=AWS_AT)
        self.assertEqual(signature_of(signed['Authorization']),
                         'f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41')

    def client(self):
        return s3.S3Client(f'https://{BOTO_HOST}', 'ezpz-prod', BOTO_KEY, BOTO_SECRET)

    def test_a_presigned_part_as_botocore_signs_it(self):
        url = self.client().presign('PUT', 'uploads/3f2a9c/source', 3600,
                                    params=[('partNumber', '7'), ('uploadId', '2~iW-x_y.z+q/r=')],
                                    headers={'content-length': '67108864'}, at=BOTO_AT)
        query = dict(parse_qsl(urlsplit(url).query))
        self.assertEqual((query['X-Amz-SignedHeaders'], query['X-Amz-Signature']), ('content-length;host', BOTO['part']))
        self.assertEqual(urlsplit(url).path, '/ezpz-prod/uploads/3f2a9c/source')

    def test_a_presigned_download_as_botocore_signs_it(self):
        url = self.client().presign('GET', 'maplayers/a b/é.mbtiles', 43200,
                                    params=[('response-content-disposition', 'attachment; filename="OPORD 24-03.mbtiles"')],
                                    at=BOTO_AT)
        self.assertEqual(urlsplit(url).path, '/ezpz-prod/maplayers/a%20b/%C3%A9.mbtiles')
        self.assertEqual(dict(parse_qsl(urlsplit(url).query))['X-Amz-Signature'], BOTO['download'])

    def boto_header(self, method, path, params, headers, payload):
        return sigv4.sign_headers(method=method, path=path, params=params, headers={'host': BOTO_HOST, **headers},
                                  payload_hash=sha(payload), access_key=BOTO_KEY, secret=BOTO_SECRET, region='auto', at=BOTO_AT)

    def test_header_signatures_as_botocore_makes_them(self):
        put = self.boto_header('PUT', f'/ezpz-prod/documents/{"ab" * 32}', [],
                               {'Content-Type': 'application/pdf', 'Content-MD5': 'XrY7u+Ae7tCTyyK7j1rNww=='}, b'%PDF-1.7 hello')
        self.assertIn('SignedHeaders=content-md5;content-type;host;x-amz-content-sha256;x-amz-date', put['Authorization'])
        self.assertEqual(signature_of(put['Authorization']), BOTO['put'])
        listing = self.boto_header('GET', '/ezpz-prod', [('list-type', '2'), ('prefix', 'trash/'),
                                                         ('continuation-token', 'a+b/c=')], {}, b'')
        self.assertEqual(signature_of(listing['Authorization']), BOTO['list'])
        ranged = self.boto_header('GET', f'/ezpz-prod/maplayers/{"cd" * 32}.pmtiles', [], {'Range': 'bytes=0-16383'}, b'')
        self.assertEqual(signature_of(ranged['Authorization']), BOTO['range'])

    def test_encoding(self):
        self.assertEqual(sigv4.encode('a b/c~d+e=é'), 'a%20b%2Fc~d%2Be%3D%C3%A9')
        self.assertEqual(sigv4.encode('/a b/c', keep_slash=True), '/a%20b/c')
        self.assertEqual(sigv4.canonical_query([('b', '2'), ('a', ''), ('a', 'x y')]), 'a=&a=x%20y&b=2')


# -- The client ----------------------------------------------------------------------------------------------------------------------

class BucketCase(unittest.TestCase):
    def setUp(self):
        self.bucket = FakeS3(min_part=1, page=2).start()
        self.addCleanup(self.bucket.stop)
        self.client = s3.S3Client(self.bucket.endpoint, self.bucket.bucket, ACCESS_KEY, SECRET)
        for patcher in (patch('storage.s3.RETRY_AFTER_S', (0, 0, 0)),):
            patcher.start()
            self.addCleanup(patcher.stop)
        stores.forget_all()
        self.addCleanup(stores.forget_all)
        self.scratch = tempfile.mkdtemp(prefix='ezpz-storage-test-')
        self.addCleanup(shutil.rmtree, self.scratch, True)


class ClientTests(BucketCase):
    def test_objects_written_read_by_range_listed_copied_and_deleted(self):
        self.client.put_bytes('documents/a', b'0123456789', 'application/pdf', 'attachment')
        self.assertEqual(self.bucket.objects['documents/a']['type'], 'application/pdf')
        self.assertEqual(self.client.get('documents/a'), b'0123456789')
        self.assertEqual(self.client.get('documents/a', 2, 3), b'234')
        self.assertEqual(self.client.head('documents/a')['size'], 10)
        self.assertIsNone(self.client.get('documents/nothing'))
        self.assertIsNone(self.client.head('documents/nothing'))
        for name in 'bcde':
            self.client.put_bytes(f'documents/{name}', name.encode())
        self.assertEqual([item.key for item in self.client.list('documents/')], [f'documents/{n}' for n in 'abcde'])   # pages of 2
        self.client.copy('documents/a', 'trash/2026-12-07/documents/a')
        self.client.delete('documents/a')
        self.assertEqual(self.bucket.keys('trash/'), ['trash/2026-12-07/documents/a'])
        self.assertIsNone(self.client.head('documents/a'))
        target = os.path.join(self.scratch, 'b')
        self.assertTrue(self.client.download('documents/b', target))
        self.assertEqual(Path(target).read_bytes(), b'b')
        self.assertFalse(self.client.download('documents/nothing', os.path.join(self.scratch, 'none')))

    def test_a_large_file_goes_up_in_parts(self):
        path = os.path.join(self.scratch, 'big')
        Path(path).write_bytes(bytes(range(256)) * 40)
        seen = []
        with patch('storage.s3.PART_BYTES', 1000), patch('storage.s3.SINGLE_PUT_MAX', 1000):
            self.client.put_file('maplayers/big', path, 10240, 'application/vnd.pmtiles', progress=lambda *a: seen.append(a))
        self.assertEqual(self.bucket.objects['maplayers/big']['data'], Path(path).read_bytes())
        self.assertEqual(sum(1 for call in self.bucket.calls if 'partNumber' in call[2]), 11)
        self.assertEqual(self.bucket.uploads, {})

    def test_a_bucket_that_does_not_answer_is_tried_again_then_given_up(self):
        self.bucket.fail = 2
        self.client.put_bytes('surveys/a', b'x')
        self.assertEqual(self.client.get('surveys/a'), b'x')
        self.bucket.fail = 10
        with self.assertRaises(storage.StorageUnavailable):
            self.client.get('surveys/a')
        self.bucket.fail = 0
        self.bucket.down = True
        with self.assertRaises(storage.StorageUnavailable):
            self.client.head('surveys/a')

    def test_a_refusal_is_not_tried_again(self):
        wrong = s3.S3Client(self.bucket.endpoint, self.bucket.bucket, ACCESS_KEY, 'not the secret')
        calls = len(self.bucket.calls)
        with self.assertRaises(storage.StorageError) as caught:
            wrong.get('documents/a')
        self.assertNotIsInstance(caught.exception, storage.StorageUnavailable)
        self.assertEqual(caught.exception.status, 403)
        self.assertEqual(len(self.bucket.calls), calls)

    def test_a_presigned_part_holds_its_length(self):
        upload_id = self.client.create_multipart('uploads/x/source')
        right = requests.put(self.client.presign_part('uploads/x/source', upload_id, 1, 5), data=b'12345')
        self.assertEqual(right.status_code, 200)
        wrong = requests.put(self.client.presign_part('uploads/x/source', upload_id, 2, 5), data=b'123456')
        self.assertIn(wrong.status_code, (400, 403))
        parts = self.client.list_parts('uploads/x/source', upload_id)
        self.assertEqual([(p.number, p.size) for p in parts], [(1, 5)])
        self.client.complete_multipart('uploads/x/source', upload_id, parts)
        self.assertEqual(self.bucket.objects['uploads/x/source']['data'], b'12345')
        self.assertIsNone(self.client.list_parts('uploads/x/source', upload_id))

    def test_unfinished_uploads_are_listed_and_aborted(self):
        first = self.client.create_multipart('uploads/a/source')
        self.client.create_multipart('uploads/b/source')
        self.assertEqual(sorted(key for key, _id, _when in self.client.list_multipart('uploads/')),
                         ['uploads/a/source', 'uploads/b/source'])
        self.client.abort_multipart('uploads/a/source', first)
        self.assertEqual([key for key, _id, _when in self.client.list_multipart('uploads/')], ['uploads/b/source'])


# -- The cache -----------------------------------------------------------------------------------------------------------------------

class CacheTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix='ezpz-cache-test-')
        self.addCleanup(shutil.rmtree, self.root, True)

    def test_files_read_longest_ago_go_first_and_never_a_fresh_one(self):
        cache = DiskCache(self.root, 1000)
        now = time.time()
        for index, key in enumerate(('documents/a', 'documents/b', 'documents/c', 'documents/d')):
            path = cache.put_bytes(key, b'x' * 300)
            os.utime(path, (now - 7200 + index * 600, now - 7200 + index * 600))
        fresh = cache.put_bytes('documents/e', b'x' * 300)               # past 1,000 bytes: down to 900, oldest first
        self.assertEqual(sorted(os.listdir(os.path.join(self.root, 'documents'))), ['c', 'd', 'e'])
        self.assertTrue(os.path.exists(fresh))
        for key in ('documents/c', 'documents/d', 'documents/e'):
            os.utime(cache.path_for(key), (now, now))                    # all read just now: none goes, though over
        cache.put_bytes('documents/f', b'x' * 300)
        self.assertEqual(cache.evict(now), 0)
        self.assertEqual(cache.usage(), 1200)

    def test_a_half_written_file_an_hour_old_goes(self):
        cache = DiskCache(self.root, 10 ** 9)
        temporary = cache.temporary('surveys/a')
        os.utime(temporary, (time.time() - 7200, time.time() - 7200))
        self.assertEqual(cache.evict(), 1)
        self.assertFalse(os.path.exists(temporary))

    def test_keys_stay_inside_the_folder(self):
        cache = DiskCache(self.root, 1000)
        for key in ('../x', '/etc/passwd', 'a/../../x', 'a\\b', ''):
            with self.subTest(key=key), self.assertRaises(ValueError):
                cache.path_for(key)


# -- The stores ----------------------------------------------------------------------------------------------------------------------

class StoreTests(BucketCase):
    def blobs(self, kind='documents', cache=True, legacy=None):
        return stores.BucketBlobs(kind, self.client, cache=DiskCache(os.path.join(self.scratch, 'cache'), 10 ** 9) if cache else None,
                                  legacy=legacy)

    def test_names_are_checked_before_anything_is_asked(self):
        blobs = self.blobs()
        for name in ('../x', 'A' * 64, 'a' * 63, 'a' * 64 + '/x', None):
            with self.subTest(name=name), self.assertRaises(ValueError):
                blobs.exists(name)
        with self.assertRaises(ValueError):
            self.blobs('maplayers').exists('a' * 64 + '.zip')
        self.assertEqual(self.bucket.calls, [])

    def test_what_exists_is_asked_once_and_what_is_missing_for_a_while(self):
        blobs = self.blobs()
        name = sha(b'one')
        self.assertFalse(blobs.exists(name))
        self.assertFalse(blobs.exists(name))
        self.assertEqual(len(self.bucket.calls), 1)                        # missing: remembered for ten minutes
        blobs.put_bytes(name, b'one')
        self.assertTrue(blobs.exists(name))
        self.assertTrue(blobs.exists(name))
        self.assertEqual([c[0] for c in self.bucket.calls], ['HEAD', 'PUT'])

    def test_reading_through_the_cache(self):
        blobs = self.blobs()
        name = sha(b'two')
        blobs.put_bytes(name, b'two')                                       # written to the cache too
        self.assertEqual(blobs.get_bytes(name), b'two')
        self.assertEqual(Path(blobs.local_path(name)).read_bytes(), b'two')
        self.assertFalse(any(c[0] == 'GET' for c in self.bucket.calls))
        shutil.rmtree(os.path.join(self.scratch, 'cache'))
        self.assertEqual(Path(blobs.local_path(name)).read_bytes(), b'two')   # fetched once on a miss
        self.assertEqual(sum(1 for c in self.bucket.calls if c[0] == 'GET'), 1)

    def test_a_deletion_is_a_move_to_trash(self):
        blobs = self.blobs()
        name = sha(b'three')
        blobs.put_bytes(name, b'three')
        self.assertTrue(blobs.delete(name))
        day = datetime.now(timezone.utc).strftime('%Y-%m-%d')
        self.assertEqual(self.bucket.keys(), [f'trash/{day}/documents/{name}'])
        self.assertFalse(blobs.exists(name))
        self.assertIsNone(blobs.local_path(name))
        self.assertFalse(blobs.delete(name))

    def test_the_old_folder_is_read_until_files_are_moved(self):
        legacy = stores.LocalBlobs('documents', os.path.join(self.scratch, 'old'))
        name = sha(b'four')
        legacy.put_bytes(name, b'four')
        blobs = self.blobs(legacy=legacy)
        self.assertTrue(blobs.exists(name))
        self.assertEqual(blobs.get_bytes(name), b'four')
        self.assertEqual(blobs.size(name), 4)
        self.assertTrue(blobs.local_path(name).startswith(legacy.root))
        self.assertTrue(blobs.delete(name))
        self.assertFalse(legacy.exists(name))

    def test_a_long_link_is_the_same_all_through_its_window(self):
        blobs = self.blobs('maplayers', cache=False)
        name = sha(b'five') + '.pmtiles'
        blobs.put_bytes(name, b'five')
        start = stores.window_start(time.time())
        one = blobs.link(name, 3600, now=start + 10)
        two = blobs.link(name, 3600, now=start + stores.WINDOW_S - 10)
        three = blobs.link(name, 3600, now=start + stores.WINDOW_S + 10)
        self.assertEqual(one, two)
        self.assertNotEqual(one, three)
        self.assertEqual(dict(parse_qsl(urlsplit(one).query))['X-Amz-Expires'], str(2 * stores.WINDOW_S))
        self.assertEqual(requests.get(one, headers={'Range': 'bytes=1-2'}).content, b'iv')
        download = blobs.link(name, 600, download_name='HAWK é.mbtiles')
        answer = requests.get(download)
        self.assertEqual(answer.content, b'five')
        self.assertIsNone(blobs.link(sha(b'none') + '.pmtiles', 3600))

    def test_a_local_link_and_its_token(self):
        local = stores.LocalBlobs('maplayers', os.path.join(self.scratch, 'here'))
        name = sha(b'six') + '.pmtiles'
        now = time.time()
        link = local.link(name, 3600, secret='s' * 32, now=now)
        token = link.split('/')[-1]
        self.assertTrue(stores.check_local_token('s' * 32, 'maplayers', name, token, now=now))
        self.assertFalse(stores.check_local_token('t' * 32, 'maplayers', name, token, now=now))
        self.assertFalse(stores.check_local_token('s' * 32, 'maplayers', sha(b'other') + '.pmtiles', token, now=now))
        self.assertFalse(stores.check_local_token('s' * 32, 'maplayers', name, token, now=now + 3 * stores.WINDOW_S))
        self.assertFalse(stores.check_local_token('s' * 32, 'maplayers', name, 'nonsense', now=now))


# -- The sweep -----------------------------------------------------------------------------------------------------------------------

class SweepTests(BucketCase):
    def fill(self, count, age_s):
        blobs = stores.BucketBlobs('documents', self.client)
        names = []
        for index in range(count):
            name = sha(str(index).encode())
            blobs.put_bytes(name, b'x')
            self.bucket.objects[f'documents/{name}']['modified'] = time.time() - age_s
            names.append(name)
        return blobs, names

    def test_what_nothing_names_and_is_old_enough_goes(self):
        blobs, names = self.fill(4, 7200)
        young = sha(b'young')
        blobs.put_bytes(young, b'y')
        taken = storage_sweep.run('documents', blobs, set(names[:3]), lambda n: n)
        self.assertEqual(taken, 1)
        self.assertEqual(sorted(n for n, _s, _m in blobs.list()), sorted(names[:3] + [young]))
        self.assertEqual(storage_sweep.last()['documents']['taken'], 1)

    def test_it_holds_back_rather_than_take_most_of_what_is_kept(self):
        blobs, names = self.fill(24, 7200)
        taken = storage_sweep.run('documents', blobs, set(names[:5]), lambda n: n)      # a database that names almost nothing
        self.assertEqual(taken, 0)
        self.assertEqual(len(list(blobs.list())), 24)
        self.assertIn('nothing was taken', storage_sweep.last()['documents']['held_back'])


# -- Moving the old folders into the bucket --------------------------------------------------------------------------------------------

class MigrateTests(BucketCase):
    def setUp(self):
        super().setUp()
        self.documents = os.path.join(self.scratch, 'documents')
        self.layers = os.path.join(self.scratch, 'maplayers')
        environ = patch.dict(os.environ, {**self.bucket.env(), 'DOCUMENTS_DIR': self.documents, 'MAP_LAYERS_DIR': self.layers,
                                          'STORAGE_CACHE_DIR': os.path.join(self.scratch, 'cache')})
        environ.start()
        self.addCleanup(environ.stop)
        os.environ.pop('SURVEY_ASSETS_DIR', None)
        storage.reset()
        self.addCleanup(storage.reset)
        self.pdf = b'%PDF-1.7 the OPORD'
        stores.LocalBlobs('documents', self.documents).put_bytes(sha(self.pdf), self.pdf)
        made = mbtiles(os.path.join(self.scratch, 'layer.mbtiles'), ellijay_tiles(),
                       {'name': 'HAWK', 'format': 'png', 'minzoom': '14', 'maxzoom': '14',
                        'bounds': '-84.37,34.74,-84.34,34.76'})
        self.layer = sha(Path(made).read_bytes())
        stores.LocalBlobs('maplayers', os.path.join(self.layers, 'files')).put_file(f'{self.layer}.mbtiles', made)

    def run_command(self, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            code = migrate.main(list(args))
        return code, out.getvalue()

    def test_a_dry_run_copies_nothing(self):
        code, said = self.run_command('migrate', '--dry-run')
        self.assertEqual(code, 0, said)
        self.assertEqual(self.bucket.keys(), [])
        self.assertIn(f'would copy {sha(self.pdf)}', said)
        self.assertIn(f'would make {self.layer}.pmtiles', said)

    def test_files_are_copied_a_pmtiles_made_and_a_second_run_finds_them_there(self):
        code, said = self.run_command('migrate')
        self.assertEqual(code, 0, said)
        self.assertEqual(self.bucket.keys(), sorted([f'documents/{sha(self.pdf)}', f'maplayers/{self.layer}.mbtiles',
                                                     f'maplayers/{self.layer}.pmtiles']))
        pdf = self.bucket.objects[f'documents/{sha(self.pdf)}']
        self.assertEqual((pdf['type'], pdf['disposition']), ('application/pdf', 'attachment'))
        from maplayers import pmtiles_file
        made = self.bucket.objects[f'maplayers/{self.layer}.pmtiles']['data']
        archive = pmtiles_file.Archive(lambda start, length: made[start:start + length])
        (z, x, row), tile = next(iter(ellijay_tiles().items()))
        self.assertEqual(archive.tile(z, x, (1 << z) - 1 - row), tile)
        self.assertTrue(os.path.exists(os.path.join(self.documents, sha(self.pdf)[:2], sha(self.pdf))))   # kept until asked
        code, said = self.run_command('migrate')
        self.assertIn('already in the bucket 1', said)
        code, said = self.run_command('migrate', '--remove-local')
        self.assertEqual(code, 0, said)
        self.assertFalse(os.path.exists(os.path.join(self.documents, sha(self.pdf)[:2], sha(self.pdf))))
        self.assertEqual(list(stores.LocalBlobs('maplayers', os.path.join(self.layers, 'files')).list()), [])

    def test_a_file_the_bucket_will_not_take_is_kept_here_and_said(self):
        self.bucket.down = True
        code, said = self.run_command('migrate', '--kind', 'documents', '--remove-local')
        self.assertEqual(code, 1)
        self.assertIn('FAILED', said)
        self.assertTrue(os.path.exists(os.path.join(self.documents, sha(self.pdf)[:2], sha(self.pdf))))

    def test_without_a_bucket_it_says_so(self):
        with patch.dict(os.environ, {'STORAGE_BACKEND': 'local'}):
            code, said = self.run_command('migrate')
        self.assertEqual(code, 2)
        self.assertIn('no bucket', said)

    def test_the_check_command(self):
        self.bucket.cors = ['https://ezpztac.app']
        code, said = self.run_command('check', '--origin', 'https://ezpztac.app')
        self.assertEqual(code, 0, said)
        self.assertIn('CORS lets https://ezpztac.app send pieces', said)
        self.assertEqual(self.bucket.keys(), [])                                   # leaves nothing behind
        self.assertEqual(self.bucket.uploads, {})
        code, said = self.run_command('check', '--origin', 'https://elsewhere.example')
        self.assertEqual(code, 1)
        self.assertIn('FAIL  CORS lets https://elsewhere.example', said)


# -- The local file route -------------------------------------------------------------------------------------------------------------

class LocalRouteTests(unittest.TestCase):
    def setUp(self):
        from flask import Flask

        from routes.storage_routes import storage_bp

        self.root = tempfile.mkdtemp(prefix='ezpz-storage-route-')
        self.addCleanup(shutil.rmtree, self.root, True)
        environ = patch.dict(os.environ, {'STORAGE_BACKEND': 'local', 'MAP_LAYERS_DIR': self.root})
        environ.start()
        self.addCleanup(environ.stop)
        from cors_config import configure_cors

        app = Flask(__name__)
        app.config['JWT_SECRET_KEY'] = 'k' * 40
        configure_cors(app, ['http://localhost:3000'])
        app.register_blueprint(storage_bp)
        self.client = app.test_client()
        self.name = sha(b'tiles') + '.pmtiles'
        self.local = storage.blobs('maplayers')
        self.local.put_bytes(self.name, b'0123456789')

    def test_a_link_is_read_by_range_from_any_origin(self):
        link = '/api' + self.local.link(self.name, 3600, secret='k' * 40)
        answer = self.client.get(link, headers={'Range': 'bytes=2-4'})
        self.assertEqual((answer.status_code, answer.data), (206, b'234'))
        self.assertEqual(answer.headers['Access-Control-Allow-Origin'], '*')
        self.assertEqual(answer.headers['Cache-Control'], 'private, max-age=86400')
        self.assertEqual(answer.headers['X-Content-Type-Options'], 'nosniff')

    def test_a_page_on_another_site_may_ask_for_a_range(self):
        link = '/api' + self.local.link(self.name, 3600, secret='k' * 40)
        preflight = self.client.options(link, headers={'Origin': 'http://localhost:3000', 'Access-Control-Request-Method': 'GET',
                                                       'Access-Control-Request-Headers': 'range'})
        self.assertEqual(preflight.headers['Access-Control-Allow-Origin'], 'http://localhost:3000')
        self.assertIn('range', preflight.headers.get('Access-Control-Allow-Headers', '').lower())

    def test_refusals(self):
        link = '/api' + self.local.link(self.name, 3600, secret='k' * 40)
        token = link.rsplit('/', 1)[1]
        self.assertEqual(self.client.get(link.replace(token, 'x.y')).status_code, 403)
        self.assertEqual(self.client.get(f'/api/storage-files/documents/{sha(b"a")}/{token}').status_code, 404)
        self.assertEqual(self.client.get(f'/api/storage-files/maplayers/..%2Fetc/{token}').status_code, 404)
        other = sha(b'gone') + '.pmtiles'
        gone = '/api' + self.local.link(other, 3600, secret='k' * 40)
        self.assertEqual(self.client.get(gone).status_code, 404)
        later = '/api' + self.local.link(self.name, 3600, secret='k' * 40, now=time.time() - 3 * stores.WINDOW_S)
        self.assertEqual(self.client.get(later).get_json()['code'], 'link_expired')


if __name__ == '__main__':
    unittest.main()
