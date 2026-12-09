"""A whole mission printed as a landscape map book, from the web's Export menu: ``POST /api/mission/pdf`` (brief/mission.py).

The web gathers what is planned and lays the pages out (feature/missionPdf/missionPdf.js); this draws each page on a public-domain
base map and Gotenberg prints them. Nothing is kept: neither the mission nor the PDF is stored or logged. Gated as the strip charts
are, by ``exports``.
"""

import io
import re

from flask import Blueprint, jsonify, request, send_file
from flask_jwt_extended import jwt_required

import terrain_tiles
from brief import gotenberg, mission
from entitlements import require_feature

mission_pdf_bp = Blueprint('mission_pdf', __name__)

# Two dozen pages' grids, a few routes of thousands of points and their nav logs are a megabyte or two.
MAX_BODY_BYTES = 8 * 1024 * 1024


@mission_pdf_bp.route('/api/mission/pdf', methods=['POST'])
@jwt_required()
@require_feature('exports')
@terrain_tiles.pauses_warming
def mission_pdf():
    """The mission the web gathered, printed: the overview, the pages at the scale asked for, and the tables. 503 when this server
    has no Gotenberg."""
    if request.content_length and request.content_length > MAX_BODY_BYTES:
        return jsonify({"error": "The mission is too large to print at once.", "code": "too_large"}), 413
    body = request.get_json(silent=True)
    if not gotenberg.url():
        return jsonify({"error": "The PDF is not available on this server.", "code": "pdf_unavailable"}), 503
    try:
        html, header, footer, files, paper = mission.build(body)
    except mission.BadMission as exc:
        return jsonify({"error": str(exc), "code": "invalid_mission"}), 400
    try:
        pdf = gotenberg.print_pdf(html, header, footer, files, paper)
    except gotenberg.Unavailable:
        return jsonify({"error": "The PDF is not available on this server.", "code": "pdf_unavailable"}), 503
    except gotenberg.Failed:
        return jsonify({"error": "The PDF could not be made. Try again in a moment.", "code": "pdf_failed"}), 502
    name = re.sub(r'[^A-Za-z0-9 _-]+', '', str(body.get('name') or '')).strip() or 'mission'
    response = send_file(io.BytesIO(pdf), mimetype='application/pdf', as_attachment=True, download_name=f'{name} map.pdf')
    response.headers['Cache-Control'] = 'no-store'
    return response
