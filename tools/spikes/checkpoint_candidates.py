"""Spike, not part of the app: rank features near a route's checkpoints (docs/CHECKPOINT_SUGGESTIONS.md §10).

It measures the rules approach on one route: what OpenStreetMap and a DEM hold round each checkpoint, how a few
plain rules rank it, and how long each step takes. Nothing here is imported by the API or the web.

    backend/venv/bin/python tools/spikes/checkpoint_candidates.py                # the OP DK fixture route
    backend/venv/bin/python tools/spikes/checkpoint_candidates.py --radius 1500 --json out.json

Sources, each keyless:
- OpenStreetMap through the public Overpass API (one query a checkpoint; fair use only, never from production);
- AWS Terrarium tiles at zoom 12 (about 32 m at 34°N), for peaks and for line of sight from the last 1,500 m of the
  inbound leg.

What it does not do (the plan says how a real one would): NHD hydrography, the FAA's obstacle file, GNIS beyond
what OSM imported from it, LiDAR, tree height (a flat 20 m canopy stands in), and any check that a feature is
still there.
"""

from __future__ import annotations

import argparse
import io
import json
import math
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image

REPO = Path(__file__).resolve().parents[2]
OVERPASS = "https://overpass-api.de/api/interpreter"
TERRARIUM = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
USER_AGENT = "ezpz-checkpoint-spike/0.1"
ZOOM = 12
FT = 0.3048
CANOPY_M = 20.0          # a hardwood canopy in north Georgia; the DEM is bare earth
INBOUND_M = 1500.0       # line of sight from the last 1,500 m of the inbound leg: TC 3-04.4 4-121's range for
                         # recognising an object by its shape in high light (500 m in low light)
SAMPLE_M = 100.0         # observer spacing along it

# Each kind's base score by day and under NVGs (0 to 1), and the height it stands above its ground for line of
# sight. These are the spike's guesses, to be tuned against the owner's routes (§9 of the plan); where TC 3-04.4
# (July 2022, chapter 4) speaks to a kind, its paragraph is named.
KINDS = {
    "lake":          (0.90, 0.90, 0.0,  "water reads by day and under NVGs"),
    "dam":           (0.90, 0.80, 5.0,  "a dam with its lake"),
    "town":          (0.70, 0.90, 10.0, "lights at night"),
    "bridge":        (0.80, 0.70, 5.0,  "a road over water (4-152)"),
    "confluence":    (0.70, 0.60, 0.0,  "two named rivers or creeks meet (4-141)"),
    "intersection":  (0.55, 0.45, 2.0,  "two roads meet (4-151: if accurately plotted)"),
    "rail_crossing": (0.40, 0.30, 2.0,  "road crosses rail (4-153: poor unless in open fields)"),
    "peak":          (0.60, 0.50, 0.0,  "a summit with relief (4-108, 4-141)"),
    "saddle":        (0.45, 0.35, 0.0,  "a named gap"),
    "tower":         (0.40, 0.85, 60.0, "a mast; large structures read at night (4-107)"),
    "airfield":      (0.85, 0.80, 0.0,  "a runway"),
}
ROAD_RANK = {"motorway": 5, "trunk": 4, "primary": 3, "secondary": 2, "tertiary": 1, "unclassified": 0,
             "residential": 0}


def fetch(url, data=None, tries=3):
    for attempt in range(tries):
        try:
            request = urllib.request.Request(url, data=data, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=120) as response:
                return response.read()
        except Exception:
            if attempt == tries - 1:
                raise
            time.sleep(2 + 3 * attempt)


# --- geometry (a local flat frame is enough over a few kilometres) --------------------------------------------

def metres(a, b):
    """Great-circle distance in metres between (lat, lon) pairs."""
    lat1, lon1, lat2, lon2 = map(math.radians, (*a, *b))
    h = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    return 2 * 6371008.8 * math.asin(math.sqrt(h))


def toward(a, b, fraction):
    return (a[0] + (b[0] - a[0]) * fraction, a[1] + (b[1] - a[1]) * fraction)


def ring_area_m2(ring):
    if len(ring) < 4:
        return 0.0
    lat0 = sum(p[0] for p in ring) / len(ring)
    k = math.cos(math.radians(lat0)) * 111320.0
    xs = [p[1] * k for p in ring]
    ys = [p[0] * 110540.0 for p in ring]
    return abs(sum(xs[i] * ys[i + 1] - xs[i + 1] * ys[i] for i in range(len(ring) - 1))) / 2


