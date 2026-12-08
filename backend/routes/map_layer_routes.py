"""Imported map layers: uploads in pieces, the Library's layers (synced like a document), and their tiles by signed link
(docs/MAP_LAYERS.md §6).

A layer is an MBTiles we wrote, kept by its hash in the layers' store (``maplayers.files``); the record holds the JSON that names it
(``layer_data``). The server makes every layer, from an upload converted in a process of its own (``maplayers.jobs``), so a client
never sends a layer's content, only a file, a name, a rename or a deletion. Every route but the signed ones needs ``map_layers``; a
Library write needs ``cloud_save`` too, as any saved record does. Uploads into a pack are these same routes with ``pack`` and ``item``
(``routes/pack_routes.py`` keeps the item).
"""

from datetime import datetime, timezone

from flask import Blueprint, current_app, jsonify, redirect, request, send_file
from flask_jwt_extended import get_jwt_identity, jwt_required
from sqlalchemy import func
from sqlalchemy.exc import IntegrityError

import storage
import sync_support as sync
from entitlements import has_feature, require_feature
from maplayers import access, core, files, jobs, serve
from storage import usage as storage_usage
from models import SavedMapLayer, User, db
from routes.storage_routes import answer_storage_errors

map_layers_bp = Blueprint('map_layers', __name__)
answer_storage_errors(map_layers_bp)

MAX_LINKS = 200


def _error(message, status, code, **extra):
    return jsonify({'error': message, 'code': code, **extra}), status


def _private(response, store=True):
    # An account's own: Flask's defaults would let Cloudflare keep one person's answer for another (AGENTS.md §14).
    response.headers['Cache-Control'] = 'private, no-store' if store else 'private, max-age=86400'
    return response


def summary(layer):
    return {
        'id': layer.id,
        'name': layer.name,
        'bytes': layer.tiles_bytes,
        'source_type': layer.source_type,
        'data': layer.layer_data,
        'created_at': layer.created_at.isoformat(),
        'updated_at': layer.updated_at.isoformat(),
        **sync.sync_fields(layer),
    }


def _live(user_id, layer_id, fresh=False):
    query = SavedMapLayer.query.filter_by(id=layer_id, user_id=user_id, deleted_at=None)
    if fresh:
        query = query.execution_options(populate_existing=True).with_for_update()
    return query.first()


def library_use(user_id):
    """``(layers, bytes)`` of the caller's live Library."""
    count, used = (db.session.query(func.count(SavedMapLayer.id), func.coalesce(func.sum(SavedMapLayer.tiles_bytes), 0))
                   .filter(SavedMapLayer.user_id == user_id, SavedMapLayer.deleted_at.is_(None)).one())
    return count, int(used or 0)


def library_full():
    return core.MapLayerError(f'Your Library has no room for this map layer ({core.LIBRARY_MAX_LAYERS} layers or 5 GB): '
                              'delete one first.', 'library_full', 413)


def library_refusal(user_id, adding_bytes):
    count, used = library_use(user_id)
    if count + 1 > core.LIBRARY_MAX_LAYERS or used + adding_bytes > core.LIBRARY_MAX_BYTES:
        return library_full()
    return None


def new_record(user_id, name, data, client_uuid=None):
    """A Library record naming ``data``'s file. The caller holds ``files.held()``, stamps and commits."""
    tiles = data['tiles']
    return SavedMapLayer(user_id=user_id, name=name, layer_data=data, tiles_sha256=tiles['sha256'], tiles_bytes=tiles['bytes'],
                         source_type=core.source_type_of(data), client_uuid=client_uuid or sync.new_client_uuid())


# -- Keeping what a job made ---------------------------------------------------------

def complete(upload, tiles, out_path):
    """What ``maplayers.jobs`` calls once a conversion has made a file: the Library's record or the pack's item, the file moved
    into the store under the lock that commits the row naming it. Refusals are ``MapLayerError``s, said to the person in words;
    whatever was begun is rolled back."""
    try:
        return _complete(upload, tiles, out_path)
    except BaseException:
        db.session.rollback()
        raise


