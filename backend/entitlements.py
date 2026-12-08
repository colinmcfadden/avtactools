"""Per-user feature entitlements and the super-admin bootstrap.

Feature access is stored per user as a JSON map of ``{feature_key: bool}`` on
``User.features``. A missing key means the feature's default: enabled, so
existing users and any newly-introduced feature default to ON and no one is
locked out by surprise, except a feature in ``DEFAULT_OFF``, which is still
being built. Admins always have every feature. The single super-admin
(configured by the ``SUPER_ADMIN_EMAIL`` environment variable) is always an
active admin and can never be demoted or suspended.
"""

import os

# Features not launched yet: off for everyone but admins and the people an admin
# turns one on for (testers). For these only an "on" is ever stored
# (routes/admin_routes.set_features), never an "off", so taking a key out of this
# set really does turn it on for everyone, including people whose access an admin
# edited while it was off.
#
# lz_surveys is not one to launch this way: it is the key to the LZ survey books, given person by person, never to everyone. Taken
# out of this set it would let every account read every book for no team, and every team's owner and admins (anyone with Mission
# Packs can make a team) edit and sign off their team's pages (survey/access.py, docs/LZ_SURVEYS.md §7).
DEFAULT_OFF = frozenset({"mission_packs", "mission_brief", "lz_surveys", "place_search", "documents", "map_layers"})

# Canonical feature keys and human labels for the admin UI. Add new keys here;
# they default to enabled for everyone until an admin turns one off (or, while
# in DEFAULT_OFF, to disabled until an admin turns one on).
FEATURES = (
    ("lz_pz_tools", "LZ/PZ tools", "Terrain analysis and LZ/PZ diagram tools"),
    ("routes", "Routes", "Sketch and plan routes"),
    ("msnx_import", "Import .msnx", "Import AMPS mission files"),
    ("threats", "Threats", "Threat planning and masks"),
    ("cloud_save", "Cloud save", "Save/load LZs, routes, point sets and threats"),
    ("exports", "Exports", "Export LZ cards, MSNX, ForeFlight, KMZ, .ths"),
    (
        "aircraft_profiles",
        "Aircraft profiles",
        "Create and manage custom aircraft profiles (the master list stays available)",
    ),
    ("mission_packs", "Mission packs", "Plan together in shared packs of LZs, routes and point sets, and join teams"),
    ("mission_brief", "Mission brief", "Air movement and hasty multi-ship briefs from the plan: the PDF and the live sandtable"),
    # The key to the LZ survey books (docs/LZ_SURVEYS.md §7): what its holder may do in a book follows from the book's team, read or
    # edit. Admins always have it. Never launched to everyone (DEFAULT_OFF above).
    # Searching the FAA's airports, heliports, navaids and fixes by name in the map's search (docs/PLACE_SEARCH.md).
    ("place_search", "Place search", "Find airports, heliports, navaids and fixes by name or identifier in the map's search"),
    # PDFs and Office files kept as PDFs, in the Library and in packs (docs/DOCUMENTS.md §9.3). Off until it launches.
    ("documents", "Documents", "Upload PDFs and Word, Excel and PowerPoint files to your Library and Mission Packs, and read them as PDFs"),
    # MBTiles, GeoTIFFs and georeferenced PDFs as map layers, in the Library and in packs (docs/MAP_LAYERS.md). Off until it launches.
    ("map_layers", "Map layers", "Import MBTiles, GeoTIFF and georeferenced PDF map layers to your Library and Mission Packs"),
    ("lz_surveys", "LZ surveys",
     "Open the LZ survey books: read the published pages of their team's books and of books for no team; "
     "a team's owner and admins also make, edit and sign off its books"),
)

FEATURE_KEYS = tuple(key for key, _label, _desc in FEATURES)


def super_admin_email():
    return (os.environ.get("SUPER_ADMIN_EMAIL") or "").strip().casefold()


def is_super_admin(user):
    if user is None:
        return False
    target = super_admin_email()
    return bool(target) and (user.email or "").strip().casefold() == target


def is_admin(user):
    return user is not None and (getattr(user, "role", "user") == "admin" or is_super_admin(user))


def affiliation_ok(user):
    """True if the user has cleared the military-affiliation gate.

    Cleared by verifying a .mil address (mil_verified_at), by an admin approving
    them (access_approved — also how pre-gate accounts are grandfathered), or by
    being an admin/super-admin (trusted).
    """
    if user is None:
        return False
    if is_admin(user):
        return True
    if getattr(user, 'mil_verified_at', None) is not None:
        return True
    return bool(getattr(user, 'access_approved', False))


def account_active(user):
    if user is None:
        return False
    if is_super_admin(user):
        return True
    # Column may be absent/None on rows created before the migration; treat as
    # active so a missing value never blocks sign-in.
    active = getattr(user, "is_active", True)
    return True if active is None else bool(active)


def resolve_features(user):
    """Effective ``{key: bool}`` entitlement map for a user."""
    if user is None:
        return {key: False for key in FEATURE_KEYS}
    if is_admin(user):
        return {key: True for key in FEATURE_KEYS}
    stored = user.features if isinstance(getattr(user, "features", None), dict) else {}
    return {key: bool(stored.get(key, feature_default(key))) for key in FEATURE_KEYS}


def feature_default(key):
    """What a person has when nothing is stored for them: on, unless the feature is not launched yet."""
    return key not in DEFAULT_OFF


def features_from_form(enabled):
    """The map to store when an admin saves a person's feature checkboxes (``enabled``: the keys ticked).

    A feature in DEFAULT_OFF is stored only when ticked: leaving it unticked is its
    default, and storing that "off" would keep the person off once it launches.
    """
    features = {}
    for key in FEATURE_KEYS:
        on = key in enabled
        if key in DEFAULT_OFF and not on:
            continue
        features[key] = on
    return features


def has_feature(user, key):
    return resolve_features(user).get(key, False)


def require_feature(key):
    """Decorator for JWT-protected routes: 403 unless the caller has ``key``.

    Place it directly below ``@jwt_required()`` so the identity is available.
    Server-side backstop for the UI gating — a non-entitled user can't reach the
    action by calling the API directly.
    """
    from functools import wraps

    def decorator(view):
        @wraps(view)
        def wrapped(*args, **kwargs):
            from flask import jsonify
            from flask_jwt_extended import get_jwt_identity
            from models import db, User
            try:
                user = db.session.get(User, int(get_jwt_identity()))
            except (TypeError, ValueError):
                user = None
            if not has_feature(user, key):
                return jsonify({
                    "error": "This feature isn't enabled for your account.",
                    "code": "feature_disabled",
                }), 403
            return view(*args, **kwargs)
        return wrapped

    return decorator
