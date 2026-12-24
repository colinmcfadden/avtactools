"""Which imported map layers' files a person may see (docs/MAP_LAYERS.md §6.3).

Apart from the routes so that other work drawn on the server (the strip charts, docs/STRIP_CHARTS.md §5.4) asks the same question the
signed links do. It needs the app's models, so the conversion's own process never imports it.
"""

from __future__ import annotations

import pack_support as packs
from entitlements import has_feature
from models import MissionPack, MissionPackItem, SavedMapLayer

from . import core


def files_seen_by(user, digests) -> set[str]:
    """Of ``digests`` (SHA-256s), the files ``user`` may see now: their live Library layers' (with ``map_layers``), and the live layers
    of the packs they are in (with ``mission_packs``: a pack's layers are every member's to draw, ``map_layers`` or not)."""
    digests = {d for d in digests if core.is_sha256(d)}
    if not digests:
        return set()
    mine = {d for (d,) in SavedMapLayer.query.filter(SavedMapLayer.user_id == user.id, SavedMapLayer.deleted_at.is_(None),
                                                     SavedMapLayer.tiles_sha256.in_(digests))
            .with_entities(SavedMapLayer.tiles_sha256)} if has_feature(user, 'map_layers') else set()
    rest = digests - mine
    if rest and has_feature(user, 'mission_packs'):
        visible = {pack.id for pack in packs.visible_packs(user.id)}
        if visible:
            rows = (MissionPackItem.query.join(MissionPack, MissionPack.id == MissionPackItem.pack_id)
                    .filter(MissionPackItem.pack_id.in_(visible), MissionPackItem.kind == 'maplayer',
                            MissionPackItem.deleted_at.is_(None), MissionPack.deleted_at.is_(None))
                    .with_entities(MissionPackItem.data))
            for (data,) in rows:
                mine |= core.hashes_of(data) & rest
    return mine