def _complete(upload, tiles, out_path):
    data = core.describe(tiles, upload['kind'], upload['file_name'], upload['size'])
    target = upload['target']
    if target.get('kind') == 'pack':
        from routes import pack_routes

        return pack_routes.complete_map_layer(upload, data, out_path)
    user_id = upload['user_id']
    with files.held():
        existing = SavedMapLayer.query.filter_by(user_id=user_id, client_uuid=target['client_uuid']).first()
        if existing is not None:
            # Made already (a job taken up again after a restart): the same record.
            return {'kind': 'library', 'id': existing.id, 'client_uuid': existing.client_uuid}
        refused = library_refusal(user_id, tiles['bytes'])
        if refused:
            raise refused
        record = new_record(user_id, upload['name'], data, target['client_uuid'])
        files.keep(out_path, tiles['sha256'], tiles)
        db.session.add(record)
        sync.stamp(record, user_id)
        try:
            db.session.commit()
        except IntegrityError:
            db.session.rollback()
            existing = SavedMapLayer.query.filter_by(user_id=user_id, client_uuid=target['client_uuid']).first()
            if existing is None:
                raise
            return {'kind': 'library', 'id': existing.id, 'client_uuid': existing.client_uuid}
    return {'kind': 'library', 'id': record.id, 'client_uuid': record.client_uuid}


# -- The Library ---------------------------------------------------------------------

@map_layers_bp.route('/api/map-layers', methods=['GET'])
@jwt_required()
@require_feature('map_layers')
def list_layers():
    user_id = int(get_jwt_identity())
    saved = SavedMapLayer.query.filter_by(user_id=user_id, deleted_at=None).order_by(SavedMapLayer.updated_at.desc()).all()
    return _private(jsonify([summary(layer) for layer in saved]))


@map_layers_bp.route('/api/map-layers/<int:layer_id>', methods=['GET'])
@jwt_required()
@require_feature('map_layers')
def get_layer(layer_id):
    layer = _live(int(get_jwt_identity()), layer_id)
    if not layer:
        return _error('Not found', 404, 'not_found')
    return _private(sync.with_etag(jsonify(summary(layer)), layer))


@map_layers_bp.route('/api/map-layers/<int:layer_id>', methods=['PUT'])
@jwt_required()
@require_feature('map_layers')
@require_feature('cloud_save')
def rename_layer(layer_id):
    """JSON ``{name}``: the one thing about a layer a person changes."""
    user_id = int(get_jwt_identity())
    layer = _live(user_id, layer_id, fresh=True)
    if not layer:
        return _error('Not found', 404, 'not_found')
    early = sync.check_precondition(layer, request, summary)
    if early is not None:
        return early
    body = request.get_json(silent=True)
    name = core.clean_name(body.get('name') if isinstance(body, dict) else None)
    if name is None:
        return _error(f'The name must be 1 to {core.MAX_NAME} characters.', 400, 'invalid_name')
    layer.name = name
    sync.stamp(layer, user_id, sync.idempotency_key(request))
    db.session.commit()
    return _private(sync.with_etag(jsonify(summary(layer)), layer))


@map_layers_bp.route('/api/map-layers/<int:layer_id>', methods=['DELETE'])
@jwt_required()
@require_feature('map_layers')
def delete_layer(layer_id):
    user_id = int(get_jwt_identity())
    layer = (SavedMapLayer.query.filter_by(id=layer_id, user_id=user_id)
             .execution_options(populate_existing=True).with_for_update().first())
    if not layer:
        return _error('Not found', 404, 'not_found')
    if layer.deleted_at is not None:
        return jsonify({'status': 'deleted'})
    early = sync.check_precondition(layer, request, summary)
    if early is not None:
        return early
    before = {layer.tiles_sha256} if layer.tiles_sha256 else set()
    # A tombstone, so a device that was offline learns of it; the file goes once nothing names it.
    layer.layer_data, layer.tiles_sha256, layer.tiles_bytes, layer.source_type, layer.name = {}, None, 0, None, ''
    sync.stamp(layer, user_id, sync.idempotency_key(request), deleted=True)
    db.session.commit()
    files.release(before)
    return jsonify({'status': 'deleted', 'revision': layer.revision})


