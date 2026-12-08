from flask import Flask, redirect, request
from flask_jwt_extended import JWTManager
from dotenv import load_dotenv
from datetime import timedelta
import os

load_dotenv()

try:
    from version import __version__
except ImportError:
    __version__ = "0.0.0-dev"

from database_url import database_uri, is_postgres
from db_app import engine_options as db_engine_options
from models import (
    AccountToken, AircraftProfile, DataJob, LoginEvent, LzSurveyRevision, SavedBrief, SavedDocument, SavedLZ, SavedMapLayer, SavedPointSet, SavedRoute,
    SavedThreatSet, SurveyBook, User,
    db,
)
from affiliation_gate import enforce_affiliation_gate
from token_revocation import is_revoked
from aircraft_seed import seed_aircraft_profiles
from schema_sync import ensure_index, ensure_unique_index, sync_table_columns
from security_config import (
    is_production,
    resolve_jwt_secret,
    session_cookie_secure,
    validate_email_configuration,
)

# Import your Blueprints
import lidar_builder
from lidar import catalog as lidar_catalog
import terrain_tiles
from charts import auto as chart_auto
from routes.terrain_routes import terrain_bp
from routes.lidar_routes import lidar_bp
from routes.location_routes import location_bp
from routes.weather_routes import weather_bp
from routes.export_routes import export_bp
from routes.auth import auth_bp, keep_unconfirmed_mil_addresses_pending
from routes.lz_routes import lz_bp
from routes.brief_routes import brief_bp
from routes.strip_routes import strip_bp
from routes.saved_routes import saved_routes_bp
from routes.point_sets import point_sets_bp
from routes.overlay_routes import overlay_bp
from routes.threat_set_routes import threat_set_bp
from routes.document_routes import documents_bp
from routes.storage_routes import storage_bp
import storage
from storage import housekeeping as storage_housekeeping
from documents import files as document_files
from routes.map_layer_routes import map_layers_bp, complete as complete_map_layer
from maplayers import files as map_layer_files
from maplayers import jobs as map_layer_jobs
from routes.threat_routes import threat_bp
from routes.route_share_routes import route_share_bp
from routes.overlay_image_routes import overlay_image_bp
from routes.aircraft_routes import aircraft_bp
from routes.admin_routes import admin_bp
from routes.config_routes import config_bp
from routes.sync_routes import sync_bp
from routes.pack_routes import pack_bp
from routes.team_routes import team_bp
from routes.survey_routes import survey_bp
from routes.notification_routes import notification_bp
from routes.chart_routes import chart_bp
from routes.place_routes import place_bp
from places import refresh as places_refresh
from cors_config import configure_cors, cors_origins

app = Flask(__name__)
configure_cors(app, cors_origins(os.environ))

basedir = os.path.abspath(os.path.dirname(__file__))

# Use a managed database when DATABASE_URL is set (e.g. Supabase Postgres in
# production); fall back to a local SQLite file for development. See
# database_url.py for why the Postgres driver is named explicitly.
database_url = database_uri(os.environ, 'sqlite:///' + os.path.join(basedir, 'ezpz.db'))
app.config['SQLALCHEMY_DATABASE_URI'] = database_url
app.config['SQLALCHEMY_TRACK_MODIFICATIONS'] = False

# Managed Postgres (Neon/Supabase) and the Fly VM both drop idle connections —
# Neon autosuspends its compute after a few minutes. Without validation, the
# pool hands out a dead socket on the next request and the query raises
# OperationalError ("server closed the connection unexpectedly"), which surfaces
# to the browser as an intermittent 500 on the first call after an idle period
# (typically GET /auth/me on page load). pool_pre_ping runs a cheap liveness
# check and transparently reconnects; pool_recycle proactively retires
# connections before the server's own idle timeout can. Only meaningful for a
# real connection pool, so scope it to Postgres and leave SQLite dev untouched.
# The chart build's own process opens the database with the same options (db_app.py).
if is_postgres(database_url):
    app.config['SQLALCHEMY_ENGINE_OPTIONS'] = db_engine_options(database_url)
