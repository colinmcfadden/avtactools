"""What the server makes of threats sent to ForeFlight, ATAK or Aero App, recorded for the native apps.

`contracts/fixtures/threats/send.json` is what the web asks for (its own code writes it); this posts each of those bodies to
the real route and keeps the answer in `threats/kmz.json`: the KML whole, and how it came (its media type and file name). The
elevation tiles are other people's, so the terrain is stood in for: a ridge east of each radar, over a gentle slope, as in the
recorded terrain mask (test_network_fixtures.py). The viewshed, the mask's outlines and the document are the server's own.

A native app reads this to hold its own request to the web's, and its KMZ reader to a file the server really writes.

    cd backend; $env:UPDATE_CONTRACTS="1"; python -m pytest tests/test_threat_kmz_fixture.py
"""

import io
import json
import os
import re
import sys
import zipfile
from pathlib import Path
from unittest import mock

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import numpy as np  # noqa: E402

from auth_harness import NativeAuthCase  # noqa: E402
from routes import threat_routes  # noqa: E402
from routes.threat_routes import threat_bp  # noqa: E402

THREATS = BACKEND_DIR.parent / "contracts" / "fixtures" / "threats"
SEND = THREATS / "send.json"
FIXTURE = THREATS / "kmz.json"
UPDATE = os.environ.get("UPDATE_CONTRACTS") == "1"
COORDINATE = re.compile(r"-?\d+\.\d{6}")


def terrain(lat, lon, radius_m):
    """A 160 by 160 grid of 60 m cells round the radar, a north-south ridge to its east."""
    size = 160
    _rows, cols = np.mgrid[0:size, 0:size]
    dem = (300.0 + 0.1 * cols + 90.0 * np.exp(-((cols - 110) ** 2) / 40.0)).astype(np.float32)
    return dem, {"radar_row": 80.0, "radar_col": 70.0, "mpp": 60.0,
                 "south": lat - 0.043, "north": lat + 0.043, "west": lon - 0.046, "east": lon + 0.059}


def apart_from_last_digits(a, b):
    """Two KMLs alike but for a coordinate's sixth decimal, which two maths libraries may round either way."""
    if COORDINATE.sub("#", a) != COORDINATE.sub("#", b):
        return False
    return all(abs(float(x) - float(y)) <= 1.5e-6 for x, y in zip(COORDINATE.findall(a), COORDINATE.findall(b)))


class ThreatKmzFixture(NativeAuthCase):
    extra_blueprints = (threat_bp,)

    def test_the_recorded_files_are_what_the_server_writes(self):
        self.make_account()
        head = {"Authorization": f'Bearer {self.login()["access_token"]}'}
        cases = []
        with mock.patch.object(threat_routes, "fetch_dem", side_effect=terrain):
            for case in json.loads(SEND.read_text(encoding="utf-8"))["cases"]:
                response = self.client.post("/api/threats-kmz", headers=head, json=case["body"])
                kept = {"name": case["name"], "status": response.status_code, "mediaType": response.mimetype}
                if response.status_code == 200:
                    data = response.get_data()
                    zipped = case["format"] == "kmz"
                    kept["entry"] = zipfile.ZipFile(io.BytesIO(data)).namelist()[0] if zipped else None
                    kept["kml"] = (zipfile.ZipFile(io.BytesIO(data)).read("doc.kml") if zipped else data).decode("utf-8")
                else:
                    kept["error"] = response.get_json()["error"]
                cases.append(kept)
        self.assertEqual([c["status"] for c in cases], [200, 200, 200, 400])
        self.assertIn("mask 50 ft", cases[0]["kml"], "the terrain masks are in the file")
        document = {
            "description": "What POST /api/threats-kmz answers to each body of threats/send.json, in order: the KML whole (a KMZ holds it as "
                           "`entry`), over a made-up terrain, or the refusal. Coordinates have six decimals and compare to the last digit.",
            "generatedBy": "backend/tests/test_threat_kmz_fixture.py (UPDATE_CONTRACTS=1)",
            "cases": cases,
        }
        if UPDATE:
            FIXTURE.write_text(self.dumps(document), encoding="utf-8", newline="\n")
            return
        committed = json.loads(FIXTURE.read_text(encoding="utf-8"))["cases"]
        self.assertEqual(len(committed), len(cases))
        for old, new in zip(committed, cases):
            self.assertEqual({k: v for k, v in old.items() if k != "kml"}, {k: v for k, v in new.items() if k != "kml"})
            self.assertTrue(apart_from_last_digits(old.get("kml", ""), new.get("kml", "")),
                            f"{new['name']}: the file changed; review it, then regenerate")

    @staticmethod
    def dumps(document):
        lines = ["{"]
        for key in ("description", "generatedBy"):
            lines.append(f"  {json.dumps(key)}: {json.dumps(document[key], ensure_ascii=False)},")
        lines.append('  "cases": [')
        lines.append(",\n".join("    " + json.dumps(case, ensure_ascii=False) for case in document["cases"]))
        lines += ["  ]", "}"]
        return "\n".join(lines) + "\n"