# -- Uploads -------------------------------------------------------------------------

def _refusal(error):
    return _error(str(error), error.status, error.code)


def _storage_unavailable():
    response = jsonify({'error': 'The map layers\' storage cannot be reached just now. Try again in a minute.',
                        'code': 'storage_unavailable'})
    response.status_code = 503
    response.headers['Cache-Control'] = 'no-store'
    return response


def _me():
    return db.session.get(User, int(get_jwt_identity()))


def _done_answer(upload_or_none, result):
    return {'state': 'done', 'result': result, **({'id': upload_or_none['id']} if upload_or_none else {})}


@map_layers_bp.route('/api/map-layers/uploads', methods=['POST'])
@jwt_required()
@require_feature('map_layers')
def create_upload():
    """JSON ``{name?, file_name, size, client_uuid}`` for the Library, or ``{name?, file_name, size, pack, item}`` for a pack. The
    same ``client_uuid`` or ``item`` again is the same upload, or answers with what it made."""
    me = _me()
    body = request.get_json(silent=True)
    body = body if isinstance(body, dict) else {}
    size = body.get('size')
    if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
        return _error('Send the file\'s size in bytes.', 400, 'invalid_size')
    if size > core.MAX_UPLOAD_BYTES:
        return _error('A map layer can be at most 2 GB.', 413, 'file_too_large')
    file_name = body.get('file_name') if isinstance(body.get('file_name'), str) else ''
    if body.get('name') is None:
        name = core.default_name(file_name)
    else:
        name = core.clean_name(body.get('name'))
        if name is None:
            return _error(f'The name must be 1 to {core.MAX_NAME} characters.', 400, 'invalid_name')

    if body.get('pack') is not None:
        from routes import pack_routes

        target, refused = pack_routes.map_layer_upload_target(me, body.get('pack'), body.get('item'), size)
        if refused is not None:
            return refused
        if target.get('done') is not None:
            return _private(jsonify(_done_answer(None, target['done'])))
    else:
        if not has_feature(me, 'cloud_save'):
            return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
        client_uuid = sync.valid_client_uuid(body.get('client_uuid'))
        if client_uuid is None:
            return _error('client_uuid must be a UUID', 400, 'invalid_client_uuid')
        existing = SavedMapLayer.query.filter_by(user_id=me.id, client_uuid=client_uuid).first()
        if existing is not None:
            if existing.deleted_at is not None:
                return _error('That map layer was uploaded and has since been deleted.', 410, 'layer_deleted')
            return _private(jsonify(_done_answer(None, {'kind': 'library', 'id': existing.id, 'client_uuid': client_uuid})))
        refused = library_refusal(me.id, 0)
        if refused:
            return _refusal(refused)
        _count, used = library_use(me.id)
        if used + size > core.LIBRARY_MAX_BYTES * 2:
            # The file made is usually smaller than the upload, so the Library's own limit is asked when it is kept.
            return _refusal(library_full())
        target = {'kind': 'library', 'client_uuid': client_uuid}

    again = jobs.matching(me.id, target)
    if again is not None:
        return _private(jsonify(jobs.status(again)))
    if storage_usage.full(size):
        return _error(storage_usage.FULL_WORDS, 507, 'storage_full')
    try:
        upload = jobs.create(me.id, name, file_name, size, target)
    except core.MapLayerError as error:
        return _refusal(error)
    except storage.StorageError:
        return _storage_unavailable()
    return _private(jsonify(jobs.status(upload))), 201


@map_layers_bp.route('/api/map-layers/uploads', methods=['GET'])
@jwt_required()
@require_feature('map_layers')
def list_uploads():
    """The caller's uploads not ended, and those that ended in the last hour."""
    return _private(jsonify([jobs.status(upload) for upload in jobs.recent(int(get_jwt_identity()))]))


