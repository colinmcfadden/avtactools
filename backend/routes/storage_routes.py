"""Files kept on this machine, read by a signed link as a bucket's presigned URL would be (docs/STORAGE.md §2.6).

With local storage (a developer's machine, the tests), and with a bucket for a file still in its old folder (D6), a link a browser
reads with no token of its own (a map layer's PMTiles) is ``/api/storage-files/<kind>/<name>/<token>``: the token an HMAC of the kind,
the name and when it ends (``storage.stores.local_token``), checked here with no database. Ranges are answered, as a bucket answers
them, so a PMTiles reader works the same against either.
"""

from flask import Blueprint, current_app, jsonify, request, send_file

import storage
from storage import stores as storage_blobs

storage_bp = Blueprint('storage', __name__)

_TYPES = {'.pmtiles': 'application/vnd.pmtiles', '.mbtiles': 'application/octet-stream'}


def storage_unavailable(_error=None):
    """The answer to a request that needed the bucket while it did not answer: 503, try again (docs/STORAGE.md §5)."""
    return _gone('The file store cannot be reached just now. Try again in a minute.', 503, 'storage_unavailable')


def answer_storage_errors(blueprint):
    """Answer a ``StorageError`` raised in ``blueprint``'s routes with 503 ``storage_unavailable``, never a 500."""
    blueprint.register_error_handler(storage.StorageError, storage_unavailable)
    return blueprint


def _gone(message, status, code):
    response = jsonify({'error': message, 'code': code})
    response.status_code = status
    response.headers['Cache-Control'] = 'no-store'
    return response


@storage_bp.route('/api/storage-files/<kind>/<name>/<token>', methods=['GET'])
def stored_file(kind, name, token):
    """A kept file, for a signed link. Public: no JWT, no database."""
    if kind not in ('maplayers',):
        return _gone('Not found', 404, 'not_found')
    try:
        storage_blobs.check_name(kind, name)
    except ValueError:
        return _gone('Not found', 404, 'not_found')
    if not storage_blobs.check_local_token(current_app.config['JWT_SECRET_KEY'], kind, name, token):
        return _gone('This link has ended. Reload the map to get a new one.', 403, 'link_expired')
    local = storage.LocalBlobs(kind, storage.local_root(kind))
    path = local.local_path(name)
    if path is None:
        return _gone('That file is not on this server.', 404, 'gone')
    extension = name[name.rfind('.'):] if '.' in name else ''
    download = request.args.get('download')
    response = send_file(path, mimetype=_TYPES.get(extension, 'application/octet-stream'), conditional=True, etag=True,
                         max_age=None, as_attachment=bool(download), download_name=(download or name)[:120])
    response.headers['Cache-Control'] = 'private, max-age=86400'
    response.headers['X-Content-Type-Options'] = 'nosniff'
    response.headers['Access-Control-Allow-Origin'] = '*'          # read by fetch from the web's origin, as the bucket's CORS allows
    response.headers['Access-Control-Expose-Headers'] = 'ETag, Content-Range, Content-Length, Accept-Ranges'
    return response