app.config['JWT_SECRET_KEY'] = resolve_jwt_secret(os.environ)
validate_email_configuration(os.environ)
# Tileset keys are an HMAC under this; a deployment without it would name new
# tilesets with a public secret, which hashes back into places.
lidar_catalog.key_secret(os.environ)
# An access token lives a day at most: a native app's, and a web sign-in's, which a browser that will not
# keep the refresh cookie holds as the web always has. A web refresh mints 15-minute ones (routes/auth.py).
# Any token tied to a device session (`sid`) is refused the moment that session ends, and a password reset
# revokes older tokens through the per-account session-version claim.
app.config['JWT_ACCESS_TOKEN_EXPIRES'] = timedelta(hours=24)

# Server-side session for the admin dashboard (separate from the SPA's JWT).
# Falls back to the JWT secret so a single strong secret is enough to configure.
app.config['SECRET_KEY'] = os.environ.get('ADMIN_SESSION_SECRET') or app.config['JWT_SECRET_KEY']
app.config.update(
    SESSION_COOKIE_HTTPONLY=True,
    SESSION_COOKIE_SAMESITE='Lax',
    # Secure wherever an HTTPS edge is declared, not only on Fly — this was
    # keyed to FLY_APP_NAME, so moving the app anywhere else silently dropped
    # the flag and sent admin session cookies in the clear.
    SESSION_COOKIE_SECURE=session_cookie_secure(os.environ),
)

db.init_app(app)
jwt = JWTManager(app)


@jwt.token_in_blocklist_loader
def token_is_revoked(_jwt_header, jwt_payload):
    """Reject deleted/suspended users, JWTs predating a password reset, and
    native device sessions that were signed out (see token_revocation)."""

    return is_revoked(jwt_payload)


app.before_request(enforce_affiliation_gate)


# Register Blueprints
app.register_blueprint(export_bp)
app.register_blueprint(terrain_bp)
app.register_blueprint(lidar_bp)
app.register_blueprint(location_bp)
app.register_blueprint(weather_bp)
app.register_blueprint(auth_bp)
app.register_blueprint(lz_bp)
app.register_blueprint(brief_bp)
app.register_blueprint(strip_bp)
app.register_blueprint(saved_routes_bp)
app.register_blueprint(point_sets_bp)
app.register_blueprint(overlay_bp)
app.register_blueprint(threat_set_bp)
app.register_blueprint(documents_bp)
app.register_blueprint(map_layers_bp)
app.register_blueprint(storage_bp)
app.register_blueprint(threat_bp)
app.register_blueprint(route_share_bp)
app.register_blueprint(overlay_image_bp)
app.register_blueprint(aircraft_bp)
app.register_blueprint(admin_bp)
app.register_blueprint(config_bp)
app.register_blueprint(sync_bp)
app.register_blueprint(pack_bp)
app.register_blueprint(team_bp)
app.register_blueprint(survey_bp)
app.register_blueprint(notification_bp)
app.register_blueprint(chart_bp)
app.register_blueprint(place_bp)