def _upload_or_404(upload_id):
    try:
        upload = jobs.find(int(get_jwt_identity()), upload_id)
    except core.MapLayerError:
        upload = None
    return upload


@map_layers_bp.route('/api/map-layers/uploads/<upload_id>', methods=['GET'])
@jwt_required()
@require_feature('map_layers')
def get_upload(upload_id):
    upload = _upload_or_404(upload_id)
    if upload is None:
        return _error('Not found', 404, 'not_found')
    try:
        return _private(jsonify(jobs.status(jobs.refreshed(upload))))
    except storage.StorageError:
        return _storage_unavailable()


@map_layers_bp.route('/api/map-layers/uploads/<upload_id>/chunks/<int:index>', methods=['PUT'])
@jwt_required()
@require_feature('map_layers')
def put_chunk(upload_id, index):
    """One piece, as the request's body (``application/octet-stream``)."""
    upload = _upload_or_404(upload_id)
    if upload is None:
        return _error('Not found', 404, 'not_found')
    request.max_content_length = core.CHUNK_BYTES + 1024
    try:
        upload = jobs.write_chunk(upload, index, request.stream, request.content_length)
    except core.MapLayerError as error:
        return _refusal(error)
    except storage.StorageError:
        return _storage_unavailable()
    return _private(jsonify({'id': upload['id'], 'received': upload['received'], 'chunks': upload['chunks']}))


@map_layers_bp.route('/api/map-layers/uploads/<upload_id>/parts', methods=['POST'])
@jwt_required()
@require_feature('map_layers')
def upload_parts(upload_id):
    """``{parts: [index, …]}``, for an upload with ``direct``: where the browser sends each piece straight to the bucket, good for an
    hour, each held to its piece's length (docs/STORAGE.md §2.3). At most 64 at once."""
    upload = _upload_or_404(upload_id)
    if upload is None:
        return _error('Not found', 404, 'not_found')
    body = request.get_json(silent=True)
    wanted = body.get('parts') if isinstance(body, dict) else None
    if (not isinstance(wanted, list) or not wanted or len(wanted) > 64
            or not all(isinstance(i, int) and not isinstance(i, bool) for i in wanted)):
        return _error('Send parts: a list of at most 64 piece numbers.', 400, 'invalid_parts')
    try:
        urls = jobs.part_links(upload, wanted)
    except core.MapLayerError as error:
        return _refusal(error)
    except storage.StorageError:
        return _storage_unavailable()
    return _private(jsonify({'id': upload['id'], 'parts': {str(i): url for i, url in urls.items()}}))


@map_layers_bp.route('/api/map-layers/uploads/<upload_id>/finish', methods=['POST'])
@jwt_required()
@require_feature('map_layers')
def finish_upload(upload_id):
    upload = _upload_or_404(upload_id)
    if upload is None:
        return _error('Not found', 404, 'not_found')
    try:
        upload = jobs.finish(upload)
    except core.MapLayerError as error:
        return _refusal(error)
    except storage.StorageError:
        return _storage_unavailable()
    return _private(jsonify(jobs.status(upload))), 202


@map_layers_bp.route('/api/map-layers/uploads/<upload_id>', methods=['DELETE'])
@jwt_required()
@require_feature('map_layers')
def cancel_upload(upload_id):
    upload = _upload_or_404(upload_id)
    if upload is None:
        return _error('Not found', 404, 'not_found')
    return _private(jsonify(jobs.status(jobs.cancel(upload))))


# -- Signed links ----------------------------------------------------------------------

