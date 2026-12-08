"""Route share links for the ForeFlight QR fallback.

  POST /api/route-share   (auth)  store a route's GPX + FPL, return a token URL
  GET  /r/<token>         (public) landing page offering the downloads
  GET  /r/<token>/route.gpx | route.fpl  (public) the files themselves
  GET  /r/<token>/routes/<n>.gpx  (public) a route set's n-th route, alone

A whole route set leaves `fpl` out (a Garmin flight plan holds one route), and
route.fpl answers 404. It sends `routes`, a GPX file for each of its routes in
order ([{name, gpx}]), beside `gpx`, its one file of every route. ForeFlight
joins the routes of one GPX into one flight plan, a straight line from each
route's end to the next route's start (the owner, 2026-12-06), so the page
offers a file for each route to import into ForeFlight, and the one file below
them for other apps. A request with no `routes` (a page from before) is shared
as the one file alone, as it always was.

Minting a link requires sign-in; the token URL itself is public so it can be
scanned on an iPad that isn't signed in. Files are served as attachments (never
rendered), and the only place the route name reaches HTML is the landing page,
where it is escaped.
"""

import io
import re
import html

from flask import Blueprint, request, jsonify, send_file, url_for, current_app, Response
from flask_jwt_extended import jwt_required

from route_share_store import RouteShareStore
from entitlements import require_feature

route_share_bp = Blueprint('route_share', __name__)

SHARE_TTL_SECONDS = 1800
_MAX_XML_BYTES = 512 * 1024
# A route set's routes on one link; past it a set is refused as too large.
_MAX_ROUTES = 100

_store = RouteShareStore(ttl_seconds=SHARE_TTL_SECONDS)


def _safe_filename(name, fallback='route'):
    base = re.sub(r'[^\w-]+', '_', (name or '').strip()) or fallback
    return base[:60]


def _no_store(response):
    response.headers['Cache-Control'] = 'no-store'
    return response


@route_share_bp.route('/api/route-share', methods=['POST'])
@jwt_required()
@require_feature('exports')
def create_route_share():
    body = request.get_json(silent=True) or {}
    name = body.get('name')
    gpx = body.get('gpx')
    fpl = body.get('fpl')

    routes = body.get('routes')

    # `fpl` left out (or null) is a route set: its GPX holds every route, and there is no flight
    # plan to go with it. Anything else that is not a flight plan's text is refused, as it always was.
    with_fpl = fpl is not None
    if not isinstance(gpx, str) or not gpx:
        return jsonify({'error': 'Both gpx and fpl route content are required'}), 400
    if with_fpl and (not isinstance(fpl, str) or not fpl):
        return jsonify({'error': 'Both gpx and fpl route content are required'}), 400

    # A route set's file for each route ([{name, gpx}], in order); null is none. A route has a flight plan
    # and no list of routes.
    route_files = []
    if routes is not None:
        if with_fpl or not isinstance(routes, list) or not routes:
            return jsonify({'error': 'routes must be a list of route files'}), 400
        for entry in routes:
            route_name = entry.get('name', '') if isinstance(entry, dict) else None
            route_gpx = entry.get('gpx') if isinstance(entry, dict) else None
            if not isinstance(route_name, str) or not isinstance(route_gpx, str) or not route_gpx:
                return jsonify({'error': 'routes must be a list of route files'}), 400
            route_files.append((route_name.strip()[:60], route_gpx.encode('utf-8')))
        if len(route_files) > _MAX_ROUTES:
            return jsonify({'error': 'Route set is too large to share'}), 413

    gpx_bytes = gpx.encode('utf-8')
    fpl_bytes = fpl.encode('utf-8') if with_fpl else None
    if (
        len(gpx_bytes) > _MAX_XML_BYTES
        or (with_fpl and len(fpl_bytes) > _MAX_XML_BYTES)
        or any(len(data) > _MAX_XML_BYTES for _, data in route_files)
    ):
        return jsonify({'error': 'Route is too large to share'}), 413

    # Keep the readable name (spaces intact) for the landing page; the filename
    # is sanitized only when a file is actually served.
    display_name = (name.strip()[:60] if isinstance(name, str) and name.strip() else 'Route')
    try:
        token = _store.create(display_name, gpx_bytes, fpl_bytes, routes=route_files)
    except ValueError:
        return jsonify({'error': 'Route is too large to share'}), 413

    response = jsonify({
        'sharePath': url_for('route_share.share_landing', token=token),
        'expiresInSeconds': SHARE_TTL_SECONDS,
    })
    return _no_store(response), 201


_EXPIRED_PAGE = """<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Link expired</title></head>
<body style="font-family:-apple-system,system-ui,sans-serif;background:#101317;color:#e7eaee;
display:flex;align-items:center;justify-content:center;height:100vh;margin:0;text-align:center">
<div><h2>Link expired</h2><p style="color:#97a0ab">This route share link is no longer
available. Generate a new QR code from the planner.</p></div></body></html>"""


