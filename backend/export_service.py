"""The Mapbox public token the web's code was written with, which ``GET /api/config`` hands the native apps until
``MAPBOX_PUBLIC_TOKEN`` is set (`routes/config_routes.py`). It is only ever drawn on a screen: Mapbox's Product Terms (§1.7) allow
no printed or static digital copy of its maps, so nothing the server prints or writes to a file is drawn from Mapbox (the brief's
figures and the LZ surveys are USGS's and USDA's: `brief/figures.py`). The export package that once wrote Mapbox's imagery into a
GeoTIFF and a JPEG, which no client called, was removed on 2026-12-06.
"""

MAPBOX_ACCESS_TOKEN = "pk.eyJ1IjoiY21jZmFkZGVuOSIsImEiOiJjbWxvNGhhYWIwNmpmM2VvbTJ5YjJ3MmZxIn0.zxZ__KSBdP8KuLN0rzULlw"
