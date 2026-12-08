"""The calls the stores make to an S3-compatible bucket (Cloudflare R2 in production; docs/STORAGE.md), over ``requests``.

Path-style addresses (``<endpoint>/<bucket>/<key>``), which R2 and MinIO take. Every body sent is signed (its SHA-256) and carries
``Content-MD5``, so the bucket refuses one damaged on the way. A call that met no answer, or a 5xx, is tried three times; one the bucket
refused is a ``StorageError`` with S3's code; one that could not be made at all is ``StorageUnavailable``.

XML answers are parsed with the standard library: they come from our own bucket, and expat neither fetches external entities nor
expands a billion laughs since 2.4.1.
"""

from __future__ import annotations

import base64
import hashlib
import logging
import time
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from urllib.parse import urlsplit

import requests

from . import sigv4

log = logging.getLogger(__name__)

PART_BYTES = 64 * 1024 * 1024          # a server-side upload's parts; R2 wants every part but the last the same size
SINGLE_PUT_MAX = PART_BYTES            # larger files go up in parts
CONNECT_TIMEOUT_S = 10
READ_TIMEOUT_S = 120
RETRY_AFTER_S = (0.5, 2, 5)


class StorageError(Exception):
    """The bucket refused a call: ``status`` and S3's ``code``."""

    def __init__(self, message, status=None, code=None):
        super().__init__(message)
        self.status = status
        self.code = code


class StorageUnavailable(StorageError):
    """The bucket could not be reached, or kept answering 5xx."""


@dataclass(frozen=True)
class Listed:
    key: str
    size: int
    modified: float            # epoch seconds


@dataclass(frozen=True)
class Part:
    number: int
    etag: str
    size: int


def _local(tag: str) -> str:
    return tag.rsplit('}', 1)[-1]


def _children(element, name):
    return [child for child in element if _local(child.tag) == name]


def _text(element, name, default=None):
    for child in element:
        if _local(child.tag) == name:
            return child.text if child.text is not None else ''
    return default


def _when(text) -> float:
    try:
        return datetime.fromisoformat(text.replace('Z', '+00:00')).timestamp()
    except (AttributeError, ValueError):
        return 0.0


def _md5(data: bytes) -> str:
    return base64.b64encode(hashlib.md5(data).digest()).decode('ascii')  # noqa: S324 - what S3 asks for, not a security hash