@route_share_bp.route('/r/<token>', methods=['GET'])
def share_landing(token):
    share = _store.get(token)
    if share is None:
        return _no_store(Response(_EXPIRED_PAGE, mimetype='text/html')), 410

    name = html.escape(share.name)
    gpx_url = url_for('route_share.share_file', token=token, kind='gpx')
    extra = ''
    if share.routes:
        # A route set, a file for each route: ForeFlight joins the routes of one file into one flight plan.
        count = len(share.routes)
        if count == 1:
            intro = 'A GPX file for the one route. Import it into ForeFlight: it comes in as a flight plan of its own.'
        else:
            intro = f'A GPX file for each of the {count} routes. Import each into ForeFlight: each comes in as a flight plan of its own.'
        what = 'routes'
        gpx_buttons = '\n  '.join(
            f'<a class="btn gpx" href="{url_for("route_share.share_route_file", token=token, number=number)}" download>'
            f'{html.escape(_route_label(route_name, number))}</a>'
            for number, (route_name, _) in enumerate(share.routes, start=1)
        )
        steps = ('<li>Tap a route above.</li>',
                 '<li>Open the file (Files app or the download banner).</li>',
                 '<li>Share &rarr; <b>ForeFlight</b> (or &ldquo;Copy to ForeFlight&rdquo;).</li>')
        if count > 1:
            steps += ('<li>Do the same for the next route.</li>',)
        extra = ('\n  <p class="sub">For other apps, every route in one file. ForeFlight joins the routes of one file into one '
                 'flight plan, with a straight line from each route&rsquo;s end to the next route&rsquo;s start, so send it the '
                 'routes above one at a time.</p>'
                 f'\n  <a class="btn fpl" href="{gpx_url}" download>All {count} route{"" if count == 1 else "s"} in one GPX</a>')
    elif share.fpl is None:
        # A route set: one GPX with every route in it, and nothing else to offer.
        intro = 'Download the route set, then import it into ForeFlight. Every route of the set is in the one GPX file.'
        what = 'routes'
        gpx_buttons = f'<a class="btn gpx" href="{gpx_url}" download>Download GPX</a>'
        steps = ('<li>Tap the download above.</li>',
                 '<li>Open the file (Files app or the download banner).</li>',
                 '<li>Share &rarr; <b>ForeFlight</b> (or &ldquo;Copy to ForeFlight&rdquo;).</li>')
    else:
        fpl_url = url_for('route_share.share_file', token=token, kind='fpl')
        intro = 'Download a route file, then import it into ForeFlight.'
        what = 'route'
        gpx_buttons = (f'<a class="btn gpx" href="{gpx_url}" download>Download GPX (recommended)</a>'
                       f'\n  <a class="btn fpl" href="{fpl_url}" download>Download Garmin .fpl</a>')
        steps = ('<li>Tap a download above.</li>',
                 '<li>Open the file (Files app or the download banner).</li>',
                 '<li>Share &rarr; <b>ForeFlight</b> (or &ldquo;Copy to ForeFlight&rdquo;).</li>',
                 '<li>Find the route under <b>Flights</b>; the waypoints load into <b>User Waypoints</b>.</li>')
    steps = '\n    '.join(steps)
    page = f"""<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{name} — {what}</title>
<style>
  body{{font-family:-apple-system,system-ui,sans-serif;background:#101317;color:#e7eaee;
    margin:0;padding:24px;display:flex;justify-content:center}}
  .card{{max-width:420px;width:100%}}
  h1{{font-size:1.2rem;letter-spacing:.02em}}
  .sub{{color:#97a0ab;font-size:.9rem;line-height:1.5}}
  a.btn{{display:block;text-align:center;margin:12px 0;padding:15px;border-radius:10px;
    text-decoration:none;font-weight:700;font-size:1.05rem}}
  a.gpx{{background:#3d84b3;color:#fff}}
  a.fpl{{background:#21262f;color:#e7eaee;border:1px solid rgba(255,255,255,.16)}}
  ol{{color:#97a0ab;font-size:.85rem;line-height:1.6;padding-left:1.2em}}
</style></head>
<body><div class="card">
  <h1>{name}</h1>
  <p class="sub">{intro}</p>
  {gpx_buttons}
  <p class="sub">To import on the iPad:</p>
  <ol>
    {steps}
  </ol>{extra}
  <p class="sub" style="font-size:.75rem">This link expires in 30 minutes.</p>
</div></body></html>"""
    return _no_store(Response(page, mimetype='text/html'))


def _route_label(route_name, number):
    """What a set's route is called on its page and as a file: its name, or its place in the set."""
    return route_name or f'Route {number}'


def _gpx_attachment(data, name):
    response = send_file(
        io.BytesIO(data),
        mimetype='application/gpx+xml',
        as_attachment=True,
        download_name=f'{_safe_filename(name)}.gpx',
        max_age=0,
    )
    return _no_store(response)


@route_share_bp.route('/r/<token>/routes/<int:number>.gpx', methods=['GET'])
def share_route_file(token, number):
    share = _store.get(token)
    if share is None:
        return jsonify({'error': 'This download link has expired'}), 410
    if not 1 <= number <= len(share.routes):
        return _no_store(jsonify({'error': 'This link has no such route'})), 404
    route_name, data = share.routes[number - 1]
    return _gpx_attachment(data, _route_label(route_name, number))


@route_share_bp.route('/r/<token>/route.<kind>', methods=['GET'])
def share_file(token, kind):
    if kind not in ('gpx', 'fpl'):
        return jsonify({'error': 'Unknown file type'}), 404
    share = _store.get(token)
    if share is None:
        return jsonify({'error': 'This download link has expired'}), 410

    if kind == 'gpx':
        data, mimetype = share.gpx, 'application/gpx+xml'
    elif share.fpl is None:
        # A route set's link: a flight plan holds one route, so there is none for a set.
        return _no_store(jsonify({'error': 'This link has no .fpl file'})), 404
    else:
        data, mimetype = share.fpl, 'application/xml'

    response = send_file(
        io.BytesIO(data),
        mimetype=mimetype,
        as_attachment=True,
        download_name=f'{_safe_filename(share.name)}.{kind}',
        max_age=0,
    )
    return _no_store(response)