# Compute the coarse terrain tiles ahead of the first 3D view, in the
# background; see terrain_tiles. A no-op without TERRAIN_DATA_DIR. Under
# `python app.py` the reloader runs this module twice — in a process that only
# watches files, then in the one that serves — so warm only in the latter.
if not (__name__ == "__main__" and os.environ.get("WERKZEUG_RUN_MAIN") != "true"):
    terrain_tiles.start_warming()
    # The VFR charts' automatic cycle (docs/VFR_CHARTS.md §5.7): a look every 6 hours, only where writes are on and
    # CHART_TILES_DIR is set; whether a look may build is CHART_AUTO's (charts.auto.mode).
    chart_auto.start(app)
    # Keep the place search's index to the FAA's current NASR cycle; a no-op without PLACES_DIR.
    places_refresh.start()
    # Documents' files that nothing names any more (a crash between a write and its commit), once a day; a no-op without DOCUMENTS_DIR.
    document_files.start_sweeping(app)
    # Imported map layers (docs/MAP_LAYERS.md): uploads a restart left are converted, and files nothing names are swept daily.
    map_layer_jobs.start(app, complete_map_layer)
    map_layer_files.start_sweeping(app)
    # Users' files in a bucket (docs/STORAGE.md): the VM's cache kept to its size, hourly.
    storage_housekeeping.start(app)
    # Say at startup what the 3D view will lack, rather than leave it to be
    # found later as a "can't build" panel, or as terrain sitting 30 m off the
    # point cloud. Both have happened after a restart lost its settings.
    if not lidar_builder.configured():
        app.logger.warning("3D: point-cloud builds are off (LIDAR_BUILDER_URL is not set)")
    if os.environ.get("TERRAIN_DATA_DIR") and not terrain_tiles.geoid_grids_available():
        app.logger.warning("3D: geoid grids unavailable, so terrain will sit ~30 m off the "
                           "LiDAR. Set PROJ_NETWORK=ON or install the grids (projsync).")
    # Users' files in a bucket (docs/STORAGE.md): say at once what is missing, rather than at the first upload.
    for problem in storage.problems():
        app.logger.error("Storage: STORAGE_BACKEND is s3 but %s, so users' files cannot be kept (docs/STORAGE.md §6).", problem)
    if storage.in_bucket() and is_production(os.environ) and not os.environ.get("STORAGE_CACHE_DIR"):
        app.logger.warning("Storage: STORAGE_CACHE_DIR is not set, so the cache of documents and survey files is in a temporary "
                           "directory, emptied on redeploy (nothing is lost; they are fetched again).")
    # A survey's photos cannot be taken again; in the temp directory they would go with the next redeploy.
    if is_production(os.environ) and not storage.in_bucket() and not os.environ.get("SURVEY_ASSETS_DIR"):
        app.logger.warning("LZ surveys: SURVEY_ASSETS_DIR is not set, so photos are kept in a temporary "
                           "directory and lost on redeploy. Point it at a persistent, backed-up mount.")
    if is_production(os.environ) and not storage.in_bucket() and not os.environ.get("DOCUMENTS_DIR"):
        app.logger.warning("Documents: DOCUMENTS_DIR is not set, so documents are kept in a temporary directory and lost on "
                           "redeploy. Point it at a persistent mount (docs/DOCUMENTS.md §5.1).")
    from maplayers import files as _layer_files

    _layer_store = _layer_files.store_problem()
    if _layer_store:
        app.logger.warning("Map layers: %s, so a layer would be lost on redeploy: uploads are refused (no_store) until it is a "
                           "persistent mount (docs/MAP_LAYERS.md §5).", _layer_store)
    if is_production(os.environ) and storage.in_bucket() and not os.environ.get("MAP_LAYERS_DIR"):
        app.logger.warning("Map layers: MAP_LAYERS_DIR is not set, so their conversions' scratch (up to three times an upload) "
                           "is in the container's own temporary directory. Point it at a mount with room (docs/STORAGE.md §2.4).")

@app.route('/')
def health_check():
    # On the admin subdomain (admin.ezpztac.app) the root should land on the
    # admin sign-in; every other host (the API domain, the .fly.dev hostname,
    # and Fly's internal health checks) keeps the JSON status response.
    host = (request.host or '').split(':')[0].lower()
    if host.startswith('admin.'):
        return redirect('/admin/login')
    return {
        "status": "online",
        "service": "AvTacTools Backend",
        "version": __version__
    }