class S3Client:
    def __init__(self, endpoint: str, bucket: str, access_key: str, secret: str, region: str = 'auto', session=None):
        parts = urlsplit(endpoint.rstrip('/'))
        if parts.scheme not in ('https', 'http') or not parts.netloc:
            raise ValueError('S3_ENDPOINT must be an http(s) address')
        self.base = f'{parts.scheme}://{parts.netloc}'
        self.host = parts.netloc
        self.bucket = bucket
        self.access_key = access_key
        self.secret = secret
        self.region = region or 'auto'
        self.session = session or requests.Session()

    # -- The plumbing ------------------------------------------------------------------

    def _path(self, key: str | None) -> str:
        path = f'/{self.bucket}' if key is None else f'/{self.bucket}/{key}'
        return sigv4.encode(path, keep_slash=True)

    def _call(self, method, key=None, params=(), headers=None, body=b'', ok=(200,), stream=False, retry=True):
        params = list(params)
        path = self._path(key)
        payload = body if isinstance(body, bytes) else b''
        headers = dict(headers or {})
        if body:
            headers['Content-MD5'] = _md5(payload)
        url = self.base + path + (f'?{sigv4.canonical_query(params)}' if params else '')
        attempts = len(RETRY_AFTER_S) + 1 if retry else 1
        last = None
        for attempt in range(attempts):
            signed = sigv4.sign_headers(method=method, path=path, params=params, headers={'host': self.host, **headers},
                                        payload_hash=hashlib.sha256(payload).hexdigest(), access_key=self.access_key,
                                        secret=self.secret, region=self.region)
            signed.pop('host')
            try:
                response = self.session.request(method, url, headers=signed, data=payload or None, stream=stream,
                                                timeout=(CONNECT_TIMEOUT_S, READ_TIMEOUT_S))
            except requests.RequestException as error:
                last = StorageUnavailable(f'The bucket could not be reached ({type(error).__name__}).')
            else:
                if response.status_code in ok:
                    return response
                if response.status_code < 500:
                    raise self._refusal(response)
                last = StorageUnavailable(f'The bucket answered {response.status_code}.', response.status_code)
                response.close()
            if attempt < attempts - 1:
                time.sleep(RETRY_AFTER_S[attempt])
        raise last

    @staticmethod
    def _refusal(response) -> StorageError:
        code = None
        try:
            root = ET.fromstring(response.content or b'<x/>')
            code = _text(root, 'Code')
        except ET.ParseError:
            pass
        return StorageError(f'The bucket refused the call ({response.status_code} {code or ""}).'.replace(' )', ')'),
                            response.status_code, code)

    @staticmethod
    def _xml(response):
        root = ET.fromstring(response.content)
        if _local(root.tag) == 'Error':
            # CompleteMultipartUpload can answer 200 with an error in its body.
            raise StorageError(f'The bucket refused the call ({_text(root, "Code")}).', 200, _text(root, 'Code'))
        return root

    # -- Objects -----------------------------------------------------------------------

    def put_bytes(self, key: str, data: bytes, content_type: str | None = None, disposition: str | None = None) -> None:
        headers = {}
        if content_type:
            headers['Content-Type'] = content_type
        if disposition:
            headers['Content-Disposition'] = disposition
        self._call('PUT', key, headers=headers, body=data)

    def put_file(self, key: str, path: str, size: int, content_type=None, disposition=None, progress=None) -> None:
        """A file from this machine's disk: in one request up to ``SINGLE_PUT_MAX``, else in parts of ``PART_BYTES``."""
        if size <= SINGLE_PUT_MAX:
            with open(path, 'rb') as source:
                self.put_bytes(key, source.read(), content_type, disposition)
            if progress:
                progress(size, size)
            return
        upload_id = self.create_multipart(key, content_type, disposition)
        try:
            parts, sent = [], 0
            with open(path, 'rb') as source:
                number = 1
                while True:
                    data = source.read(PART_BYTES)
                    if not data:
                        break
                    parts.append(Part(number, self.upload_part(key, upload_id, number, data), len(data)))
                    sent += len(data)
                    if progress:
                        progress(sent, size)
                    number += 1
            self.complete_multipart(key, upload_id, parts)
        except BaseException:
            try:
                self.abort_multipart(key, upload_id)
            except StorageError:
                pass
            raise

    def get(self, key: str, start: int | None = None, length: int | None = None) -> bytes | None:
        """The object's bytes, or a range of them; None when there is no such object."""
        headers = {}
        if start is not None:
            end = '' if length is None else str(start + length - 1)
            headers['Range'] = f'bytes={start}-{end}'
        try:
            response = self._call('GET', key, headers=headers, ok=(200, 206))
        except StorageError as error:
            if error.status == 404:
                return None
            raise
        return response.content

    def download(self, key: str, path: str) -> bool:
        """The object written to ``path``; False when there is no such object."""
        try:
            response = self._call('GET', key, ok=(200,), stream=True)
        except StorageError as error:
            if error.status == 404:
                return False
            raise
        try:
            with open(path, 'wb') as out:
                for chunk in response.iter_content(1024 * 1024):
                    out.write(chunk)
        except requests.RequestException as error:
            raise StorageUnavailable(f'The download stopped part way ({type(error).__name__}).') from error
        finally:
            response.close()
        return True

    def head(self, key: str) -> dict | None:
        """``{size, modified, etag}``, or None when there is no such object."""
        try:
            response = self._call('HEAD', key)
        except StorageError as error:
            if error.status == 404:
                return None
            raise
        modified = response.headers.get('Last-Modified')
        try:
            when = parsedate_to_datetime(modified).timestamp() if modified else 0.0
        except (TypeError, ValueError):
            when = 0.0
        return {'size': int(response.headers.get('Content-Length') or 0), 'modified': when,
                'etag': response.headers.get('ETag', '')}

    def delete(self, key: str) -> None:
        self._call('DELETE', key, ok=(200, 204, 404))

    def copy(self, source_key: str, key: str) -> None:
        source = sigv4.encode(f'/{self.bucket}/{source_key}', keep_slash=True)
        self._xml(self._call('PUT', key, headers={'x-amz-copy-source': source}))

    def list(self, prefix: str):
        """Every object under ``prefix``, as ``Listed``s, a page of 1,000 at a time."""
        token = None
        while True:
            params = [('list-type', '2'), ('prefix', prefix)] + ([('continuation-token', token)] if token else [])
            root = self._xml(self._call('GET', None, params=params))
            for item in _children(root, 'Contents'):
                yield Listed(_text(item, 'Key'), int(_text(item, 'Size', '0') or 0), _when(_text(item, 'LastModified')))
            token = _text(root, 'NextContinuationToken')
            if _text(root, 'IsTruncated') != 'true' or not token:
                return

    # -- Multipart -----------------------------------------------------------------------

    def create_multipart(self, key: str, content_type=None, disposition=None) -> str:
        headers = {}
        if content_type:
            headers['Content-Type'] = content_type
        if disposition:
            headers['Content-Disposition'] = disposition
        root = self._xml(self._call('POST', key, params=[('uploads', '')], headers=headers))
        upload_id = _text(root, 'UploadId')
        if not upload_id:
            raise StorageError('The bucket gave no upload id.')
        return upload_id

    def upload_part(self, key: str, upload_id: str, number: int, data: bytes) -> str:
        response = self._call('PUT', key, params=[('partNumber', str(number)), ('uploadId', upload_id)], body=data)
        return response.headers.get('ETag', '')

    def list_parts(self, key: str, upload_id: str) -> list[Part] | None:
        """The parts the bucket holds, in order; None when there is no such upload (finished, aborted, or never made)."""
        parts, marker = [], None
        while True:
            params = [('uploadId', upload_id)] + ([('part-number-marker', marker)] if marker else [])
            try:
                root = self._xml(self._call('GET', key, params=params))
            except StorageError as error:
                if error.status == 404:
                    return None
                raise
            for item in _children(root, 'Part'):
                parts.append(Part(int(_text(item, 'PartNumber', '0')), _text(item, 'ETag', ''), int(_text(item, 'Size', '0'))))
            marker = _text(root, 'NextPartNumberMarker')
            if _text(root, 'IsTruncated') != 'true' or not marker:
                return sorted(parts, key=lambda p: p.number)

    def complete_multipart(self, key: str, upload_id: str, parts) -> None:
        body = '<CompleteMultipartUpload>' + ''.join(
            f'<Part><PartNumber>{p.number}</PartNumber><ETag>{p.etag.replace("&", "&amp;").replace("<", "&lt;")}</ETag></Part>'
            for p in sorted(parts, key=lambda p: p.number)) + '</CompleteMultipartUpload>'
        self._xml(self._call('POST', key, params=[('uploadId', upload_id)], body=body.encode('utf-8'),
                             headers={'Content-Type': 'application/xml'}))

    def abort_multipart(self, key: str, upload_id: str) -> None:
        self._call('DELETE', key, params=[('uploadId', upload_id)], ok=(200, 204, 404))

    def list_multipart(self, prefix: str):
        """``(key, upload_id, initiated)`` of every unfinished upload under ``prefix``."""
        key_marker = id_marker = None
        while True:
            params = [('uploads', ''), ('prefix', prefix)]
            if key_marker:
                params += [('key-marker', key_marker), ('upload-id-marker', id_marker or '')]
            root = self._xml(self._call('GET', None, params=params))
            for item in _children(root, 'Upload'):
                yield _text(item, 'Key'), _text(item, 'UploadId'), _when(_text(item, 'Initiated'))
            key_marker, id_marker = _text(root, 'NextKeyMarker'), _text(root, 'NextUploadIdMarker')
            if _text(root, 'IsTruncated') != 'true' or not key_marker:
                return

    # -- Presigned URLs -------------------------------------------------------------------

    def presign(self, method: str, key: str, expires: int, params=(), headers=None, at: datetime | None = None) -> str:
        """An address a browser uses with no credentials of its own. ``headers`` (besides ``host``) are signed, so the browser must
        send them as given."""
        path = self._path(key)
        query = sigv4.presign(method=method, path=path, params=list(params), headers={'host': self.host, **(headers or {})},
                              access_key=self.access_key, secret=self.secret, region=self.region, expires=expires,
                              at=at or datetime.now(timezone.utc))
        return f'{self.base}{path}?{query}'

    def presign_part(self, key: str, upload_id: str, number: int, size: int, expires: int = 3600) -> str:
        """A part's upload address, holding it to ``size`` bytes (the bucket refuses another length where it checks)."""
        return self.presign('PUT', key, expires, params=[('partNumber', str(number)), ('uploadId', upload_id)],
                            headers={'content-length': str(int(size))})
