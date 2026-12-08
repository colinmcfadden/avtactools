"""Strip charts printed on their own, from the web's Export menu (docs/STRIP_CHARTS.md): ``POST /api/strips/pdf``.

The brief has strip charts in its appendix; a crew that wants them without a brief (a route, a sheet of its own at 1:50,000) asks
here. The client cuts the routes into strips as the brief does (compile.js's ``stripChartsOfRoutes``) and adds the MGRS grid and, as
the person has them on in the Layers control, the legs' doghouses and the tick marks; this draws them on a public-domain base map
(never Mapbox's: its terms allow no printed copy) with the person's own imported map layers over it, and Gotenberg prints them.
Nothing is kept. A map layer is drawn only where the person may see its file now (``maplayers.access``), whatever the body names.
"""

import io
import re

from flask import Blueprint, jsonify, request, send_file
from flask_jwt_extended import get_jwt_identity, jwt_required

import terrain_tiles
from brief import gotenberg, pages
from entitlements import require_feature
from maplayers import access as layer_access, core as layer_core
from models import User, db
from routes.storage_routes import answer_storage_errors

strip_bp = Blueprint('strips', __name__)
answer_storage_errors(strip_bp)          # a map layer in a bucket that does not answer (docs/STORAGE.md §5)

# Sixty strips, each with its grid, doghouses and ticks, are a few hundred kilobytes; a brief's model is held to 4 MB.
MAX_BODY_BYTES = 4 * 1024 * 1024
MAX_LAYERS = 8


def _layers(body, user):
    """The map layers asked for that the person may see, bottom first: ``[{sha256, opacity, name}]``."""
    asked = body.get('layers') if isinstance(body, dict) and isinstance(body.get('layers'), list) else []
    wanted = []
    for layer in asked[:MAX_LAYERS]:
        if not isinstance(layer, dict) or not layer_core.is_sha256(layer.get('sha256')):
            continue
        opacity = layer.get('opacity')
        opacity = opacity if isinstance(opacity, (int, float)) and not isinstance(opacity, bool) else 100
        name = layer.get('name') if isinstance(layer.get('name'), str) else ''
        wanted.append({'sha256': layer['sha256'], 'opacity': max(10, min(100, opacity)), 'name': name[:100]})
    seen = layer_access.files_seen_by(user, [w['sha256'] for w in wanted]) if wanted and user else set()
    return [w for w in wanted if w['sha256'] in seen]


@strip_bp.route('/api/strips/pdf', methods=['POST'])
@jwt_required()
@require_feature('exports')
@terrain_tiles.pauses_warming
def strips_pdf():
    """The strips the client cut, printed three to a page. 503 when this server has no Gotenberg."""
    if request.content_length and request.content_length > MAX_BODY_BYTES:
        return jsonify({"error": "Too many strips to print at once.", "code": "too_large"}), 413
    body = request.get_json(silent=True)
    if not gotenberg.url():
        return jsonify({"error": "The PDF is not available on this server.", "code": "pdf_unavailable"}), 503
    user = db.session.get(User, int(get_jwt_identity()))
    try:
        html, header, footer, files, paper = pages.build_strips(body, _layers(body, user))
    except pages.BadModel as exc:
        return jsonify({"error": str(exc), "code": "invalid_strips"}), 400
    try:
        pdf = gotenberg.print_pdf(html, header, footer, files, paper)
    except gotenberg.Unavailable:
        return jsonify({"error": "The PDF is not available on this server.", "code": "pdf_unavailable"}), 503
    except gotenberg.Failed:
        return jsonify({"error": "The PDF could not be made. Try again in a moment.", "code": "pdf_failed"}), 502
    name = re.sub(r'[^A-Za-z0-9 _-]+', '', str(body.get('name') or '')).strip() or 'routes'
    response = send_file(io.BytesIO(pdf), mimetype='application/pdf', as_attachment=True, download_name=f'{name} strips.pdf')
    response.headers['Cache-Control'] = 'no-store'
    return response
