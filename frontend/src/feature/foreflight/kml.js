/*
 * KML for ForeFlight, as text (docs/IOS_PLAN.md §3.4). Pure, and held byte for byte to contracts/fixtures/foreflight/ for the native
 * apps, so every number is written as JavaScript's toFixed writes it and every shape is worked out with plain arithmetic.
 *
 * ForeFlight reads Point, LineString, LinearRing, Polygon, MultiGeometry and inline Styles; anything else is ignored. Every ring
 * written is simple (simpleRing.js): ForeFlight hangs on one that crosses or touches itself.
 */

/** Metres in a degree of latitude, and of longitude at the equator: the server's `_circle_coords` figure. */
export const M_PER_DEG = 111320;

/** Text for a KML element, escaped as the server's `_xml_escape` escapes it. */
export const kmlEscape = (text) =>
  String(text ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");

/** KML's aabbggrr from `#rrggbb` and an alpha of 0 to 1 (cut, not rounded, as the server cuts it). Red for a colour it cannot read. */
export const kmlColor = (hex, alpha = 1) => {
  const h = /^#[0-9a-fA-F]{6}$/.test(String(hex ?? "")) ? hex.slice(1).toLowerCase() : "ff0000";
  const a = Math.trunc(Math.max(0, Math.min(1, alpha)) * 255);
  return a.toString(16).padStart(2, "0") + h.slice(4, 6) + h.slice(2, 4) + h.slice(0, 2);
};

/** `lon,lat,0` to six decimals, space-separated. */
export const kmlCoords = (points) => points.map((p) => `${p.lon.toFixed(6)},${p.lat.toFixed(6)},0`).join(" ");

/** One file: a Document with a name and its folders, one to a line. */
export const kmlDocument = (name, folders) =>
  '<?xml version="1.0" encoding="UTF-8"?>\n' +
  '<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2"><Document>' +
  `<name>${kmlEscape(name)}</name>\n` +
  folders.map((folder) => `${folder}\n`).join("") +
  "</Document></kml>\n";

export const kmlFolder = (name, placemarks) => `<Folder><name>${kmlEscape(name)}</name>${placemarks.join("")}</Folder>`;

const lineString = (points) => `<LineString><tessellate>1</tessellate><coordinates>${kmlCoords(points)}</coordinates></LineString>`;

const lineStyle = (color, width, labelled) =>
  `<LineStyle><color>${color}</color><width>${width}</width>${labelled ? "<gx:labelVisibility>1</gx:labelVisibility>" : ""}</LineStyle>`;

const description = (text) => (text ? `<description>${kmlEscape(text)}</description>` : "");

/** A line, or several drawn as one (`lines` a list of point lists), labelled with its name when `labelled`. */
export const kmlLine = (name, lines, { color, width = 2, labelled = false, text = "" }) => {
  const geometry = lines.length === 1 ? lineString(lines[0]) : `<MultiGeometry>${lines.map(lineString).join("")}</MultiGeometry>`;
  return `<Placemark><name>${kmlEscape(name)}</name>${description(text)}<Style>${lineStyle(color, width, labelled)}</Style>${geometry}</Placemark>`;
};

/** A filled polygon from an open ring (its first point is written again at the end). */
export const kmlPolygon = (name, ring, { line, fill, width = 2, text = "" }) =>
  `<Placemark><name>${kmlEscape(name)}</name>${description(text)}<Style>${lineStyle(line, width, false)}` +
  `<PolyStyle><color>${fill}</color></PolyStyle></Style>` +
  `<Polygon><outerBoundaryIs><LinearRing><coordinates>${kmlCoords([...ring, ring[0]])}</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>`;

/** A named point. */
export const kmlPoint = (name, at, { color, scale = 1, text = "" }) =>
  `<Placemark><name>${kmlEscape(name)}</name>${description(text)}<Style><IconStyle><color>${color}</color><scale>${scale}</scale></IconStyle></Style>` +
  `<Point><coordinates>${kmlCoords([at])}</coordinates></Point></Placemark>`;

// Places measured in metres on a flat frame about an origin: plain enough to be worked out the same on every platform.

const cosLat = (lat) => Math.cos((lat * Math.PI) / 180);

/** A place in metres east and north of `origin`. */
export const toLocal = (origin, p) => ({ x: (p.lon - origin.lon) * M_PER_DEG * cosLat(origin.lat), y: (p.lat - origin.lat) * M_PER_DEG });

/** The place `x` metres east and `y` north of `origin`. */
export const fromLocal = (origin, { x, y }) => ({ lat: origin.lat + y / M_PER_DEG, lon: origin.lon + x / (M_PER_DEG * cosLat(origin.lat)) });

/** A ring round a place, `n` + 1 points from north clockwise, the last on the first: the server's `_circle_coords`. */
export const circlePoints = (at, radiusM, n = 72) => {
  const points = [];
  for (let i = 0; i <= n; i += 1) {
    const th = (2 * Math.PI * i) / n;
    const dlat = (radiusM / M_PER_DEG) * Math.cos(th);
    const dlon = (radiusM / (M_PER_DEG * cosLat(at.lat))) * Math.sin(th);
    points.push({ lat: at.lat + dlat, lon: at.lon + dlon });
  }
  return points;
};

/** An arrow from `tail` to `tip`: its shaft and its head of two strokes, as two lines. Null for one with no length. */
export const arrowLines = (tail, tip, { headM = 150, headShare = 0.2, angleDeg = 25 } = {}) => {
  const d = toLocal(tip, tail);
  const length = Math.hypot(d.x, d.y);
  if (!(length > 0)) return null;
  const ux = d.x / length;
  const uy = d.y / length;
  const head = Math.min(headM, Math.max(20, length * headShare));
  const a = (angleDeg * Math.PI) / 180;
  const side = (sign) =>
    fromLocal(tip, {
      x: head * (ux * Math.cos(a) - sign * uy * Math.sin(a)),
      y: head * (sign * ux * Math.sin(a) + uy * Math.cos(a)),
    });
  return [
    [tail, tip],
    [side(1), tip, side(-1)],
  ];
};

/** A line cut into dashes of `dashM` with gaps of `gapM`, measured along it, each a line of its own. */
export const dashedLines = (points, dashM = 80, gapM = 50) => {
  if (points.length < 2) return [];
  const origin = points[0];
  const local = points.map((p) => toLocal(origin, p));
  const dashes = [];
  let current = [];
  let along = 0; // distance into the present dash or gap
  let drawing = true;
  for (let i = 1; i < local.length; i += 1) {
    const a = local[i - 1];
    const b = local[i];
    const leg = Math.hypot(b.x - a.x, b.y - a.y);
    if (!(leg > 0)) continue;
    let at = 0;
    if (drawing && current.length === 0) current.push(a);
    while (at < leg) {
      const left = (drawing ? dashM : gapM) - along;
      if (at + left <= leg) {
        at += left;
        const p = { x: a.x + ((b.x - a.x) * at) / leg, y: a.y + ((b.y - a.y) * at) / leg };
        if (drawing) {
          current.push(p);
          dashes.push(current);
          current = [];
        } else {
          current = [p];
        }
        drawing = !drawing;
        along = 0;
      } else {
        along += leg - at;
        at = leg;
        if (drawing) current.push(b);
      }
    }
  }
  if (drawing && current.length >= 2) dashes.push(current);
  return dashes.map((dash) => dash.map((p) => fromLocal(origin, p)));
};
