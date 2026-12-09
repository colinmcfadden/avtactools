"""Mission packs: the packs, the operation stream every member edits through, the log, items, members and invites.

Every write takes the pack's row first (pack_support.lock), so changes are numbered
in one order per pack and a reader of ``GET /api/packs/<uuid>`` sees the items as
of one ``head_seq``. A write decides by the pack as it is once it holds that lock
(``_lock``), not as it was before. A pack the caller is not in is a 404: its existence
is not revealed. Everything needs the ``mission_packs`` entitlement. See docs/MISSION_PACKS.md.
"""

import copy
import json
import re
import uuid as uuid_lib
from contextlib import contextmanager, nullcontext

from flask import Blueprint, jsonify, request
from flask_jwt_extended import get_jwt_identity, jwt_required
from sqlalchemy import func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm.attributes import flag_modified

import notify
import pack_ops
import pack_support as packs
import sync_support as sync
from auth_rate_limit import check_rate_limits
from email_service import send_pack_added_email, send_pack_invite_email
from entitlements import account_active, has_feature, require_feature
from documents import core as document_core
from documents import files as document_files
from maplayers import core as layer_core
from maplayers import files as layer_files
from models import (
    MissionPack, MissionPackEvent, MissionPackInvite, MissionPackItem, MissionPackMember,
    SavedBrief, SavedDocument, SavedLZ, SavedMapLayer, SavedPointSet, SavedRoute, SavedThreatSet, User, db,
)
from routes import document_routes
from routes.auth import _normalize_email, _valid_email
from routes.storage_routes import answer_storage_errors

pack_bp = Blueprint('packs', __name__)
answer_storage_errors(pack_bp)

_CLIENT_OP_ID = re.compile(r'^[\x21-\x7e]{1,64}\Z')       # printable ASCII, as an Idempotency-Key
_CONTROL = re.compile(r'[\x00-\x1f\x7f]')
_KIND_WORDS = {'lz': 'LZ', 'route': 'routes', 'pointset': 'points', 'brief': 'brief', 'threatset': 'threats', 'document': 'document',
               'maplayer': 'map layer'}
# What a client may do to a document or a map layer: rename and remove it. The server makes one (a document's new version too: docs/
# DOCUMENTS.md §7, docs/MAP_LAYERS.md §6.5), from a file it checked.
_DOCUMENT_CLIENT_OPS = ('item.rename', 'item.delete')
_SERVER_MADE = ('document', 'maplayer')


def _files_of(kind, data):
    """The files an item of ``kind`` names in the store of its own: a document's or a map layer's."""
    if kind == 'document':
        return document_core.hashes_of(data)
    if kind == 'maplayer':
        return layer_core.hashes_of(data)
    return set()


@contextmanager
def _held():
    """Both stores' locks, for what copies or names files of either (always in this order: nothing takes them the other way)."""
    with document_files.held(), layer_files.held():
        yield


# -- Helpers --------------------------------------------------------------------

def _error(message, status, code=None, **extra):
    body = {'error': message}
    if code:
        body['code'] = code
    body.update(extra)
    response = jsonify(body)
    response.status_code = status
    return response


def _reply(body, status=200):
    response = jsonify(body)
    response.status_code = status
    # One team's working data, and it changes: never cached, never shared by an edge.
    response.headers['Cache-Control'] = 'private, no-store'
    return response


def _body():
    body = request.get_json(silent=True)
    return body if isinstance(body, dict) else {}


def _me():
    return db.session.get(User, int(get_jwt_identity()))


def clean_name(value):
    """A pack's or a team's name: trimmed, 1-100 characters, no control characters (it goes in email subjects)."""
    if not isinstance(value, str):
        return None
    name = value.strip()
    if not name or len(name) > 100 or _CONTROL.search(name):
        return None
    return name


def _refusal(role, need):
    """The answer to a caller with ``role`` (None: not in the pack, or it is gone) asking for what needs ``need``, or None."""
    if role is None:
        return _error('Not found', 404, 'pack_not_found')
    if need == 'edit' and role not in packs.EDIT_ROLES:
        return _read_only()
    if need == 'owner' and role != 'owner':
        return _error("Only the pack's owner can do that.", 403, 'owner_only')
    return None


def _load(pack_uuid, user_id, need=None):
    """``(pack, role, None)``, or ``(None, None, response)`` when the caller may not do this."""
    pack = packs.live_pack(pack_uuid)
    role = packs.role_of(pack, user_id) if pack is not None else None
    refused = _refusal(role, need)
    if refused:
        return None, None, refused
    return pack, role, None


def _lock(pack, user_id, need=None, touch=True):
    """Take the pack's lock, then decide again whether the caller may do this: ``(role, None)`` or ``(None, response)``.

    Every write calls this before it changes anything. What ``_load`` read may be out of date by then: whoever held
    the lock meanwhile may have deleted the pack, removed the caller, made them a viewer or handed the pack to
    someone else, and each of those holds the lock while it works. So the write is answered as the pack is now,
    with the refusal ``_load`` would give now (a bare 404 for a pack gone or someone no longer in it). Anything else
    the write decides by it reads after this too. A role that comes through a team is best effort: a change to a
    team's members does not take the lock of the packs shared with it (docs/MISSION_PACKS.md §7). ``touch=False``
    leaves the pack's ``updated_at`` as it was (``pack_support.lock``).
    """
    role = packs.role_of(pack, user_id) if packs.lock(pack, touch=touch) is not None else None
    refused = _refusal(role, need)
    if refused:
        return None, refused
    return role, None


def _read_only(**extra):
    return _error('You can view this pack but not change it.', 403, 'pack_read_only', **extra)


def _finished(pack, **extra):
    who = packs.names([pack.finished_by]).get(pack.finished_by) or 'its owner'
    return _error(
        f"This pack was finished by {who}. It is read-only for everyone until the owner reopens it.",
        423, 'pack_finished',
        finished_at=packs.iso(pack.finished_at), finished_by=packs.person(pack.finished_by, packs.names([pack.finished_by])),
        **extra,
    )


def _full(pack, user_id):
    return packs.pack_full(pack, user_id, packs.role_of(pack, user_id))


def _too_large(data):
    return len(json.dumps(data, separators=(',', ':'))) > packs.MAX_ITEM_BYTES


def _new_pack(owner, name, description, team_id=None, team_role='editor', pack_uuid=None):
    """A pack with its owner as a member and its first event. The caller commits."""
    pack = MissionPack(
        uuid=pack_uuid or str(uuid_lib.uuid4()), owner_id=owner.id, name=name, description=description,
        team_id=team_id, team_role=team_role, status='active', head_seq=0,
    )
    db.session.add(pack)
    db.session.flush()
    db.session.add(MissionPackMember(pack_id=pack.id, user_id=owner.id, role='owner', added_by=owner.id))
    packs.append(pack, owner, {'type': 'pack.create', 'name': name, 'team_id': team_id},
                 f'{packs.actor_name(owner)} created the pack.')
    return pack


def _add_item(pack, user, item_uuid, kind, name, data, summary, source=None):
    """A new item and its item.create event, on a locked pack. The caller commits."""
    payload = {'type': 'item.create', 'item': item_uuid, 'kind': kind, 'name': name, 'data': data}
    if source:
        payload['source'] = source
    event = packs.append(pack, user, payload, summary, item_uuid=item_uuid)
    item = MissionPackItem(
        pack_id=pack.id, uuid=item_uuid, kind=kind, name=name, data=copy.deepcopy(data), revision=1,
        change_seq=pack.head_seq, created_by=user.id if user else None, updated_by=user.id if user else None,
        source_kind=source['kind'] if source else None, source_uuid=source['uuid'] if source else None,
        source_revision=source['revision'] if source else None,
    )
    db.session.add(item)
    return item, event


def _rate_limited(scope, user_id, limit, window):
    retry_after = check_rate_limits([(scope, user_id, limit, window)])
    if not retry_after:
        return None
    response = _error('Too many invitations. Try again later.', 429, 'rate_limited')
    response.headers['Retry-After'] = str(retry_after)
    return response


# -- Packs ----------------------------------------------------------------------