with app.app_context():
    db.create_all()
    # create_all doesn't alter existing tables; add columns introduced after
    # a database was first created.
    from sqlalchemy import text
    try:
        db.session.execute(text("ALTER TABLE user ADD COLUMN picture VARCHAR(500)"))
        db.session.commit()
    except Exception:
        db.session.rollback()  # column already exists
    try:
        db.session.execute(text(
            "ALTER TABLE local_credential "
            "ADD COLUMN session_version INTEGER NOT NULL DEFAULT 0"
        ))
        db.session.commit()
    except Exception:
        db.session.rollback()  # column already exists

    # Admin/entitlement columns. "user" is quoted because it is a reserved word
    # in Postgres; each ALTER carries a DEFAULT so existing rows are backfilled.
    for _ddl in (
        'ALTER TABLE "user" ADD COLUMN role VARCHAR(20) NOT NULL DEFAULT \'user\'',
        'ALTER TABLE "user" ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT TRUE',
        'ALTER TABLE "user" ADD COLUMN features JSON',
        'ALTER TABLE "user" ADD COLUMN mil_email VARCHAR(120)',
        'ALTER TABLE "user" ADD COLUMN mil_verified_at TIMESTAMP',
        # DEFAULT TRUE grandfathers everyone who existed before the affiliation
        # gate; new accounts insert access_approved=False via the model default.
        'ALTER TABLE "user" ADD COLUMN access_approved BOOLEAN NOT NULL DEFAULT TRUE',
    ):
        try:
            db.session.execute(text(_ddl))
            db.session.commit()
        except Exception:
            db.session.rollback()  # column already exists
    # user gained mil_pending_email (a .mil address asked for, not yet confirmed). After the ALTERs
    # above, so access_approved is never added here with the model's DEFAULT FALSE.
    sync_table_columns(db, User)
    # Then the addresses the .mil flow once left in mil_email unconfirmed go back to pending,
    # where an emailed invitation does not trust them (routes/auth.py).
    try:
        _moved = keep_unconfirmed_mil_addresses_pending()
        if _moved:
            app.logger.warning("auth: %d unconfirmed .mil address(es) moved back to pending", _moved)
    except Exception:  # noqa: BLE001 — never block boot; the next start tries again
        db.session.rollback()
        app.logger.exception("auth: could not settle unconfirmed .mil addresses")

    # aircraft_profile is young enough that deployments (and dev databases from
    # a reloader that caught the model mid-change) can hold an older shape of
    # the table. Rather than hand-maintain an ALTER per column the way the
    # tables above do, diff the model against the live schema and add whatever
    # is absent.
    sync_table_columns(db, AircraftProfile)
    # user gained `notification_settings` (docs/NOTIFICATIONS.md §5); the ALTERs above came before schema_sync.
    sync_table_columns(db, User)
    # login_event gained `client` (the X-EZPZ-Client app version) after launch.
    sync_table_columns(db, LoginEvent)
    # account_token gained the refresh-token columns (family, client, session_version).
    sync_table_columns(db, AccountToken)
    # lz_survey_revision gained `page` (what a published page said of itself) after step L1 made the table.
    sync_table_columns(db, LzSurveyRevision)
    # survey_book gained a uuid, a team and archiving when one book became many (step L5).
    sync_table_columns(db, SurveyBook)
    # data_job gained a chart build's columns (build, stage, work_done, work_total, token; docs/VFR_CHARTS.md §5).
    sync_table_columns(db, DataJob)
    if not ensure_unique_index(db, SurveyBook, ('uuid',), 'ux_survey_book_uuid'):
        app.logger.warning("surveys: could not add the uuid index on survey_book")
    # Saved records (and a user's own aircraft profiles) gained the sync columns (client_uuid, revision, deleted_at,
    # change_seq, last_idem_key). The unique index that stops a retried create
    # duplicating has to be added by hand: create_all never alters an existing table.
    for _model in (SavedLZ, SavedRoute, SavedPointSet, SavedBrief, SavedThreatSet, SavedDocument, SavedMapLayer, AircraftProfile):
        sync_table_columns(db, _model)
        if not ensure_unique_index(
            db, _model, ('user_id', 'client_uuid'), f'ux_{_model.__tablename__}_user_client_uuid'
        ):
            app.logger.warning("sync: could not add the client_uuid index on %s", _model.__tablename__)
    # saved_document gained the original a document was made from (docs/DOCUMENTS.md §16.3): its hash is looked up wherever a
    # file is released, as the PDF's and the text's are.
    if not ensure_index(db, SavedDocument, ('original_sha256',), 'ix_saved_document_original_sha256'):
        app.logger.warning("documents: could not add the original_sha256 index on saved_document")

    # Master aircraft profiles. Fills in missing slugs only — admin edits and
    # user-created profiles are never touched.
    try:
        seed_aircraft_profiles(db, AircraftProfile)
    except Exception:
        db.session.rollback()

if __name__ == '__main__':
    app.run(debug=True, port=5000)
