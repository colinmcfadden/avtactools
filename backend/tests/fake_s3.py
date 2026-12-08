"""A small S3 for the tests (docs/STORAGE.md D2): the calls the stores make, served over real HTTP on 127.0.0.1, every request's
signature checked the way a bucket checks it, from the request as it arrived.

The signature check is written apart from ``storage.sigv4``: its own encoder and its own reading of the raw path, query and headers,
so a mistake in the signer shows as a refused request rather than being made twice. It keeps R2's rules where ours depend on them:
every part but the last the same size, at least ``min_part`` bytes; an upload part's signed ``content-length`` held to what arrived;
``Content-MD5`` checked. ``fail`` makes the next calls answer 503, and ``down`` makes every call do so.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import itertools
import threading
import time
from datetime import datetime, timezone
from email.utils import formatdate
from urllib.parse import parse_qsl, unquote
from xml.etree import ElementTree as ET
from xml.sax.saxutils import escape

from werkzeug.serving import WSGIRequestHandler, make_server
from werkzeug.wrappers import Request, Response

ACCESS_KEY = 'AKIDFAKES3TESTKEY'
SECRET = 'fake/secret+key=for-tests-only'
UNRESERVED = set('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~')


def _enc(text: str, keep_slash=False) -> str:
    out = []
    for byte in text.encode('utf-8'):
        ch = chr(byte)
        if ch in UNRESERVED or (keep_slash and ch == '/'):
            out.append(ch)
        else:
            out.append(f'%{byte:02X}')
    return ''.join(out)


def _hmac(key, text):
    return hmac.new(key, text.encode('utf-8'), hashlib.sha256).digest()


def _xml(body: str, status=200) -> Response:
    return Response('<?xml version="1.0" encoding="UTF-8"?>' + body, status=status, mimetype='application/xml')


def _error(code: str, status: int) -> Response:
    return _xml(f'<Error><Code>{code}</Code><Message>{code}</Message></Error>', status)


class _Quiet(WSGIRequestHandler):
    def log_request(self, *args, **kwargs):
        pass


def _iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')


class FakeS3:
    def __init__(self, bucket='ezpz-test', region='auto', min_part=5 * 1024 * 1024, page=1000):
        self.bucket = bucket
        self.region = region
        self.min_part = min_part
        self.page = page
        self.objects = {}          # key -> {data, type, disposition, modified, etag}
        self.uploads = {}          # upload id -> {key, parts: {n: (etag, data)}, initiated, type, disposition}
        self.calls = []            # (method, key, query) of every call that was signed right
        self.fail = 0              # answer the next n calls 503
        self.down = False
        self.enforce_length = True
        self.cors = []             # origins a preflight is answered for, as the bucket's CORS rules say ('*' for any)
        self._ids = itertools.count(1)
        self._lock = threading.Lock()
        self._server = None

    # -- Running ------------------------------------------------------------------------

    def start(self):
        self._server = make_server('127.0.0.1', 0, self, threaded=True, request_handler=_Quiet)
        threading.Thread(target=self._server.serve_forever, daemon=True).start()
        return self

    @property
    def endpoint(self):
        return f'http://127.0.0.1:{self._server.server_port}'

    def stop(self):
        if self._server:
            self._server.shutdown()

    def env(self):
        return {'STORAGE_BACKEND': 's3', 'S3_ENDPOINT': self.endpoint, 'S3_BUCKET': self.bucket, 'S3_REGION': self.region,
                'S3_ACCESS_KEY_ID': ACCESS_KEY, 'S3_SECRET_ACCESS_KEY': SECRET}

    def keys(self, prefix=''):
        return sorted(k for k in self.objects if k.startswith(prefix))

    # -- The signature ------------------------------------------------------------------------

    def _verify(self, request: Request, body: bytes):
        raw_path = request.environ.get('REQUEST_URI') or request.environ.get('RAW_URI') or request.path
        raw_path = raw_path.split('?', 1)[0]
        pairs = parse_qsl(request.query_string.decode('ascii'), keep_blank_values=True)
        query = dict(pairs)
        presigned = 'X-Amz-Signature' in query
        headers = {k.lower(): v for k, v in request.headers.items()}
        if presigned:
            credential = query.get('X-Amz-Credential', '')
            stamp = query.get('X-Amz-Date', '')
            signed_names = query.get('X-Amz-SignedHeaders', '')
            given = query.get('X-Amz-Signature', '')
            payload_hash = 'UNSIGNED-PAYLOAD'
            try:
                start = datetime.strptime(stamp, '%Y%m%dT%H%M%SZ').replace(tzinfo=timezone.utc).timestamp()
                expires = int(query.get('X-Amz-Expires', '0'))
            except ValueError:
                return 'AuthorizationQueryParametersError'
            if expires > 7 * 24 * 3600:
                return 'AuthorizationQueryParametersError'
            now = time.time()
            if now < start - 60:
                return 'RequestNotValidYet'
            if now > start + expires:
                return 'ExpiredRequest'
            pairs = [(k, v) for k, v in pairs if k != 'X-Amz-Signature']
        else:
            auth = headers.get('authorization', '')
            if not auth.startswith('AWS4-HMAC-SHA256 '):
                return 'AccessDenied'
            fields = dict(part.strip().split('=', 1) for part in auth[len('AWS4-HMAC-SHA256 '):].split(','))
            credential, signed_names, given = fields.get('Credential', ''), fields.get('SignedHeaders', ''), fields.get('Signature', '')
            stamp = headers.get('x-amz-date', '')
            payload_hash = headers.get('x-amz-content-sha256', '')
            if payload_hash != 'UNSIGNED-PAYLOAD' and payload_hash != hashlib.sha256(body).hexdigest():
                return 'XAmzContentSHA256Mismatch'
        parts = credential.split('/')
        if len(parts) != 5 or parts[0] != ACCESS_KEY or parts[2] != self.region or parts[3] != 's3' or parts[4] != 'aws4_request':
            return 'InvalidAccessKeyId'
        if not stamp.startswith(parts[1]):
            return 'SignatureDoesNotMatch'
        names = signed_names.split(';')
        if 'host' not in names:
            return 'SignatureDoesNotMatch'
        canonical_headers = ''
        for name in names:
            value = headers.get(name)
            if value is None:
                return 'SignatureDoesNotMatch'
            canonical_headers += f'{name}:{" ".join(value.strip().split())}\n'
        canonical_path = _enc(unquote(raw_path), keep_slash=True)
        canonical_query = '&'.join(f'{k}={v}' for k, v in sorted((_enc(k), _enc(v)) for k, v in pairs))
        canonical = '\n'.join([request.method, canonical_path, canonical_query, canonical_headers, signed_names, payload_hash])
        scope = '/'.join(parts[1:])
        to_sign = '\n'.join(['AWS4-HMAC-SHA256', stamp, scope, hashlib.sha256(canonical.encode('utf-8')).hexdigest()])
        key = _hmac(f'AWS4{SECRET}'.encode('utf-8'), parts[1])
        for part in (parts[2], parts[3], parts[4]):
            key = _hmac(key, part)
        expected = hmac.new(key, to_sign.encode('utf-8'), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, given):
            return 'SignatureDoesNotMatch'
        if self.enforce_length and 'content-length' in names and int(headers.get('content-length') or 0) != len(body):
            return 'SignatureDoesNotMatch'
        return None

    # -- Serving ---------------------------------------------------------------------------------

    def __call__(self, environ, start_response):
        request = Request(environ)
        body = request.get_data()
        with self._lock:
            response = self._answer(request, body)
        origin = request.headers.get('Origin', '')
        if origin and request.method != 'OPTIONS' and (origin in self.cors or '*' in self.cors):
            response.headers['Access-Control-Allow-Origin'] = origin
            response.headers['Access-Control-Expose-Headers'] = 'ETag, Content-Range, Content-Length, Accept-Ranges'
        return response(environ, start_response)

    def _answer(self, request, body):
        if self.down:
            return _error('ServiceUnavailable', 503)
        if self.fail > 0:
            self.fail -= 1
            return _error('InternalError', 503)
        if request.method == 'OPTIONS':                  # a browser's preflight: never signed
            origin = request.headers.get('Origin', '')
            if origin and (origin in self.cors or '*' in self.cors):
                return Response('', 200, headers={'Access-Control-Allow-Origin': origin,
                                                  'Access-Control-Allow-Methods': 'GET, HEAD, PUT',
                                                  'Access-Control-Allow-Headers': '*', 'Access-Control-Expose-Headers': 'ETag'})
            return _error('AccessDenied', 403)
        refused = self._verify(request, body)
        if refused:
            return _error(refused, 403)
        path = unquote((request.environ.get('REQUEST_URI') or request.path).split('?', 1)[0]).lstrip('/')
        bucket, _, key = path.partition('/')
        if bucket != self.bucket:
            return _error('NoSuchBucket', 404)
        query = dict(parse_qsl(request.query_string.decode('ascii'), keep_blank_values=True))
        self.calls.append((request.method, key, tuple(sorted(k for k in query if not k.startswith('X-Amz-')))))
        if 'content-md5' in {k.lower() for k in request.headers.keys()}:
            if base64.b64encode(hashlib.md5(body).digest()).decode() != request.headers.get('Content-MD5'):
                return _error('BadDigest', 400)
        method = request.method
        if not key:
            if method == 'GET' and 'uploads' in query:
                return self._list_uploads(query)
            if method == 'GET':
                return self._list(query)
            return _error('NotImplemented', 501)
        if method == 'POST' and 'uploads' in query:
            upload_id = f'up{next(self._ids)}'
            self.uploads[upload_id] = {'key': key, 'parts': {}, 'initiated': time.time(),
                                       'type': request.headers.get('Content-Type'),
                                       'disposition': request.headers.get('Content-Disposition')}
            return _xml(f'<InitiateMultipartUploadResult><Bucket>{self.bucket}</Bucket><Key>{escape(key)}</Key>'
                        f'<UploadId>{upload_id}</UploadId></InitiateMultipartUploadResult>')
        if 'uploadId' in query:
            return self._multipart(method, key, query, body)
        if method == 'PUT' and request.headers.get('x-amz-copy-source'):
            source = unquote(request.headers['x-amz-copy-source']).lstrip('/').partition('/')[2]
            found = self.objects.get(source)
            if found is None:
                return _error('NoSuchKey', 404)
            self.objects[key] = {**found, 'modified': time.time()}
            return _xml(f'<CopyObjectResult><ETag>{found["etag"]}</ETag></CopyObjectResult>')
        if method == 'PUT':
            self.objects[key] = {'data': body, 'type': request.headers.get('Content-Type'),
                                 'disposition': request.headers.get('Content-Disposition'), 'modified': time.time(),
                                 'etag': f'"{hashlib.md5(body).hexdigest()}"'}
            return Response(b'', status=200, headers={'ETag': self.objects[key]['etag']})
        if method == 'DELETE':
            self.objects.pop(key, None)
            return Response(b'', status=204)
        found = self.objects.get(key)
        if found is None:
            return _error('NoSuchKey', 404) if method == 'GET' else Response(b'', status=404)
        headers = {'ETag': found['etag'], 'Last-Modified': formatdate(found['modified'], usegmt=True),
                   'Accept-Ranges': 'bytes', 'Content-Type': query.get('response-content-type') or found['type'] or 'binary/octet-stream'}
        disposition = query.get('response-content-disposition') or found['disposition']
        if disposition:
            headers['Content-Disposition'] = disposition
        data = found['data']
        if method == 'HEAD':
            return Response(data, status=200, headers=headers)  # werkzeug sends no body for a HEAD, and keeps the length
        wanted = request.headers.get('Range')
        if wanted and wanted.startswith('bytes='):
            first, _, last = wanted[6:].partition('-')
            start = int(first)
            end = min(int(last), len(data) - 1) if last else len(data) - 1
            if start >= len(data):
                return _error('InvalidRange', 416)
            return Response(data[start:end + 1], status=206,
                            headers={**headers, 'Content-Range': f'bytes {start}-{end}/{len(data)}'})
        return Response(data, status=200, headers=headers)

    def _list(self, query):
        prefix = query.get('prefix', '')
        keys = self.keys(prefix)
        start = int(query.get('continuation-token') or 0)
        page = keys[start:start + self.page]
        more = start + self.page < len(keys)
        items = ''.join(f'<Contents><Key>{escape(k)}</Key><Size>{len(self.objects[k]["data"])}</Size>'
                        f'<LastModified>{_iso(self.objects[k]["modified"])}</LastModified></Contents>' for k in page)
        token = f'<NextContinuationToken>{start + self.page}</NextContinuationToken>' if more else ''
        return _xml(f'<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>{self.bucket}</Name>'
                    f'<IsTruncated>{"true" if more else "false"}</IsTruncated>{token}{items}</ListBucketResult>')

    def _list_uploads(self, query):
        prefix = query.get('prefix', '')
        items = ''.join(f'<Upload><Key>{escape(u["key"])}</Key><UploadId>{i}</UploadId><Initiated>{_iso(u["initiated"])}</Initiated>'
                        '</Upload>' for i, u in sorted(self.uploads.items()) if u['key'].startswith(prefix))
        return _xml(f'<ListMultipartUploadsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated>'
                    f'{items}</ListMultipartUploadsResult>')

    def _multipart(self, method, key, query, body):
        upload = self.uploads.get(query['uploadId'])
        if upload is None or upload['key'] != key:
            return _error('NoSuchUpload', 404)
        if method == 'PUT':
            number = int(query.get('partNumber', '0'))
            if not 1 <= number <= 10000:
                return _error('InvalidArgument', 400)
            etag = f'"{hashlib.md5(body).hexdigest()}"'
            upload['parts'][number] = (etag, body)
            return Response(b'', status=200, headers={'ETag': etag})
        if method == 'GET':
            items = ''.join(f'<Part><PartNumber>{n}</PartNumber><ETag>{escape(e)}</ETag><Size>{len(d)}</Size></Part>'
                            for n, (e, d) in sorted(upload['parts'].items()))
            return _xml(f'<ListPartsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated>'
                        f'{items}</ListPartsResult>')
        if method == 'DELETE':
            del self.uploads[query['uploadId']]
            return Response(b'', status=204)
        if method == 'POST':
            root = ET.fromstring(body)
            listed = [(int(p.find('PartNumber').text), p.find('ETag').text) for p in root.findall('Part')]
            if not listed or [n for n, _e in listed] != sorted(n for n, _e in listed):
                return _error('InvalidPartOrder', 400)
            chunks = []
            for index, (number, etag) in enumerate(listed):
                held = upload['parts'].get(number)
                if held is None or held[0] != etag:
                    return _error('InvalidPart', 400)
                last = index == len(listed) - 1
                if not last and (len(held[1]) < self.min_part or len(held[1]) != len(upload['parts'][listed[0][0]][1])):
                    return _error('InvalidPart', 400)
                chunks.append(held[1])
            data = b''.join(chunks)
            self.objects[key] = {'data': data, 'type': upload['type'], 'disposition': upload['disposition'],
                                 'modified': time.time(), 'etag': f'"{hashlib.md5(data).hexdigest()}-{len(listed)}"'}
            del self.uploads[query['uploadId']]
            return _xml(f'<CompleteMultipartUploadResult><Key>{escape(key)}</Key></CompleteMultipartUploadResult>')
        return _error('NotImplemented', 501)