@pack_bp.route('/api/packs', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def list_packs():
    user_id = int(get_jwt_identity())
    rows = packs.visible_packs(user_id).order_by(MissionPack.updated_at.desc(), MissionPack.id.desc()).all()
    return _reply({'packs': [packs.pack_summary(p, packs.role_of(p, user_id), user_id) for p in rows]})


@pack_bp.route('/api/packs', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def create_pack():
    me = _me()
    body = _body()
    name = clean_name(body.get('name'))
    if name is None:
        return _error('Give the pack a name of 1 to 100 characters.', 400, 'invalid_name')
    description = body.get('description', '')
    if not isinstance(description, str) or len(description) > packs.MAX_DESCRIPTION:
        return _error('The description must be text of 2,000 characters at most.', 400, 'invalid_description')

    team_id, team_role = body.get('team_id'), body.get('team_role', 'editor')
    if team_id is not None:
        if not isinstance(team_id, int) or isinstance(team_id, bool) or packs.team_role_of(team_id, me.id) is None:
            return _error("You can only share a pack with a team you are in.", 400, 'not_in_team')
        if team_role not in packs.GRANTABLE_ROLES:
            return _error('team_role must be editor or viewer.', 400, 'invalid_role')

    # A device that made the pack offline names it first; making it twice returns the first.
    pack_uuid = None
    if body.get('uuid') is not None:
        pack_uuid = sync.valid_client_uuid(body.get('uuid'))
        if pack_uuid is None:
            return _error('uuid must be a UUID', 400, 'invalid_uuid')
        existing = MissionPack.query.filter_by(uuid=pack_uuid).first()
        if existing is not None:
            if existing.owner_id == me.id and existing.deleted_at is None:
                return _reply(_full(existing, me.id))
            return _error('That uuid is taken.', 409, 'uuid_taken')

    pack = _new_pack(me, name, description.strip(), team_id, team_role if team_id else 'editor', pack_uuid)
    try:
        db.session.commit()
    except IntegrityError:
        db.session.rollback()
        existing = MissionPack.query.filter_by(uuid=pack_uuid).first() if pack_uuid else None
        if existing is None or existing.owner_id != me.id:
            raise
        pack = existing
    return _reply(_full(pack, me.id), 201)


@pack_bp.route('/api/packs/<pack_uuid>', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def get_pack(pack_uuid):
    user_id = int(get_jwt_identity())
    pack, role, refused = _load(pack_uuid, user_id)
    if refused:
        return refused
    # The items as of one head_seq: a writer holds the row until it commits, so this
    # waits for one in progress (FOR SHARE on Postgres; SQLite writes one at a time).
    db.session.execute(select(MissionPack.id).where(MissionPack.id == pack.id).with_for_update(read=True))
    db.session.refresh(pack)
    body = packs.pack_full(pack, user_id, role)
    db.session.commit()
    return _reply(body)


@pack_bp.route('/api/packs/<pack_uuid>/access', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def pack_access(pack_uuid):
    """Whether the caller may see the pack, and as whom: what the live service asks before it opens a socket."""
    me = _me()
    pack, role, refused = _load(pack_uuid, me.id)
    if refused:
        return refused
    return _reply({'role': role, 'status': pack.status, 'head_seq': pack.head_seq,
                   'user': {'id': me.id, 'name': me.name}})


@pack_bp.route('/api/packs/<pack_uuid>', methods=['PUT'])
@jwt_required()
@require_feature('mission_packs')
def update_pack(pack_uuid):
    me = _me()
    body = _body()
    sharing = 'team_id' in body or 'team_role' in body
    editing = 'name' in body or 'description' in body
    need = 'owner' if sharing else 'edit'
    pack, _role, refused = _load(pack_uuid, me.id, need=need)
    if refused:
        return refused

    changes = {}
    if 'name' in body:
        name = clean_name(body['name'])
        if name is None:
            return _error('Give the pack a name of 1 to 100 characters.', 400, 'invalid_name')
        changes['name'] = name
    if 'description' in body:
        if not isinstance(body['description'], str) or len(body['description']) > packs.MAX_DESCRIPTION:
            return _error('The description must be text of 2,000 characters at most.', 400, 'invalid_description')
        changes['description'] = body['description'].strip()

    _role, refused = _lock(pack, me.id, need)
    if refused:
        return refused
    share = {}
    if sharing:
        # What is left out stays as it is now, under the lock: the pack may have been shared elsewhere meanwhile.
        team_id = body.get('team_id', pack.team_id)
        team_role = body.get('team_role', pack.team_role)
        if team_id is not None and (not isinstance(team_id, int) or isinstance(team_id, bool)
                                    or packs.team_role_of(team_id, me.id) is None):
            return _error("You can only share a pack with a team you are in.", 400, 'not_in_team')
        if team_role not in packs.GRANTABLE_ROLES:
            return _error('team_role must be editor or viewer.', 400, 'invalid_role')
        share = {'team_id': team_id, 'team_role': team_role}
    if editing and pack.status == 'finished':
        return _finished(pack)
    who = packs.actor_name(me)
    if changes:
        before = pack.name
        for key, value in changes.items():
            setattr(pack, key, value)
        summary = (f'{who} renamed the pack from "{before}" to "{changes["name"]}".' if 'name' in changes
                   else f"{who} changed the pack's description.")
        packs.append(pack, me, {'type': 'pack.update', **changes}, summary)
    if share and (share['team_id'], share['team_role']) != (pack.team_id, pack.team_role):
        pack.team_id, pack.team_role = share['team_id'], share['team_role']
        team = packs.team_brief(pack.team_id)
        summary = (f'{who} shared the pack with the team "{team["name"]}" as {pack.team_role}s.' if team
                   else f'{who} stopped sharing the pack with a team.')
        packs.append(pack, me, {'type': 'pack.share', **share}, summary)
    db.session.commit()
    return _reply(_full(pack, me.id))


@pack_bp.route('/api/packs/<pack_uuid>', methods=['DELETE'])
@jwt_required()
@require_feature('mission_packs')
def delete_pack(pack_uuid):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    # A tombstone, so a device that asks learns it was deleted; everything in it is gone, its documents' files once nothing names them.
    document_hashes = document_files.pack_hashes(pack.id)
    layer_hashes = layer_files.pack_hashes(pack.id)
    for model in packs.PACK_CONTENT:
        model.query.filter_by(pack_id=pack.id).delete(synchronize_session=False)
    notify.withdraw(pack_uuid=pack.uuid)
    pack.name, pack.description, pack.team_id = '', '', None
    pack.deleted_at = packs.now()
    packs.announce_deleted(pack.uuid)
    db.session.commit()
    document_files.release(document_hashes)
    layer_files.release(layer_hashes)
    return _reply({'status': 'deleted'})


@pack_bp.route('/api/packs/<pack_uuid>/finish', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def finish_pack(pack_uuid):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    if pack.status != 'finished':
        pack.status, pack.finished_at, pack.finished_by = 'finished', packs.now(), me.id
        packs.append(pack, me, {'type': 'pack.finish'},
                     f'{packs.actor_name(me)} finished the pack. It is read-only for everyone.')
        for user_id in notify.people_in(pack):
            notify.add(user_id, 'pack_finished', pack=pack, actor=me, delay=notify.FINISH_DELAY)
        db.session.commit()
    return _reply(_full(pack, me.id))


@pack_bp.route('/api/packs/<pack_uuid>/reopen', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def reopen_pack(pack_uuid):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    if pack.status == 'finished':
        pack.status, pack.finished_at, pack.finished_by = 'active', None, None
        packs.append(pack, me, {'type': 'pack.reopen'}, f'{packs.actor_name(me)} reopened the pack.')
        # A finish not yet sent is never sent; one sent is no longer so, and every device takes it down.
        notify.withdraw(pack_uuid=pack.uuid, types=('pack_finished',))
        db.session.commit()
    return _reply(_full(pack, me.id))


@pack_bp.route('/api/packs/<pack_uuid>/duplicate', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def duplicate_pack(pack_uuid):
    """A new pack, owned by the caller, with a copy of every item. Works on a finished pack."""
    me = _me()
    source, _role, refused = _load(pack_uuid, me.id)
    if refused:
        return refused
    body = _body()
    name = clean_name(body['name']) if 'name' in body else clean_name(f'{source.name[:93]} (copy)')
    if name is None:
        return _error('Give the pack a name of 1 to 100 characters.', 400, 'invalid_name')

    # The items are read and the copy committed under the documents' files lock: an item removed meanwhile, or the pack deleted,
    # releases its files only once the copy names them, so they stay (docs/DOCUMENTS.md §5.3).
    with _held():
        pack = _new_pack(me, name, source.description or '')
        who = packs.actor_name(me)
        items = (MissionPackItem.query.filter_by(pack_id=source.id, deleted_at=None)
                 .order_by(MissionPackItem.created_at, MissionPackItem.id).all())
        for item in items:
            # Not linked to any library original: that link is only for whoever copied it in.
            _add_item(pack, me, item.uuid, item.kind, item.name, item.data,
                      f'{who} copied "{item.name}" from the pack "{source.name}".')
        db.session.commit()
    return _reply(_full(pack, me.id), 201)


# -- The operation stream and the log --------------------------------------------

def _default_summary(user, op, name_before):
    who = packs.actor_name(user)
    name = name_before or 'an item'
    if op['type'] == 'item.create':
        return f'{who} added the {_KIND_WORDS[op["kind"]]} "{op["name"]}".'
    if op['type'] == 'item.delete':
        return f'{who} removed "{name}".'
    if op['type'] == 'item.rename':
        return f'{who} renamed "{name}" to "{op["name"]}".'
    return f'{who} edited "{name}".'


def _only_briefs(ops, kinds):
    """True when every operation of the batch is on a brief item: one stored as a brief (``kinds``, uuid to kind,
    deleted items included), or one an earlier ``item.create`` of the batch makes as a brief. A brief is open to
    every member in every state of the pack (docs/MISSION_BRIEF.md §3), and nothing else is."""
    kinds = dict(kinds)
    for op in ops:
        if op['item'] not in kinds and op['type'] == 'item.create':
            kinds[op['item']] = op['kind']
        if kinds.get(op['item']) != 'brief':
            return False
    return True


def _result(event):
    return {'client_op_id': event.client_op_id, 'seq': event.seq, 'status': event.status, 'reason': event.reason}


@pack_bp.route('/api/packs/<pack_uuid>/ops', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def apply_ops(pack_uuid):
    """Apply a batch of operations in order: each is numbered, logged and applied, or logged as skipped.

    Each carries a ``client_op_id``; one the pack has already seen is answered from
    the log and not applied again, so a batch whose answer was lost is safe to send
    again. A malformed operation refuses the whole batch (400) before anything is
    applied. With ``base_seq``, the answer also carries every event after it, so
    the client can rebase its unconfirmed edits in one round trip.

    A resend can be refused although the pack took the batch the first time: the
    pack was finished (423), the caller made a viewer (403 ``pack_read_only``), or
    the batch grew by an edit that is too large (413).

    A batch whose every operation is on a brief item is the exception to the first two: briefing is for everyone in
    the pack, viewers included, and a finished pack is still briefed (docs/MISSION_BRIEF.md §3). A batch with any
    other operation in it is refused whole, as before, so a client sends brief edits in batches of their own. Those three refusals always
    carry ``taken``: the operations of this batch the log already has, the caller's
    own, in log order, each as its result would have been (possibly none). So the
    client keeps them as the pack's and offers back only the rest. Nothing is said
    to someone not in the pack (a bare 404), and a 400 says nothing either: it is
    decided from the operations alone, before the pack is looked at, and a batch the
    pack took is well formed when it is sent again as it was.

    Whether the caller is in the pack, as what, and whether the pack is still there are
    read again under the pack's lock (``_lock``), as every write does: a batch that
    waited for the lock is answered as the pack is now, not as it was when it arrived.
    """
    me = _me()
    body = request.get_json(silent=True)
    ops = body.get('ops') if isinstance(body, dict) else None
    if not isinstance(ops, list) or not 1 <= len(ops) <= packs.MAX_BATCH:
        return _error(f'Send "ops": a list of 1 to {packs.MAX_BATCH} operations.', 400, 'invalid_batch')
    base_seq = body.get('base_seq')
    if base_seq is not None and (not isinstance(base_seq, int) or isinstance(base_seq, bool) or base_seq < 0):
        return _error('base_seq must be a whole number, 0 or more.', 400, 'invalid_batch')

    seen = set()
    for index, op in enumerate(ops):
        def malformed(reason, index=index):
            return _error(f'Operation {index} is malformed ({reason}).', 400, 'invalid_op', index=index, reason=reason)
        if not isinstance(op, dict):
            return malformed('bad_op')
        client_op_id = op.get('client_op_id')
        if not isinstance(client_op_id, str) or not _CLIENT_OP_ID.match(client_op_id) or client_op_id in seen:
            return malformed('bad_client_op_id')
        seen.add(client_op_id)
        if op.get('type') not in pack_ops.CLIENT_OP_TYPES:
            return malformed('unknown_type')
        reason = pack_ops.validate(op)
        if reason:
            return malformed(reason)
        if op['type'] == 'item.create' and op['kind'] in _SERVER_MADE:
            return malformed('bad_kind')               # the server makes a document or a map layer, from a file it checked
        if 'summary' in op and not isinstance(op['summary'], str):
            return malformed('bad_summary')

    pack, _role, refused = _load(pack_uuid, me.id)
    if refused:
        return refused
    # Under the lock even for a viewer, so ``taken`` cannot miss a first send of this batch that is still being applied.
    role, refused = _lock(pack, me.id)
    if refused:
        return refused
    done = {e.client_op_id: e for e in MissionPackEvent.query.filter(
        MissionPackEvent.pack_id == pack.id, MissionPackEvent.client_op_id.in_(seen)).all()}
    # Plain values, made before a 413 below rolls the session back.
    taken = [_result(e) for e in sorted(done.values(), key=lambda e: e.seq) if e.user_id == me.id]
    # Deleted items too: a uuid is never reused.
    rows = {i.uuid: i for i in MissionPackItem.query.filter(
        MissionPackItem.pack_id == pack.id, MissionPackItem.uuid.in_({op['item'] for op in ops})).all()}
    # A document's content is the files the server checked: a client renames and removes one, never edits what it names.
    for index, op in enumerate(ops):
        row = rows.get(op['item'])
        if row is not None and row.kind in _SERVER_MADE and op['type'] not in _DOCUMENT_CLIENT_OPS:
            return _error(f'Operation {index} is malformed (bad_kind).', 400, 'invalid_op', index=index, reason='bad_kind')
    if (role not in packs.EDIT_ROLES or pack.status == 'finished') and \
            not _only_briefs(ops, {u: r.kind for u, r in rows.items()}):
        if role not in packs.EDIT_ROLES:
            return _read_only(taken=taken)
        return _finished(pack, taken=taken)
    state = {u: {'kind': r.kind, 'name': r.name, 'data': copy.deepcopy(r.data), 'deleted': r.deleted_at is not None}
             for u, r in rows.items()}

    results, created, applied = [], [], {}
    released, layers_released = set(), set()               # the files of documents and of map layers this batch removes
    for op in ops:
        if op['client_op_id'] in done:
            results.append(_result(done[op['client_op_id']]))
            continue
        payload = {k: v for k, v in op.items() if k not in ('client_op_id', 'summary')}
        name_before = state[op['item']]['name'] if op['item'] in state else None
        data_before = state[op['item']]['data'] if op['item'] in state else None
        status, reason = pack_ops.apply(state, payload)
        if status == pack_ops.APPLIED and op['type'] == 'item.delete' and state[op['item']]['kind'] == 'document':
            released |= document_core.hashes_of(data_before)
        if status == pack_ops.APPLIED and op['type'] == 'item.delete' and state[op['item']]['kind'] == 'maplayer':
            layers_released |= layer_core.hashes_of(data_before)
        summary = packs.clean_summary(op.get('summary')) or _default_summary(me, op, name_before)
        event = packs.append(pack, me, payload, summary, item_uuid=op['item'],
                             client_op_id=op['client_op_id'], status=status, reason=reason)
        if status == pack_ops.APPLIED:
            applied[op['item']] = applied.get(op['item'], 0) + 1
            rows.setdefault(op['item'], None)
            state[op['item']]['seq'] = pack.head_seq
        results.append(_result(event))
        created.append(event)

    for item_uuid, count in applied.items():
        after = state[item_uuid]
        if not after['deleted'] and _too_large(after['data']):
            db.session.rollback()
            return _error('That would make the item larger than 5 MB.', 413, 'item_too_large', item=item_uuid, taken=taken)
        row = rows[item_uuid]
        if row is None:
            row = MissionPackItem(pack_id=pack.id, uuid=item_uuid, kind=after['kind'], revision=0, created_by=me.id)
            db.session.add(row)
        row.name = after['name']
        row.data = after['data']
        flag_modified(row, 'data')
        row.revision = (row.revision or 0) + count
        row.change_seq = after['seq']
        row.updated_by = me.id
        row.updated_at = packs.now()
        if after['deleted'] and row.deleted_at is None:
            row.deleted_at = packs.now()
    db.session.commit()
    document_files.release(released)
    layer_files.release(layers_released)

    has_more = False
    if base_seq is not None:
        events = (MissionPackEvent.query.filter(MissionPackEvent.pack_id == pack.id, MissionPackEvent.seq > base_seq)
                  .order_by(MissionPackEvent.seq).limit(packs.MAX_PAGE + 1).all())
        has_more = len(events) > packs.MAX_PAGE
        events = events[:packs.MAX_PAGE]
    else:
        events = created
    return _reply({
        'head_seq': pack.head_seq,
        'results': results,
        'events': [packs.event_body(e) for e in events],
        'has_more': has_more,
    })


@pack_bp.route('/api/packs/<pack_uuid>/events', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def list_events(pack_uuid):
    """The log after ``since``, oldest first: what a client replays to catch up, and the History panel's lines."""
    user_id = int(get_jwt_identity())
    pack, _role, refused = _load(pack_uuid, user_id)
    if refused:
        return refused
    try:
        since = int(request.args.get('since', 0))
        limit = int(request.args.get('limit', packs.DEFAULT_PAGE))
    except ValueError:
        return _error('since and limit must be whole numbers.', 400, 'invalid_cursor')
    if since < 0 or limit < 1:
        return _error('since must be 0 or more and limit at least 1.', 400, 'invalid_cursor')
    limit = min(limit, packs.MAX_PAGE)
    rows = (MissionPackEvent.query.filter(MissionPackEvent.pack_id == pack.id, MissionPackEvent.seq > since)
            .order_by(MissionPackEvent.seq).limit(limit + 1).all())
    page = rows[:limit]
    return _reply({
        'events': [packs.event_body(e) for e in page],
        'cursor': page[-1].seq if page else since,
        'has_more': len(rows) > limit,
        'head_seq': pack.head_seq,
    })


@pack_bp.route('/api/packs/<pack_uuid>/seen', methods=['PUT'])
@jwt_required()
@require_feature('mission_packs')
def mark_pack_seen(pack_uuid):
    """How far the caller has looked: the newest event they have seen. It never goes back, so a tab with an
    older copy cannot undo another's. Any member, viewers and finished packs included. Not part of the log."""
    user_id = int(get_jwt_identity())
    seq = _body().get('seq')
    if not isinstance(seq, int) or isinstance(seq, bool) or seq < 0:
        return _error('seq must be a whole number, 0 or more.', 400, 'invalid_seq')
    pack, _role, refused = _load(pack_uuid, user_id)
    if refused:
        return refused
    row = packs.mark_seen(pack, user_id, seq)
    try:
        db.session.commit()
    except IntegrityError:
        # Two tabs made the first marker at once: the other's is there now, so move that one.
        db.session.rollback()
        row = packs.mark_seen(packs.live_pack(pack_uuid), user_id, seq)
        db.session.commit()
    return _reply({'seen_seq': row.seen_seq, 'seen_at': packs.iso(row.seen_at)})


# -- Items ----------------------------------------------------------------------

def _library_record(kind, user_id, source):
    model = packs.SOURCE_MODELS[kind]
    query = model.query.filter_by(user_id=user_id, deleted_at=None)
    if isinstance(source.get('id'), int) and not isinstance(source.get('id'), bool):
        return query.filter_by(id=source['id']).first()
    if isinstance(source.get('client_uuid'), str):
        return query.filter_by(client_uuid=source['client_uuid'].lower()).first()
    return None


def _threats_of_copy(data, item_uuid):
    """A set of threats as a copy of it is kept in a pack: each threat's id its own to this item. Everything finds a
    threat by its id across all the sets open at once, so a set copied in twice, or beside its Library duplicate, would
    otherwise be one set of threats moving together. The same original gives the same ids, so an update lands on them."""
    if not isinstance(data, dict) or not isinstance(data.get('threats'), list):
        return data
    prefix = f'{item_uuid}.'
    taken = set()

    def own(threat):
        if not isinstance(threat, dict) or isinstance(threat.get('id'), bool) or not isinstance(threat.get('id'), (str, int)):
            return threat
        was = str(threat['id'])
        # A copy of a copy (saved from a pack to the Library, then copied in) keeps one prefix, not a growing chain.
        made = prefix + was.rsplit('.', 1)[-1]
        if made in taken:
            made = prefix + was
        taken.add(made)
        return {**threat, 'id': made}

    return {**data, 'threats': [own(threat) for threat in data['threats']]}


def _routes_of_copy(pack, data, item_uuid, current=None):
    """A route set as a copy of it is kept in a pack: no route of it shares its id with a route of another of the pack's route
    sets, nor with another of its own. Every client finds a route by its id across all the sets open at once, so a route of one id
    in two sets was moved, deleted and drawn as one (DEC DRILL, 2026-12-04: one Library set copied in beside the records its routes
    came from). A route that would share one takes ``<id>~<the item's own letters>``, kept to one ``~`` however often it is copied
    on; one the copy already has keeps the id it has there (``current``, an update from the original), so an update lands on it."""
    if not isinstance(data, dict) or not isinstance(data.get('routes'), list):
        return data
    taken = set()
    others = MissionPackItem.query.filter(MissionPackItem.pack_id == pack.id, MissionPackItem.kind == 'route',
                                          MissionPackItem.deleted_at.is_(None), MissionPackItem.uuid != item_uuid)
    for other in others:
        routes = other.data.get('routes') if isinstance(other.data, dict) else None
        if isinstance(routes, list):
            taken.update(route['id'] for route in routes if isinstance(route, dict) and isinstance(route.get('id'), str))
    had = {}
    kept = current.get('routes') if isinstance(current, dict) else None
    for route in kept if isinstance(kept, list) else []:
        if isinstance(route, dict) and isinstance(route.get('id'), str):
            had.setdefault(route['id'].split('~', 1)[0], route['id'])
    tag = re.sub(r'[^A-Za-z0-9]', '', item_uuid[3:] if item_uuid.startswith('rt-') else item_uuid)[-12:] or 'copy'

    def own(route):
        if not isinstance(route, dict) or not isinstance(route.get('id'), str):
            return route
        was = route['id']
        base = was.split('~', 1)[0]
        tried = [had.get(base), was, base, f'{base}~{tag}']
        made = next((candidate for candidate in tried if candidate and candidate not in taken), None)
        n = 2
        while made is None:
            made = f'{base}~{tag}{n}' if f'{base}~{tag}{n}' not in taken else None
            n += 1
        taken.add(made)
        return route if made == was else {**route, 'id': made}

    return {**data, 'routes': [own(route) for route in data['routes']]}


def _library_data(kind, record):
    if kind == 'lz':
        return record.lz_data
    if kind == 'route':
        return record.route_data
    if kind == 'threatset':
        return record.threat_data
    if kind == 'document':
        return record.doc_data
    if kind == 'maplayer':
        return record.layer_data
    return record.points_data


def _item_reply(pack, item, event, user_id, status):
    known = packs.names([item.created_by, item.updated_by])
    return _reply({
        'item': packs.item_body(item, user_id, known),
        'event': packs.event_body(event) if event is not None else None,
        'head_seq': pack.head_seq,
    }, status)


@pack_bp.route('/api/packs/<pack_uuid>/items', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def copy_in(pack_uuid):
    """Copy one of the caller's library records into the pack, remembering where it came from."""
    me = _me()
    body = _body()
    source = body.get('source') if isinstance(body.get('source'), dict) else {}
    kind = source.get('kind')
    if kind not in packs.SOURCE_MODELS:
        return _error('source.kind must be lz, route, pointset, threatset, document or maplayer.', 400, 'invalid_source')
    if (kind == 'threatset' and not has_feature(me, 'threats')) or (kind == 'document' and not has_feature(me, 'documents')) \
            or (kind == 'maplayer' and not has_feature(me, 'map_layers')):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    item_uuid = body.get('item') if body.get('item') is not None else str(uuid_lib.uuid4())
    if not isinstance(item_uuid, str) or pack_ops.validate({'type': 'item.delete', 'item': item_uuid}):
        return _error('item must be an id of letters, digits and _ . : -, 64 at most.', 400, 'invalid_item')
    if 'name' in body and pack_ops.validate({'type': 'item.rename', 'item': 'x', 'name': body['name']}):
        return _error('The name must be 1 to 100 characters.', 400, 'invalid_name')

    pack, _role, refused = _load(pack_uuid, me.id, need='edit')
    if refused:
        return refused
    # A document's files are named by the new item: the record is read, and the item committed, under the files lock, so the
    # record deleted meanwhile is either seen as gone here or releases its files only once the item names them.
    with document_files.held() if kind == 'document' else layer_files.held() if kind == 'maplayer' else nullcontext():
        return _copy_in(pack, me, kind, source, item_uuid, body)


def _files_present(data, kind='document'):
    """Whether every file a document's (or a map layer's) data names is kept (on this machine or in the bucket)."""
    if kind == 'maplayer':
        return all(layer_files.has(digest) for digest in layer_core.hashes_of(data))
    return all(document_files.has(digest) for digest in document_core.hashes_of(data))


def _file_missing(status=409, kind='document'):
    what = 'map layer' if kind == 'maplayer' else 'document'
    return _error(f"That {what}'s file is not on this server.", status, 'file_missing')


def _copy_in(pack, me, kind, source, item_uuid, body):
    record = _library_record(kind, me.id, source)
    if record is None:
        return _error('That is not in your library.', 404, 'source_not_found')
    if kind == 'route' and record.kind != 'sketch':
        return _error('Imported AMPS missions cannot go in a pack yet; sketched routes can.', 400, 'mission_not_supported')
    data = _library_data(kind, record)
    if (kind == 'pointset') != isinstance(data, list) or not isinstance(data, (dict, list)) or \
            (kind in _SERVER_MADE and not _files_of(kind, data)):
        return _error('That record cannot be read.', 400, 'unreadable_source')
    if _too_large(data):
        return _error('That is larger than 5 MB.', 413, 'item_too_large')
    if kind in _SERVER_MADE and not _files_present(data, kind):
        return _file_missing(kind=kind)
    if record.client_uuid is None:
        # Saved before sync: the item finds its original again by this name, and without one it would
        # match whichever of the person's unnamed records came first.
        sync.give_identity(record)

    _role, refused = _lock(pack, me.id, 'edit')
    if refused:
        return refused
    if pack.status == 'finished':
        return _finished(pack)
    existing = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=item_uuid).first()
    if existing is not None:
        if existing.deleted_at is None and existing.source_uuid == record.client_uuid and existing.created_by == me.id:
            db.session.commit()
            return _item_reply(pack, existing, None, me.id, 200)                # the same copy, asked again
        return _error('The pack already has an item with that id.', 409, 'item_exists')
    if kind == 'document':
        refused = _pack_has_room(pack, document_core.kept_bytes_of(data))
        if refused:
            return refused
    if kind == 'maplayer':
        refused = _pack_has_room_for_layer(pack, layer_core.bytes_of(data))
        if refused:
            return refused

    name = body['name'] if 'name' in body else ((record.name or '')[:100].strip() or _KIND_WORDS[kind].upper())
    summary = packs.clean_summary(body.get('summary')) or \
        f'{packs.actor_name(me)} added "{name}" (copied from their library).'
    if kind == 'threatset':
        data = _threats_of_copy(data, item_uuid)
    if kind == 'route':
        data = _routes_of_copy(pack, data, item_uuid)
    item, event = _add_item(pack, me, item_uuid, kind, name, copy.deepcopy(data), summary,
                            source={'kind': kind, 'uuid': record.client_uuid, 'revision': record.revision})
    db.session.commit()
    return _item_reply(pack, item, event, me.id, 201)


def _live_item(pack, item_uuid, fresh=False):
    """The pack's live item ``item_uuid``, or None. ``fresh`` reads it from the database again even when this request already holds
    it (the pack's lock refreshes only the pack), as a write does once it has the lock after slow work."""
    query = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=item_uuid, deleted_at=None)
    if fresh:
        query = query.execution_options(populate_existing=True)
    return query.first()


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def get_item(pack_uuid, item_uuid):
    user_id = int(get_jwt_identity())
    pack, _role, refused = _load(pack_uuid, user_id)
    if refused:
        return refused
    item = _live_item(pack, item_uuid)
    if item is None:
        return _error('Not found', 404, 'item_not_found')
    known = packs.names([item.created_by, item.updated_by])
    return _reply({'item': packs.item_body(item, user_id, known), 'head_seq': pack.head_seq})


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/update-from-original', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def update_from_original(pack_uuid, item_uuid):
    """Replace a copied item's content with its library original as it is now. Only whoever copied it in may."""
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='edit')
    if refused:
        return refused
    # Under the documents' files lock, as a copy in is: the original deleted meanwhile releases its files only once the copy names them.
    with _held():
        return _update_from_original(pack, me, item_uuid)


def _update_from_original(pack, me, item_uuid):
    _role, refused = _lock(pack, me.id, 'edit')
    if refused:
        return refused
    if pack.status == 'finished':
        return _finished(pack)
    item = _live_item(pack, item_uuid)
    if item is None:
        return _error('Not found', 404, 'item_not_found')
    if not item.source_kind or item.created_by != me.id:
        return _error('Only the person who copied this in from their library can update it from the original.',
                      403, 'not_your_original')
    if not item.source_uuid:
        # Copied before copying named the record: which of their records it was is not known.
        return _error('This copy does not say which record in your library it came from, so it cannot be updated '
                      'from it. Copy the original in again instead.', 409, 'original_unknown')
    model = packs.SOURCE_MODELS[item.source_kind]
    original = model.query.filter_by(user_id=me.id, client_uuid=item.source_uuid, deleted_at=None).first()
    if original is None:
        return _error('The original is no longer in your library.', 409, 'original_gone')
    data = _library_data(item.source_kind, original)
    if item.source_kind == 'threatset':
        data = _threats_of_copy(data, item.uuid)
    if item.source_kind == 'route':
        data = _routes_of_copy(pack, data, item.uuid, current=item.data)
    if _too_large(data):
        return _error('The original is larger than 5 MB.', 413, 'item_too_large')
    if item.kind == 'document':
        if not _files_present(data):
            return _file_missing()
        refused = _pack_has_room(pack, document_core.kept_bytes_of(data), replacing=item.data)
        if refused:
            return refused
    if item.kind == 'maplayer':
        if not _files_present(data, 'maplayer'):
            return _file_missing(kind='maplayer')
        refused = _pack_has_room_for_layer(pack, layer_core.bytes_of(data), replacing=item.data)
        if refused:
            return refused
    released = _files_of(item.kind, item.data)

    payload = {'type': 'item.replace', 'item': item.uuid, 'data': copy.deepcopy(data), 'source_revision': original.revision}
    state = {item.uuid: {'kind': item.kind, 'name': item.name, 'data': item.data, 'deleted': False}}
    status, reason = pack_ops.apply(state, payload)
    if status != pack_ops.APPLIED:
        return _error('The original cannot be read.', 400, reason)
    summary = packs.clean_summary(_body().get('summary')) or \
        f'{packs.actor_name(me)} updated "{item.name}" from the original in their library.'
    event = packs.append(pack, me, payload, summary, item_uuid=item.uuid)
    item.data = state[item.uuid]['data']
    flag_modified(item, 'data')
    item.revision += 1
    item.change_seq = pack.head_seq
    item.updated_by = me.id
    item.updated_at = packs.now()
    item.source_revision = original.revision
    db.session.commit()
    (layer_files if item.kind == 'maplayer' else document_files).release(released - _files_of(item.kind, item.data))
    return _item_reply(pack, item, event, me.id, 200)


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/library', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def save_to_library(pack_uuid, item_uuid):
    """Save a copy of an item to the caller's own library. Any member, finished pack or not."""
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id)
    if refused:
        return refused
    if not has_feature(me, 'cloud_save'):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    item = _live_item(pack, item_uuid)
    if item is None:
        return _error('Not found', 404, 'item_not_found')
    body = _body()
    name = body['name'] if 'name' in body else item.name
    if pack_ops.validate({'type': 'item.rename', 'item': 'x', 'name': name}):
        return _error('The name must be 1 to 100 characters.', 400, 'invalid_name')
    if item.kind not in _SERVER_MADE:
        return _save_to_library(me, item, name)
    # A document's (or a map layer's) files are named by the new record: the item is read again, and the record committed, under
    # the files lock, so the item removed meanwhile is seen as gone here or releases its files only once the record names them.
    with document_files.held() if item.kind == 'document' else layer_files.held():
        item = _live_item(pack, item_uuid, fresh=True)
        if item is None:
            return _error('Not found', 404, 'item_not_found')
        return _save_to_library(me, item, name)


def _save_to_library(me, item, name):
    data = copy.deepcopy(item.data)
    if item.kind == 'brief' and not has_feature(me, 'mission_brief'):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    if item.kind == 'threatset' and not has_feature(me, 'threats'):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    if item.kind == 'document' and not has_feature(me, 'documents'):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    if item.kind == 'maplayer' and not has_feature(me, 'map_layers'):
        return _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    if item.kind == 'lz':
        record = SavedLZ(user_id=me.id, name=name, lz_data=data)
    elif item.kind == 'brief':
        record = SavedBrief(user_id=me.id, name=name, brief_data=data)
    elif item.kind == 'route':
        record = SavedRoute(user_id=me.id, name=name, kind='sketch', route_data=data)
    elif item.kind == 'pointset':
        if not data:
            return _error('A point set with no points cannot be saved.', 400, 'empty_point_set')
        record = SavedPointSet(user_id=me.id, name=name, points_data=data)
    elif item.kind == 'threatset':
        if not isinstance(data.get('threats'), list):
            return _error('That set of threats cannot be read.', 400, 'unreadable_source')
        record = SavedThreatSet(user_id=me.id, name=name, threat_data=data, threat_count=len(data['threats']))
    elif item.kind == 'document':
        refused = _document_record_refusal(me.id, data)
        if refused:
            return refused
        if not _files_present(data):
            return _error('That document cannot be read.', 400, 'unreadable_source')
        pdf, text = data['pdf'], data.get('text') if isinstance(data.get('text'), dict) else None
        source = data.get('source') if isinstance(data.get('source'), dict) else {}
        # The same files, named again: a copy costs no bytes, and keeps them while either is live.
        original = document_core.original_of(data)
        record = SavedDocument(user_id=me.id, name=name, doc_data=data, pdf_sha256=pdf['sha256'],
                               text_sha256=text['sha256'] if text else None, page_count=pdf.get('pages') or 0,
                               pdf_bytes=document_core.pdf_bytes_of(data),
                               source_type=source.get('type') if source.get('type') in document_core.KINDS else None,
                               original_sha256=original[0] if original else None,
                               original_bytes=document_core.original_bytes_of(data) if original else 0)
    elif item.kind == 'maplayer':
        try:
            data = {**data, 'tiles': layer_core.check_tiles(data.get('tiles'))}
        except ValueError:
            return _error('That map layer cannot be read.', 400, 'unreadable_source')
        if not _files_present(data, 'maplayer'):
            return _error('That map layer cannot be read.', 400, 'unreadable_source')
        from routes import map_layer_routes

        refused = map_layer_routes.library_refusal(me.id, layer_core.bytes_of(data))
        if refused:
            return _error(str(refused), refused.status, refused.code)
        # The same file, named again: a copy costs no bytes, and keeps it while either is live.
        record = map_layer_routes.new_record(me.id, name, data)
    else:
        return _error('That item cannot be saved to a library.', 400, 'unreadable_source')
    record.client_uuid = sync.new_client_uuid()
    db.session.add(record)
    sync.stamp(record, me.id)
    db.session.commit()
    return _reply({'kind': item.kind, 'id': record.id, 'client_uuid': record.client_uuid,
                   'name': record.name, 'revision': record.revision}, 201)


# -- Documents (docs/DOCUMENTS.md §7) --------------------------------------------------

def _pack_documents(pack):
    """``(count, bytes)`` of a pack's live documents."""
    rows = (MissionPackItem.query.filter_by(pack_id=pack.id, kind='document', deleted_at=None)
            .with_entities(MissionPackItem.data).all())
    return len(rows), sum(document_core.kept_bytes_of(data) for (data,) in rows)


def _pack_has_room(pack, adding_bytes, replacing=None):
    """The refusal for a document that would take the pack past its limits, or None. ``replacing`` is the data of one it replaces."""
    count, used = _pack_documents(pack)
    if replacing is not None:
        count -= 1
        used -= document_core.kept_bytes_of(replacing)
    if count + 1 > document_core.PACK_MAX_DOCUMENTS or used + adding_bytes > document_core.PACK_MAX_BYTES:
        return _error('This pack has no room for this document: remove one first.', 413, 'pack_full')
    return None


def _document_record_refusal(user_id, data):
    """Why a pack's document cannot be saved to the caller's Library, or None."""
    pdf = data.get('pdf') if isinstance(data, dict) else None
    if not isinstance(pdf, dict) or not document_core.hashes_of(data) or pdf.get('sha256') not in document_core.hashes_of(data):
        return _error('That document cannot be read.', 400, 'unreadable_source')
    count, used = document_routes.library_use(user_id)
    if count >= document_core.LIBRARY_MAX_DOCUMENTS or used + document_core.kept_bytes_of(data) > document_core.LIBRARY_MAX_BYTES:
        return _error('Your Library has no room for this document: delete one first.', 413, 'library_full')
    return None


def _same_upload(existing, me):
    """A pack upload asked again after its answer was lost: the item it made, by the same person, still there."""
    return existing.deleted_at is None and existing.kind == 'document' and existing.created_by == me.id \
        and existing.source_kind is None


# -- Map layers (docs/MAP_LAYERS.md §6.5) ------------------------------------------------

def _pack_layers(pack):
    """``(count, bytes)`` of a pack's live map layers."""
    rows = (MissionPackItem.query.filter_by(pack_id=pack.id, kind='maplayer', deleted_at=None)
            .with_entities(MissionPackItem.data).all())
    return len(rows), sum(layer_core.bytes_of(data) for (data,) in rows)


def _layer_room_error(pack, adding_bytes, replacing=None):
    count, used = _pack_layers(pack)
    if replacing is not None:
        count -= 1
        used -= layer_core.bytes_of(replacing)
    if count + 1 > layer_core.PACK_MAX_LAYERS or used + adding_bytes > layer_core.PACK_MAX_BYTES:
        return layer_core.MapLayerError(f'This pack has no room for this map layer ({layer_core.PACK_MAX_LAYERS} layers or 5 GB): '
                                        'remove one first.', 'pack_full', 413)
    return None


def _pack_has_room_for_layer(pack, adding_bytes, replacing=None):
    """The refusal for a map layer that would take the pack past its limits, or None."""
    error = _layer_room_error(pack, adding_bytes, replacing)
    return _error(str(error), error.status, error.code) if error else None


def _same_layer_upload(existing, user_id):
    return existing.deleted_at is None and existing.kind == 'maplayer' and existing.created_by == user_id \
        and existing.source_kind is None


def map_layer_upload_target(me, pack_uuid, item_uuid, size):
    """For an upload into a pack (``routes/map_layer_routes``): ``(target, None)`` or ``(None, refusal)``. A target with ``done``
    is an upload asked again after the item it made is in the pack."""
    if not has_feature(me, 'mission_packs'):
        return None, _error("This feature isn't enabled for your account.", 403, 'feature_disabled')
    if not isinstance(pack_uuid, str):
        return None, _error('Not found', 404, 'pack_not_found')
    if not isinstance(item_uuid, str) or pack_ops.validate({'type': 'item.delete', 'item': item_uuid}):
        return None, _error('item must be an id of letters, digits and _ . : -, 64 at most.', 400, 'invalid_item')
    pack, _role, refused = _load(pack_uuid, me.id, need='edit')
    if refused:
        return None, refused
    existing = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=item_uuid).first()
    if existing is not None:
        if _same_layer_upload(existing, me.id):
            return {'done': {'kind': 'pack', 'pack': pack.uuid, 'item': item_uuid}}, None
        return None, _error('The pack already has an item with that id.', 409, 'item_exists')
    if pack.status == 'finished':
        return None, _finished(pack)
    refused = _pack_has_room_for_layer(pack, 0)
    if refused:
        return None, refused
    return {'kind': 'pack', 'pack': pack.uuid, 'item': item_uuid}, None


def complete_map_layer(upload, data, out_path):
    """Keep what a job made as the pack's item: the uploader still an editor, the pack still there and not finished, with room. The
    file is moved into the store and the item committed under the store's lock. Refusals are ``MapLayerError``s, in words."""
    target = upload['target']
    me = db.session.get(User, upload['user_id'])
    pack = packs.live_pack(target['pack'])
    gone = layer_core.MapLayerError('The pack was deleted, or you are no longer in it, while the map layer was made: nothing was '
                                    'added.', 'pack_gone', 409)
    if me is None or pack is None:
        raise gone
    with layer_files.held():
        role = packs.role_of(pack, me.id) if packs.lock(pack) is not None else None
        if role is None:
            raise gone
        if role not in packs.EDIT_ROLES:
            raise layer_core.MapLayerError('You can no longer change this pack, so the map layer was not added.', 'pack_read_only', 403)
        if pack.status == 'finished':
            raise layer_core.MapLayerError('The pack was finished while the map layer was made: nothing was added.',
                                           'pack_finished', 423)
        existing = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=target['item']).first()
        if existing is not None:
            if _same_layer_upload(existing, me.id):
                db.session.commit()
                return {'kind': 'pack', 'pack': pack.uuid, 'item': existing.uuid}
            raise layer_core.MapLayerError('The pack already has an item with that id.', 'item_exists', 409)
        error = _layer_room_error(pack, layer_core.bytes_of(data))
        if error:
            raise error
        layer_files.keep(out_path, data['tiles']['sha256'], data['tiles'])
        name = upload['name']
        _add_item(pack, me, target['item'], 'maplayer', name, data, f'{packs.actor_name(me)} added the map layer "{name}".')
        db.session.commit()
    return {'kind': 'pack', 'pack': pack.uuid, 'item': target['item']}


@pack_bp.route('/api/packs/<pack_uuid>/documents', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
@require_feature('documents')
def upload_document(pack_uuid):
    """Upload a document straight into a pack: multipart ``file``, optional ``name``, and ``item`` (the client's id for the new item,
    so a retry after a lost answer is the same item). An editor, the pack not finished. A heavy request: an Office file is converted."""
    me = _me()
    refused = document_routes.parse_form()
    if refused:
        return refused
    item_uuid = request.form.get('item') or str(uuid_lib.uuid4())
    if pack_ops.validate({'type': 'item.delete', 'item': item_uuid}):
        return _error('item must be an id of letters, digits and _ . : -, 64 at most.', 400, 'invalid_item')
    name = request.form.get('name')
    if name is not None and pack_ops.validate({'type': 'item.rename', 'item': 'x', 'name': name}):
        return _error('The name must be 1 to 100 characters.', 400, 'invalid_name')

    pack, _role, refused = _load(pack_uuid, me.id, need='edit')
    if refused:
        return refused
    existing = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=item_uuid).first()
    if existing is not None:
        if _same_upload(existing, me):
            return _item_reply(pack, existing, None, me.id, 200)     # asked again: nothing converted twice
        return _error('The pack already has an item with that id.', 409, 'item_exists')
    if pack.status == 'finished':
        return _finished(pack)
    data, filename, refused = document_routes.read_upload()
    if refused:
        return refused
    refused = _pack_has_room(pack, 0)
    if refused:
        return refused
    try:
        prepared = document_core.prepare(data, filename)
    except document_core.DocumentError as error:
        return document_routes.refusal(error)
    name = name if name is not None else document_core.default_name(filename)

    with document_files.held():
        _role, refused = _lock(pack, me.id, 'edit')
        if refused:
            return refused
        if pack.status == 'finished':
            return _finished(pack)
        existing = MissionPackItem.query.filter_by(pack_id=pack.id, uuid=item_uuid).first()
        if existing is not None:
            if _same_upload(existing, me):
                db.session.commit()
                return _item_reply(pack, existing, None, me.id, 200)
            return _error('The pack already has an item with that id.', 409, 'item_exists')
        refused = _pack_has_room(pack, document_routes.kept_bytes(prepared))
        if refused:
            return refused
        document_files.keep(prepared)
        doc = document_core.describe(prepared, filename, len(data))
        summary = packs.clean_summary(request.form.get('summary')) or \
            f'{packs.actor_name(me)} added the document "{name}".'
        item, event = _add_item(pack, me, item_uuid, 'document', name, doc, summary)
        db.session.commit()
    return _item_reply(pack, item, event, me.id, 201)


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/version', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
@require_feature('documents')
def new_document_version(pack_uuid, item_uuid):
    """A new version of a pack's document, under the same name and item: multipart ``file`` as an upload. An editor, the pack not
    finished. Logged as the server's ``item.replace``, which every client applies; the same file again changes nothing."""
    me = _me()
    refused = document_routes.parse_form()
    if refused:
        return refused
    pack, _role, refused = _load(pack_uuid, me.id, need='edit')
    if refused:
        return refused
    item = _live_item(pack, item_uuid)
    if item is None:
        return _error('Not found', 404, 'item_not_found')
    if item.kind != 'document':
        return _error('Only a document has versions.', 400, 'not_a_document')
    if pack.status == 'finished':
        return _finished(pack)
    data, filename, refused = document_routes.read_upload()
    if refused:
        return refused
    try:
        prepared = document_core.prepare(data, filename)
    except document_core.DocumentError as error:
        return document_routes.refusal(error)

    with document_files.held():
        _role, refused = _lock(pack, me.id, 'edit')
        if refused:
            return refused
        if pack.status == 'finished':
            return _finished(pack)
        item = _live_item(pack, item_uuid, fresh=True)          # read before the conversion: someone may have changed it since
        if item is None:
            return _error('Not found', 404, 'item_not_found')
        before = document_core.hashes_of(item.data)
        # This version already: a retry after a lost answer. Only the document's own original (or PDF, where it keeps no original) is
        # the same: its PDF sent as a new version is meant to replace the original it was made from.
        if document_core.same_version(prepared, item.data):
            db.session.commit()
            return _item_reply(pack, item, None, me.id, 200)
        refused = _pack_has_room(pack, document_routes.kept_bytes(prepared), replacing=item.data)
        if refused:
            return refused
        document_files.keep(prepared)
        doc = document_core.describe(prepared, filename, len(data))
        payload = {'type': 'item.replace', 'item': item.uuid, 'data': doc}
        state = {item.uuid: {'kind': item.kind, 'name': item.name, 'data': item.data, 'deleted': False}}
        status, reason = pack_ops.apply(state, payload)
        if status != pack_ops.APPLIED:
            return _error('That document cannot be replaced.', 400, reason)
        summary = packs.clean_summary(request.form.get('summary')) or \
            f'{packs.actor_name(me)} replaced "{item.name}" with a new version.'
        event = packs.append(pack, me, payload, summary, item_uuid=item.uuid)
        item.data = state[item.uuid]['data']
        flag_modified(item, 'data')
        item.revision += 1
        item.change_seq = pack.head_seq
        item.updated_by = me.id
        item.updated_at = packs.now()
        db.session.commit()
    document_files.release(before - document_core.hashes_of(item.data))
    return _item_reply(pack, item, event, me.id, 200)


def _document_file(pack_uuid, item_uuid, part):
    """A pack's document's PDF, text or original, to any member in any state of the pack."""
    user_id = int(get_jwt_identity())
    pack, _role, refused = _load(pack_uuid, user_id)
    if refused:
        return refused
    item = _live_item(pack, item_uuid)
    if item is None or item.kind != 'document' or not isinstance(item.data, dict):
        return _error('Not found', 404, 'item_not_found')
    if part == 'original':
        return document_routes.serve_original(item.data, item.name)
    value = item.data.get(part)
    digest = value.get('sha256') if isinstance(value, dict) else None
    if part == 'text' and digest is None:
        return _error('This document has no text to search (a scan?).', 404, 'no_text')
    if digest not in document_core.hashes_of(item.data):
        return _error('That file is not on this server.', 404, 'file_missing')
    return document_routes.serve(digest, item.name, 'application/pdf' if part == 'pdf' else 'application/json')


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/pdf', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def document_item_pdf(pack_uuid, item_uuid):
    return _document_file(pack_uuid, item_uuid, 'pdf')


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/text', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def document_item_text(pack_uuid, item_uuid):
    return _document_file(pack_uuid, item_uuid, 'text')


@pack_bp.route('/api/packs/<pack_uuid>/items/<item_uuid>/original', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def document_item_original(pack_uuid, item_uuid):
    """The file a pack's document was made from (docs/DOCUMENTS.md §16.3), to any member: always a download, 404 ``no_original``
    when only its PDF is kept."""
    return _document_file(pack_uuid, item_uuid, 'original')


# -- Members --------------------------------------------------------------------

def _user(user_id):
    user = db.session.get(User, user_id) if isinstance(user_id, int) and not isinstance(user_id, bool) else None
    return user if user is not None and account_active(user) else None


def _member_body(pack, user_id):
    return next((m for m in packs.member_bodies(pack) if m['user_id'] == user_id), None)


@pack_bp.route('/api/packs/<pack_uuid>/members', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def add_member(pack_uuid):
    """Add a teammate directly. Anyone else is invited by email."""
    me = _me()
    body = _body()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    role = body.get('role', 'editor')
    if role not in packs.GRANTABLE_ROLES:
        return _error('role must be editor or viewer.', 400, 'invalid_role')
    target = _user(body.get('user_id'))
    if target is None or target.id == me.id or not packs.share_a_team(me.id, target.id):
        return _error('Only people in a team with you can be added by name. Invite anyone else by email.',
                      400, 'not_a_teammate')

    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    if MissionPackMember.query.filter_by(pack_id=pack.id, user_id=target.id).first():
        return _error('They are already in this pack.', 409, 'already_member')
    db.session.add(MissionPackMember(pack_id=pack.id, user_id=target.id, role=role, added_by=me.id))
    packs.append(pack, me, {'type': 'member.add', 'user_id': target.id, 'name': target.name, 'role': role},
                 f'{packs.actor_name(me)} added {target.name} as {"an editor" if role == "editor" else "a viewer"}.')
    notify.add(target.id, 'pack_added', pack=pack, actor=me, role=role)
    db.session.commit()
    try:
        send_pack_added_email(target, me.name, pack.name)
    except Exception:  # noqa: BLE001 — a notice; the membership stands without it
        pass
    return _reply({'member': _member_body(pack, target.id)}, 201)


@pack_bp.route('/api/packs/<pack_uuid>/members/<int:user_id>', methods=['PUT'])
@jwt_required()
@require_feature('mission_packs')
def change_member(pack_uuid, user_id):
    """Change a member's role. Making someone the owner hands the pack over; the old owner stays as an editor."""
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    role = _body().get('role')
    if role not in packs.ROLES:
        return _error('role must be owner, editor or viewer.', 400, 'invalid_role')
    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    member = MissionPackMember.query.filter_by(pack_id=pack.id, user_id=user_id).first()
    if member is None:
        return _error('They are not a member of this pack.', 404, 'member_not_found')
    if member.user_id == me.id:
        if role != 'owner':
            return _error('Make someone else the owner first.', 409, 'owner_must_transfer')
        return _reply({'member': _member_body(pack, user_id)})
    if member.role == role:
        return _reply({'member': _member_body(pack, user_id)})

    name = packs.names([user_id]).get(user_id, '')
    who = packs.actor_name(me)
    if role == 'owner':
        MissionPackMember.query.filter_by(pack_id=pack.id, user_id=me.id).update({'role': 'editor'})
        member.role, pack.owner_id = 'owner', user_id
        packs.append(pack, me, {'type': 'pack.transfer', 'user_id': user_id, 'name': name},
                     f'{who} made {name} the owner of the pack.')
        notify.add(user_id, 'pack_owner', pack=pack, actor=me)
    else:
        member.role = role
        packs.append(pack, me, {'type': 'member.role', 'user_id': user_id, 'name': name, 'role': role},
                     f'{who} made {name} {"an editor" if role == "editor" else "a viewer"}.')
    db.session.commit()
    return _reply({'member': _member_body(pack, user_id)})


@pack_bp.route('/api/packs/<pack_uuid>/members/<int:user_id>', methods=['DELETE'])
@jwt_required()
@require_feature('mission_packs')
def remove_member(pack_uuid, user_id):
    """The owner removes someone, or a member leaves. The owner leaves only after handing the pack over."""
    me = _me()
    need = None if user_id == me.id else 'owner'
    pack, _role, refused = _load(pack_uuid, me.id, need=need)
    if refused:
        return refused
    _role, refused = _lock(pack, me.id, need)
    if refused:
        return refused
    member = MissionPackMember.query.filter_by(pack_id=pack.id, user_id=user_id).first()
    if member is None:
        return _error('They are not a member of this pack (someone in a shared team is removed by unsharing it).',
                      404, 'member_not_found')
    if member.role == 'owner':
        return _error('Make someone else the owner first.', 409, 'owner_must_transfer')
    name = packs.names([user_id]).get(user_id, '')
    db.session.delete(member)
    summary = f'{name} left the pack.' if user_id == me.id else f'{packs.actor_name(me)} removed {name} from the pack.'
    packs.append(pack, me, {'type': 'member.remove', 'user_id': user_id, 'name': name}, summary)
    db.session.commit()
    return _reply({'status': 'removed'})


# -- Invites --------------------------------------------------------------------

def _notify_invitee(pack, invite, inviter):
    """Tell whoever has an account at the invitation's address. One with none finds it in the switcher once signed up."""
    for account in notify.accounts_at(invite.email):
        notify.add(account.id, 'pack_invite', pack=pack, actor=inviter, invite=invite, role=invite.role)


def _send_pack_invite(pack, invite, raw_token, inviter):
    has_account = User.query.filter(func.lower(User.email) == invite.email).first() is not None
    try:
        return bool(send_pack_invite_email(invite.email, inviter.name, pack.name, raw_token, has_account))
    except Exception:  # noqa: BLE001 — the invite stands; the owner can resend
        return False


@pack_bp.route('/api/packs/<pack_uuid>/invites', methods=['GET'])
@jwt_required()
@require_feature('mission_packs')
def list_pack_invites(pack_uuid):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    invites = (MissionPackInvite.query.filter_by(pack_id=pack.id, status='pending')
               .order_by(MissionPackInvite.created_at.desc()).all())
    return _reply({'invites': [packs.invite_body(i) for i in invites]})


@pack_bp.route('/api/packs/<pack_uuid>/invites', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def invite_to_pack(pack_uuid):
    """Invite anyone by email. Someone without an account finds it waiting once they sign up and clear the .mil gate."""
    me = _me()
    body = _body()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    email = _normalize_email(body.get('email'))
    if not _valid_email(email):
        return _error('Enter a valid email address.', 400, 'invalid_email')
    role = body.get('role', 'editor')
    if role not in packs.GRANTABLE_ROLES:
        return _error('role must be editor or viewer.', 400, 'invalid_role')
    limited = _rate_limited('pack_invite:user', me.id, 30, 3600)
    if limited:
        return limited

    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    member_ids = select(MissionPackMember.user_id).where(MissionPackMember.pack_id == pack.id)
    if User.query.filter(func.lower(User.email) == email, User.id.in_(member_ids)).first():
        return _error('They are already in this pack.', 409, 'already_member')
    raw, hashed = packs.new_token()
    invite = MissionPackInvite.query.filter_by(pack_id=pack.id, email=email, status='pending').first()
    status = 200 if invite is not None else 201
    if invite is None:
        invite = MissionPackInvite(pack_id=pack.id, email=email, status='pending')
        db.session.add(invite)
    invite.token_hash, invite.role, invite.invited_by = hashed, role, me.id
    invite.expires_at = packs.now() + packs.INVITE_LIFETIME
    packs.append(pack, me, {'type': 'invite.create', 'email': email, 'role': role},
                 f'{packs.actor_name(me)} invited {email} as {"an editor" if role == "editor" else "a viewer"}.')
    _notify_invitee(pack, invite, me)
    db.session.commit()
    sent = _send_pack_invite(pack, invite, raw, me)
    return _reply({'invite': packs.invite_body(invite), 'email_sent': sent}, status)


@pack_bp.route('/api/packs/<pack_uuid>/invites/<int:invite_id>/resend', methods=['POST'])
@jwt_required()
@require_feature('mission_packs')
def resend_pack_invite(pack_uuid, invite_id):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    # Under the lock, as any write to the pack: a withdrawal, a hand-over or a deletion that came first is seen. Nothing
    # in the pack changes and nothing is logged, so it keeps its updated_at and its place in everyone's list.
    _role, refused = _lock(pack, me.id, 'owner', touch=False)
    if refused:
        return refused
    invite = MissionPackInvite.query.filter_by(id=invite_id, pack_id=pack.id, status='pending').first()
    if invite is None:
        return _error('Not found', 404, 'invite_not_found')
    limited = _rate_limited('pack_invite:user', me.id, 30, 3600)
    if limited:
        return limited
    raw, invite.token_hash = packs.new_token()
    invite.expires_at = packs.now() + packs.INVITE_LIFETIME
    _notify_invitee(pack, invite, me)
    db.session.commit()
    sent = _send_pack_invite(pack, invite, raw, me)
    return _reply({'invite': packs.invite_body(invite), 'email_sent': sent})


@pack_bp.route('/api/packs/<pack_uuid>/invites/<int:invite_id>', methods=['DELETE'])
@jwt_required()
@require_feature('mission_packs')
def revoke_pack_invite(pack_uuid, invite_id):
    me = _me()
    pack, _role, refused = _load(pack_uuid, me.id, need='owner')
    if refused:
        return refused
    _role, refused = _lock(pack, me.id, 'owner')
    if refused:
        return refused
    invite = MissionPackInvite.query.filter_by(id=invite_id, pack_id=pack.id, status='pending').first()
    if invite is None:
        return _error('Not found', 404, 'invite_not_found')
    invite.status = 'revoked'
    notify.withdraw(invite_ids=[invite.id])
    packs.append(pack, me, {'type': 'invite.revoke', 'email': invite.email},
                 f"{packs.actor_name(me)} withdrew {invite.email}'s invitation.")
    db.session.commit()
    return _reply({'invite': packs.invite_body(invite)})
