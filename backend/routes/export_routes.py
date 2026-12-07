from flask import Blueprint, request, send_file
from openpyxl import load_workbook
from openpyxl.drawing.image import Image as ExcelImage
from io import BytesIO
from flask_jwt_extended import jwt_required

# The LZ card's spreadsheet. Its picture is drawn by the web (feature/export/captureCard.js), never from Mapbox's tiles: Mapbox's terms
# allow no printed copy, so a Mapbox base map is swapped for USGS's or USDA's for the capture.
export_bp = Blueprint('export_bp', __name__)


def set_cell_value(ws, coordinate, value):
    """Write through a merged range by targeting its writable top-left cell."""
    for merged_range in ws.merged_cells.ranges:
        if coordinate in merged_range:
            ws.cell(merged_range.min_row, merged_range.min_col).value = value
            return

    ws[coordinate] = value


@export_bp.route('/api/generate-excel', methods=['POST'])
@jwt_required()
def generate_excel():
    # 1. Get Data and Image from the request
    # (Assuming you send data as form-data: 'json_data' and 'map_image')
    data = request.form 
    image_file = request.files['map_image']

    # 2. Load the Template
    template_path = 'lz_template.xlsx'
    wb = load_workbook(template_path)
    ws = wb.active  # Get the first sheet

    wpn_status = str(data.get('weapons_status', '')).strip()
    wpn_control = str(data.get('weapons_control', '')).strip()
    wpn_control_valid_values = [val for val in (wpn_status, wpn_control) if val and val.lower() != "none"]

    ldg_formation = str(data.get('ldg_formation', '')).strip()
    to_formation = str(data.get('to_formation', '')).strip()
    spacing = str(data.get('spacing', '')).strip()
    ldg_formspacing_valid = [val for val in (ldg_formation, spacing) if val and val.lower() != "n/a"]
    to_formspacing_valid = [val for val in (to_formation, spacing) if val and val.lower() != "n/a"]

    # 3. Fill in the Text Data (Mapping specific cells)
    set_cell_value(ws, 'A1', data.get('lz_label'))
    set_cell_value(ws, 'B1', data.get('lz_name'))

    set_cell_value(ws, 'D2', data.get('objective'))
    set_cell_value(ws, 'D3', data.get('mgrs_grid'))
    set_cell_value(ws, 'D4', data.get('lat_long'))
    set_cell_value(ws, 'D5', data.get('elevation'))
    
    # Bottom Data Block
    set_cell_value(ws, 'A23', data.get('call_sign'))
    set_cell_value(ws, 'C23', data.get('freq'))
    set_cell_value(ws, 'D23', "/".join(ldg_formspacing_valid))
    set_cell_value(ws, 'E23', data.get('land_dir'))
    set_cell_value(ws, 'H23', data.get('go_around'))
    set_cell_value(ws, 'J23', data.get('takeoff_dir'))
    set_cell_value(ws, 'J25', "/".join(to_formspacing_valid))
    set_cell_value(ws, 'F24', data.get('door'))
    set_cell_value(ws, 'F25', data.get('load'))
    set_cell_value(ws, 'C25', "/".join(wpn_control_valid_values))
    set_cell_value(ws, 'A26', data.get('remarks'))

    set_cell_value(ws, 'A28', data.get('lz_label'))
    set_cell_value(ws, 'B28', data.get('lz_name'))

    # 4. Insert the Map Image
    # Need to process the image stream to make it Excel-compatible
    #img_stream = BytesIO(image_file.read())
    img = ExcelImage(image_file)
    
    # Resize image to fit the cell
    img.width = 663
    img.height = 555
    
    # Anchor the image to a specific cell (Top-Left corner of the image)
    ws.add_image(img, 'A6')

    # 5. Save to Memory and Return
    output_stream = BytesIO()
    wb.save(output_stream)
    output_stream.seek(0)

    return send_file(
        output_stream,
        as_attachment=True,
        download_name=f"{data.get('lz_label', 'LZ')}_{data.get('lz_name', 'CARD')}.xlsx",
        mimetype='application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
    )