def cross_track(point, a, b):
    """Distance in metres from point to the segment a–b."""
    lat0 = math.radians(a[0])
    kx, ky = math.cos(lat0) * 111320.0, 110540.0
    px, py = (point[1] - a[1]) * kx, (point[0] - a[0]) * ky
    bx, by = (b[1] - a[1]) * kx, (b[0] - a[0]) * ky
    length2 = bx * bx + by * by
    t = 0.0 if length2 == 0 else max(0.0, min(1.0, (px * bx + py * by) / length2))
    return math.hypot(px - t * bx, py - t * by)


# --- terrain --------------------------------------------------------------------------------------------------

class Dem:
    """Terrarium heights at one zoom, tiles fetched as needed and kept in memory and on disk."""

    def __init__(self, cache: Path):
        self.cache = cache
        self.tiles = {}
        self.fetched = 0

    def tile(self, x, y):
        key = (x, y)
        if key not in self.tiles:
            path = self.cache / f"t{ZOOM}_{x}_{y}.png"
            if path.exists():
                raw = path.read_bytes()
            else:
                raw = fetch(TERRARIUM.format(z=ZOOM, x=x, y=y))
                path.write_bytes(raw)
                self.fetched += 1
            rgb = np.asarray(Image.open(io.BytesIO(raw)).convert("RGB"), dtype=np.float64)
            self.tiles[key] = rgb[..., 0] * 256 + rgb[..., 1] + rgb[..., 2] / 256 - 32768
        return self.tiles[key]

    @staticmethod
    def pixel(lat, lon):
        n = 2 ** ZOOM * 256
        x = (lon + 180) / 360 * n
        y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n
        return x, y

    @staticmethod
    def latlon(px, py):
        n = 2 ** ZOOM * 256
        lon = px / n * 360 - 180
        lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * py / n))))
        return lat, lon

    def height(self, lat, lon):
        px, py = self.pixel(lat, lon)
        x, y = int(px), int(py)
        return float(self.tile(x // 256, y // 256)[y % 256, x % 256])

    def window(self, lat, lon, radius_m):
        """A height grid round a point, with the pixel of its corner, for finding peaks."""
        px, py = self.pixel(lat, lon)
        metres_per_px = 156543.034 * math.cos(math.radians(lat)) / 2 ** ZOOM
        r = int(radius_m / metres_per_px) + 1
        x0, y0 = int(px) - r, int(py) - r
        grid = np.empty((2 * r + 1, 2 * r + 1))
        for j in range(2 * r + 1):
            for i in range(2 * r + 1):
                x, y = x0 + i, y0 + j
                grid[j, i] = self.tile(x // 256, y // 256)[y % 256, x % 256]
        return grid, x0, y0, metres_per_px


def sees(dem, observer, observer_msl_m, target, target_top_m):
    """True when the straight line from the observer to the top of the target clears the ground and canopy."""
    distance = metres(observer, target)
    steps = max(2, int(distance / 30))
    for k in range(1, steps):
        f = k / steps
        lat, lon = toward(observer, target, f)
        ground = dem.height(lat, lon)
        canopy = CANOPY_M if distance * (1 - f) > 100 else 0.0
        line = observer_msl_m + (target_top_m - observer_msl_m) * f
        if ground + canopy > line:
            return False
    return True


# --- OpenStreetMap --------------------------------------------------------------------------------------------

def overpass_query(lat, lon, radius):
    a = f"(around:{radius},{lat},{lon})"
    roads = "^(" + "|".join(ROAD_RANK) + ")$"
    return f"""[out:json][timeout:90];
(
  way{a}[highway~"{roads}"];
  way{a}[railway=rail];
  way{a}[waterway~"^(river|stream|canal)$"];
  way{a}[natural=water];
  relation{a}[natural=water];
  way{a}[waterway=dam];
  node{a}[waterway=dam];
  node{a}[railway=level_crossing];
  node{a}[man_made~"^(tower|mast|water_tower)$"];
  way{a}[power=line];
  node{a}[natural~"^(peak|saddle)$"];
  node{a}[place~"^(city|town|village|hamlet)$"];
  way{a}[aeroway=runway];
);
out body geom;"""


def name_of(tags):
    return tags.get("name") or tags.get("ref") or ""


def candidates_from_osm(elements):
    out = []
    ways = [e for e in elements if e["type"] == "way"]
    roads = [w for w in ways if w.get("tags", {}).get("highway") in ROAD_RANK]
    waters = [w for w in ways if w.get("tags", {}).get("waterway") in ("river", "stream", "canal")]

    # Intersections: a node two roads of different names share (a road continuing under its own name is no turn).
    at = {}
    for w in roads:
        for node, point in zip(w.get("nodes", []), w.get("geometry", [])):
            at.setdefault(node, []).append((w, (point["lat"], point["lon"])))
    for node, uses in at.items():
        names = {name_of(w["tags"]) for w, _ in uses}
        if len(uses) >= 2 and len(names) >= 2:
            rank = sorted((ROAD_RANK[w["tags"]["highway"]] for w, _ in uses), reverse=True)
            if rank[0] < 1:     # two minor roads meeting: one of hundreds in any town
                continue
            label = " × ".join(sorted(n for n in names if n)) or "unnamed roads"
            out.append({"kind": "intersection", "name": label, "at": uses[0][1], "weight": min(1.0, 0.5 + 0.1 * (rank[0] + rank[1]))})

    # Bridges: a road segment marked as a bridge, near a river or creek.
    for w in roads:
        if w["tags"].get("bridge") in (None, "no"):
            continue
        geometry = [(p["lat"], p["lon"]) for p in w.get("geometry", [])]
        if not geometry:
            continue
        mid = geometry[len(geometry) // 2]
        over = [name_of(r["tags"]) for r in waters
                if any(metres(mid, (p["lat"], p["lon"])) < 80 for p in r.get("geometry", []))]
        if over:
            label = f"{name_of(w['tags']) or 'road'} over {over[0] or 'water'}"
            out.append({"kind": "bridge", "name": label, "at": mid, "weight": min(1.0, 0.6 + 0.1 * ROAD_RANK[w["tags"]["highway"]])})

    # Confluences: a node two named waterways of different names share.
    at = {}
    for w in waters:
        for node, point in zip(w.get("nodes", []), w.get("geometry", [])):
            at.setdefault(node, []).append((w, (point["lat"], point["lon"])))
    for node, uses in at.items():
        names = {name_of(w["tags"]) for w, _ in uses}
        named = [n for n in names if n]
        if len(named) >= 2:
            rivers = sum(1 for w, _ in uses if w["tags"]["waterway"] == "river")
            out.append({"kind": "confluence", "name": " / ".join(sorted(named)), "at": uses[0][1],
                        "weight": 0.6 + 0.2 * min(rivers, 2)})

    for e in elements:
        tags = e.get("tags", {})
        if e["type"] == "node":
            at_point = (e["lat"], e["lon"])
            if tags.get("waterway") == "dam":
                out.append({"kind": "dam", "name": name_of(tags) or "dam", "at": at_point, "weight": 1.0})
            elif tags.get("railway") == "level_crossing":
                out.append({"kind": "rail_crossing", "name": "rail crossing", "at": at_point, "weight": 1.0})
            elif tags.get("man_made") in ("tower", "mast", "water_tower"):
                height = tags.get("height", "").split()[0] if tags.get("height") else ""
                try:
                    height_m = float(height)
                except ValueError:
                    height_m = KINDS["tower"][2]
                lit = tags.get("lit") == "yes" or tags.get("aeroway:light") or tags.get("man_made") == "mast"
                out.append({"kind": "tower", "name": name_of(tags) or tags.get("man_made"), "at": at_point,
                            "weight": 1.0 if lit else 0.6, "height_m": height_m})
            elif tags.get("natural") in ("peak", "saddle"):
                out.append({"kind": tags["natural"], "name": name_of(tags) or tags["natural"], "at": at_point,
                            "weight": 1.0, "osm": True})
            elif tags.get("place"):
                weight = {"city": 1.0, "town": 1.0, "village": 0.8, "hamlet": 0.5}[tags["place"]]
                out.append({"kind": "town", "name": name_of(tags), "at": at_point, "weight": weight})
        elif e["type"] in ("way", "relation") and (tags.get("natural") == "water" or tags.get("waterway") == "dam"):
            rings = []
            if e["type"] == "way":
                rings = [[(p["lat"], p["lon"]) for p in e.get("geometry", [])]]
            else:
                rings = [[(p["lat"], p["lon"]) for p in m.get("geometry", [])]
                         for m in e.get("members", []) if m.get("role") == "outer"]
            points = [p for ring in rings for p in ring]
            if not points:
                continue
            centre = (sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points))
            if tags.get("waterway") == "dam":
                out.append({"kind": "dam", "name": name_of(tags) or "dam", "at": centre, "weight": 1.0})
                continue
            area = sum(ring_area_m2(r) for r in rings)
            if area < 20000:     # under 2 ha: a farm pond, one of thousands, read from the air as any other
                continue
            weight = min(1.0, 0.5 + 0.1 * math.log10(area / 20000 + 1) * 5)
            out.append({"kind": "lake", "name": name_of(tags) or "lake", "at": centre, "weight": weight,
                        "area_ha": round(area / 10000, 1), "outline": points})
        elif e["type"] == "way" and tags.get("aeroway") == "runway":
            geometry = [(p["lat"], p["lon"]) for p in e.get("geometry", [])]
            if geometry:
                out.append({"kind": "airfield", "name": f"runway {tags.get('ref', '')}".strip(),
                            "at": geometry[len(geometry) // 2], "weight": 1.0})

    power = [[(p["lat"], p["lon"]) for p in w.get("geometry", [])]
             for w in ways if w.get("tags", {}).get("power") == "line"]
    return out, power


def peaks_from_dem(dem, centre, radius_m):
    """Summits with at least 60 m of relief within 1 km: local maxima of the DEM, not named."""
    grid, x0, y0, mpp = dem.window(centre[0], centre[1], radius_m + 1000)
    r_peak = max(2, int(400 / mpp))
    r_relief = int(1000 / mpp)
    h, w = grid.shape
    found = []
    for j in range(r_relief, h - r_relief):
        for i in range(r_relief, w - r_relief):
            v = grid[j, i]
            if v < grid[j - r_peak:j + r_peak + 1, i - r_peak:i + r_peak + 1].max():
                continue
            relief = v - grid[j - r_relief:j + r_relief + 1, i - r_relief:i + r_relief + 1].min()
            if relief < 60:
                continue
            at = dem.latlon(x0 + i + 0.5, y0 + j + 0.5)
            if metres(at, centre) <= radius_m:
                found.append({"kind": "peak", "name": f"summit {round(v / FT):,} ft", "at": at,
                              "weight": min(1.0, relief / 200), "relief_ft": round(relief / FT)})
    return found


# --- scoring --------------------------------------------------------------------------------------------------

def score(candidates, power, dem, checkpoint, inbound_from, altitude_msl_m, radius_m):
    leg_m = metres(inbound_from, checkpoint)
    start = max(0.0, 1 - INBOUND_M / leg_m) if leg_m else 1.0
    observers = []
    k = 0
    while True:
        f = start + k * SAMPLE_M / leg_m if leg_m else 1.0
        if f >= 1:
            break
        observers.append(toward(inbound_from, checkpoint, f))
        k += 1

    for c in candidates:
        base_day, base_nvg, top_m, why = KINDS[c["kind"]]
        top_m = c.get("height_m", top_m)
        ground = dem.height(*c["at"])
        seen = sum(1 for o in observers if sees(dem, o, altitude_msl_m, c["at"], ground + top_m))
        c["seen"] = seen / len(observers) if observers else 0.0
        c["distance_m"] = round(metres(c["at"], checkpoint))
        c["off_leg_m"] = round(cross_track(c["at"], inbound_from, checkpoint))
        near = max(0.0, 1 - c["distance_m"] / radius_m) ** 0.5
        c["why"] = why
        # Confusable: another of its kind within 1.5 km makes either harder to call.
        twins = sum(1 for o in candidates if o is not c and o["kind"] == c["kind"]
                    and metres(o["at"], c["at"]) < 1500)
        unique = 1 / (1 + 0.5 * twins)
        c["twins"] = twins
        c["day"] = round(base_day * c["weight"] * (0.4 + 0.6 * c["seen"]) * near * unique, 3)
        c["nvg"] = round(base_nvg * c["weight"] * (0.4 + 0.6 * c["seen"]) * near * unique, 3)
        c["near_power_line_m"] = round(min((metres(c["at"], p) for line in power for p in line), default=1e9))
    return sorted(candidates, key=lambda c: -(c["day"] + c["nvg"]))


# --- the route ------------------------------------------------------------------------------------------------

def fixture_route():
    cases = json.loads((REPO / "contracts/fixtures/brief/compile.json").read_text())["cases"]
    data = cases[0]["plan"]["routeSets"][0]["data"]
    route = data["routes"][0]
    altitude = route.get("plan", {}).get("altitude", {})
    return route["name"], route["points"], float(altitude.get("value", 2500)), altitude.get("ref", "msl")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--radius", type=float, default=1500, help="search radius round each checkpoint, metres")
    parser.add_argument("--cache", type=Path, default=Path.home() / ".cache" / "ezpz-checkpoint-spike")
    parser.add_argument("--json", type=Path, help="write every candidate here")
    parser.add_argument("--top", type=int, default=5)
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)

    name, points, altitude, ref = fixture_route()
    dem = Dem(args.cache)
    report = {"route": name, "radius_m": args.radius, "checkpoints": []}
    print(f"Route {name}: {len(points)} points, {altitude:.0f} ft {ref.upper()}, radius {args.radius:.0f} m\n")

    for index, point in enumerate(points):
        if point.get("kind") != "amps" or point.get("ptType") not in ("turn", "ip") or index == 0:
            continue
        here = (point["lat"], point["lon"])
        before = points[index - 1]
        timings = {}

        t = time.perf_counter()
        cache_file = args.cache / f"osm_{here[0]:.4f}_{here[1]:.4f}_{int(args.radius)}.json"
        if cache_file.exists():
            raw = cache_file.read_bytes()
            timings["osm_cached"] = True
        else:
            body = urllib.parse.urlencode({"data": overpass_query(here[0], here[1], int(args.radius))}).encode()
            raw = fetch(OVERPASS, data=body)
            cache_file.write_bytes(raw)
            time.sleep(1)
        timings["osm_s"] = round(time.perf_counter() - t, 2)
        elements = json.loads(raw)["elements"]

        t = time.perf_counter()
        found, power = candidates_from_osm(elements)
        found = [c for c in found if metres(c["at"], here) <= args.radius]
        osm_peaks = [c for c in found if c["kind"] == "peak"]
        dem_peaks = [p for p in peaks_from_dem(dem, here, args.radius)
                     if all(metres(p["at"], o["at"]) > 300 for o in osm_peaks)]
        found += dem_peaks
        timings["candidates_s"] = round(time.perf_counter() - t, 2)

        ground_ft = dem.height(*here) / FT
        altitude_msl_m = (altitude if ref == "msl" else ground_ft + altitude) * FT
        t = time.perf_counter()
        ranked = score(found, power, dem, here, (before["lat"], before["lon"]), altitude_msl_m, args.radius)
        timings["score_s"] = round(time.perf_counter() - t, 2)

        kinds = {}
        for c in ranked:
            kinds[c["kind"]] = kinds.get(c["kind"], 0) + 1
        print(f"{point.get('name') or '(unnamed)'} ({point['ptType']}) at {here[0]:.4f}, {here[1]:.4f}: "
              f"ground {ground_ft:,.0f} ft, {len(elements)} OSM elements, {len(ranked)} candidates {kinds}, "
              f"{len(power)} power lines; {timings}")
        for c in ranked[:args.top]:
            extra = ""
            if c.get("area_ha"):
                extra += f", {c['area_ha']} ha"
            if c.get("relief_ft"):
                extra += f", {c['relief_ft']} ft relief"
            if c["near_power_line_m"] < 300:
                extra += f", power line {c['near_power_line_m']} m off"
            print(f"   {c['day']:.2f} day {c['nvg']:.2f} NVG  {c['kind']:<13} {c['name'][:44]:<44} "
                  f"{c['distance_m']:>5} m from it, {c['off_leg_m']:>5} m off the leg, seen {c['seen']:.0%}"
                  f"{', ' + str(c['twins']) + ' alike near' if c['twins'] else ''}{extra}")
        print()
        report["checkpoints"].append({"name": point.get("name"), "type": point["ptType"], "at": here,
                                      "timings": timings, "osm_elements": len(elements), "kinds": kinds,
                                      "candidates": [{k: v for k, v in c.items() if k != "outline"} for c in ranked]})

    print(f"Terrain tiles fetched: {dem.fetched} (held: {len(dem.tiles)})")
    if args.json:
        args.json.write_text(json.dumps(report, indent=1))


if __name__ == "__main__":
    sys.exit(main())
