"""AWS Signature Version 4 for S3, written out rather than taken from boto3 (docs/STORAGE.md D2): the dozen calls the stores make,
signed in an ``Authorization`` header, and the presigned URLs a browser reads and uploads with.

Held to AWS's own published examples and to signatures botocore made for the same requests (``tests/test_storage.py``), and every
call the stores make goes through ``tests/fake_s3.py``, which checks the signature the way the bucket does, from the request as it
arrived. Stdlib only.
"""

from __future__ import annotations

import hashlib
import hmac
from datetime import datetime, timezone
from urllib.parse import quote

ALGORITHM = 'AWS4-HMAC-SHA256'
UNSIGNED = 'UNSIGNED-PAYLOAD'
EMPTY_SHA256 = hashlib.sha256(b'').hexdigest()


def encode(value: str, keep_slash: bool = False) -> str:
    """S3's URI encoding: everything but ``A-Z a-z 0-9 - _ . ~`` as %XX in upper case, ``/`` too unless ``keep_slash`` (a path)."""
    return quote(value, safe='-_.~/' if keep_slash else '-_.~')


def canonical_query(params) -> str:
    """The query string as it is signed: each key and value encoded, sorted by key and then value, ``key=value`` joined by ``&``."""
    pairs = sorted((encode(str(k)), encode('' if v is None else str(v))) for k, v in params)
    return '&'.join(f'{k}={v}' for k, v in pairs)


def _trim(value: str) -> str:
    return ' '.join(str(value).strip().split())


def canonical_request(method: str, path: str, params, headers: dict, payload_hash: str) -> tuple[str, str]:
    """``(canonical request, signed headers)``. ``path`` is the URI path already encoded (S3 encodes it once); ``headers`` are the
    ones signed, by any case."""
    lowered = {name.lower(): _trim(value) for name, value in headers.items()}
    names = sorted(lowered)
    canonical_headers = ''.join(f'{name}:{lowered[name]}\n' for name in names)
    signed = ';'.join(names)
    return '\n'.join([method, path, canonical_query(params), canonical_headers, signed, payload_hash]), signed


def signing_key(secret: str, day: str, region: str, service: str = 's3') -> bytes:
    key = hmac.new(f'AWS4{secret}'.encode('utf-8'), day.encode('utf-8'), hashlib.sha256).digest()
    for part in (region, service, 'aws4_request'):
        key = hmac.new(key, part.encode('utf-8'), hashlib.sha256).digest()
    return key


def _stamp(at: datetime) -> tuple[str, str]:
    at = at.astimezone(timezone.utc)
    return at.strftime('%Y%m%dT%H%M%SZ'), at.strftime('%Y%m%d')


def string_to_sign(stamp: str, scope: str, request: str) -> str:
    return '\n'.join([ALGORITHM, stamp, scope, hashlib.sha256(request.encode('utf-8')).hexdigest()])


def sign_headers(*, method: str, path: str, params, headers: dict, payload_hash: str, access_key: str, secret: str,
                 region: str, at: datetime | None = None) -> dict:
    """The headers to send: ``headers`` with ``x-amz-date``, ``x-amz-content-sha256`` and ``Authorization`` added. ``headers`` must
    hold ``host``; every header given is signed."""
    stamp, day = _stamp(at or datetime.now(timezone.utc))
    signed_headers = {**headers, 'x-amz-date': stamp, 'x-amz-content-sha256': payload_hash}
    request, signed = canonical_request(method, path, params, signed_headers, payload_hash)
    scope = f'{day}/{region}/s3/aws4_request'
    signature = hmac.new(signing_key(secret, day, region), string_to_sign(stamp, scope, request).encode('utf-8'),
                         hashlib.sha256).hexdigest()
    signed_headers['Authorization'] = (f'{ALGORITHM} Credential={access_key}/{scope}, SignedHeaders={signed}, '
                                       f'Signature={signature}')
    return signed_headers


def presign(*, method: str, path: str, params, headers: dict, access_key: str, secret: str, region: str, expires: int,
            at: datetime | None = None) -> str:
    """The query string of a presigned URL (with ``params`` in it): good from ``at`` for ``expires`` seconds. ``headers`` are signed
    and must be sent as given (``host`` always; ``content-length`` to hold an upload to its size). The payload is not signed."""
    stamp, day = _stamp(at or datetime.now(timezone.utc))
    scope = f'{day}/{region}/s3/aws4_request'
    names = ';'.join(sorted(name.lower() for name in headers))
    query = list(params) + [
        ('X-Amz-Algorithm', ALGORITHM),
        ('X-Amz-Credential', f'{access_key}/{scope}'),
        ('X-Amz-Date', stamp),
        ('X-Amz-Expires', str(int(expires))),
        ('X-Amz-SignedHeaders', names),
    ]
    request, _signed = canonical_request(method, path, query, headers, UNSIGNED)
    signature = hmac.new(signing_key(secret, day, region), string_to_sign(stamp, scope, request).encode('utf-8'),
                         hashlib.sha256).hexdigest()
    return canonical_query(query + [('X-Amz-Signature', signature)])