@map_layers_bp.route('/api/map-layers/links', methods=['POST'])
@jwt_required()
def links():
    """``{files: [sha256, …]}``: for each the caller may see, ``{tiles, file}``, paths under the API's base that need no token of
    their own until ``expires``. A file the caller may not see is left out; one they may see that is not on this server is listed
    in ``missing``."""
    me = _me()
    body = request.get_json(silent=True)
    wanted = body.get('files') if isinstance(body, dict) else None
    if not isinstance(wanted, list) or len(wanted) > MAX_LINKS or not all(core.is_sha256(d) for d in wanted):
        return _error(f'Send files: a list of at most {MAX_LINKS} file hashes.', 400, 'invalid_files')
    secret = current_app.config['JWT_SECRET_KEY']
    answer, missing, ends = {}, [], serve.ends_for()
    try:
        for digest in sorted(access.files_seen_by(me, wanted)):
            if not files.has(digest):
                # Named by a record the caller may see, and not on this server (kept outside a mount and lost with a redeploy): said,
                # so the map can say so rather than draw nothing.
                missing.append(digest)
                continue
            value, ends = serve.token(secret, digest, me.id)
            answer[digest] = {'tiles': f'/map-layer-tiles/{digest}/{value}/{{z}}/{{x}}/{{y}}',
                              'file': f'/map-layer-files/{digest}/{value}/layer.mbtiles'}
            # Read by the browser by range, straight from where it is kept (docs/STORAGE.md §2.2): an absolute address in the
            # bucket, or one under the API's base on this machine. Left out for a layer kept before PMTiles.
            pmtiles = serve.pmtiles_link(digest, secret)
            if pmtiles:
                answer[digest]['pmtiles'] = pmtiles
    except storage.StorageError:
        return _storage_unavailable()
    expires = datetime.fromtimestamp(ends, timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    return _private(jsonify({'links': answer, 'missing': missing, 'expires': expires}))


def _signed(digest, value):
    if not serve.check(current_app.config['JWT_SECRET_KEY'], digest, value):
        response = jsonify({'error': 'This link has ended. Reload the map to get a new one.', 'code': 'link_expired'})
        response.status_code = 403
        response.headers['Cache-Control'] = 'no-store'
        return response
    return None


@map_layers_bp.route('/api/map-layer-tiles/<digest>/<token>/<int:z>/<int:x>/<int:y>', methods=['GET'])
def layer_tile(digest, token, z, x, y):
    """A tile, for a signed link. Public: no JWT, no database."""
    refused = _signed(digest, token)
    if refused is not None:
        return refused
    try:
        data = serve.tile(digest, z, x, y)
    except storage.StorageError:
        return _storage_unavailable()
    except LookupError:
        response = jsonify({'error': 'That map layer is not on this server.', 'code': 'gone'})
        response.status_code = 404
        response.headers['Cache-Control'] = 'no-store'
        return response
    if data is None:
        response = current_app.response_class(b'', status=404)
    else:
        response = current_app.response_class(data, mimetype=serve.content_type(data))
    response.headers['Cache-Control'] = 'private, max-age=86400'
    response.headers['X-Content-Type-Options'] = 'nosniff'
    return response


@map_layers_bp.route('/api/map-layer-files/<digest>/<token>/<name>', methods=['GET'])
def layer_file(digest, token, name):
    """The whole MBTiles, for a signed link: an attachment, ranges answered. The name the browser saves it under is ``?name=``."""
    refused = _signed(digest, token)
    if refused is not None:
        return refused
    wanted = core.clean_name(request.args.get('name')) or 'map layer'
    safe = ''.join(ch if ch.isalnum() or ch in ' ._()-' else ' ' for ch in wanted).strip()[:100] or 'map layer'
    try:
        # In the bucket, the browser is sent there: a download of up to 2 GB never crosses the VM (docs/STORAGE.md D3).
        there = serve.download_link(digest, f'{safe}.mbtiles', current_app.config['JWT_SECRET_KEY'])
    except storage.StorageError:
        return _storage_unavailable()
    if there:
        response = redirect(there, code=302)
        response.headers['Cache-Control'] = 'private, no-store'
        return response
    path = files.path_of(digest)
    if path is None:
        return _error('That map layer is not on this server.', 404, 'gone')
    response = send_file(path, mimetype='application/octet-stream', as_attachment=True, download_name=f'{safe}.mbtiles',
                         conditional=True, etag=True, max_age=None)
    response.headers['Cache-Control'] = 'private, no-store'
    response.headers['X-Content-Type-Options'] = 'nosniff'
    return response
