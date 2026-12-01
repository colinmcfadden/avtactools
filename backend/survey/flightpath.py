"""How the approach is planned (docs/LZ_SURVEYS.md §16; the owner, 2026-12-01): at the LiDAR's shallowest clear angle, the shallowest
that keeps over the tree line with no margin (never under ``MIN_PLAN_DEG``), or at the angle the survey's editor typed. Until its descent
the approach is flown at the survey's own height above the tallest thing standing in the lane (survey/obstacles.py's ``path_height``)
over a smooth line that only loosely follows the ground, as a crew flies it (``contour``), never up and down over each rise or tree; its
descent begins where the path meets that line (``descent_point``): the height its profile gives (the old book's are 75 to 150 ft),
100 ft where it gives none. The exit's angle is neither measured nor shown.

Worked out from the lane's 10 m steps whenever the page or the editor asks, never kept in the snapshot: the survey's height can be
retyped without measuring again.
"""

from __future__ import annotations

import math

from survey import compare, obstacles

# An approach is never planned shallower than this, though nothing stands in the way: a lane with nothing in it clears at 0°.
MIN_PLAN_DEG = 3.0
DEFAULT_HEIGHT_FT = obstacles.AHO_FT
# How loosely the line flown follows the ground: each height is the highest floor within twice this, averaged twice over this.
SMOOTH_M = 75.0


def _finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def height_of(field):
    """The survey's own approach height above the highest obstacle, in feet: the first number in its profile's height as the comparison
    reads it, where that is over 0, else 100 ft."""
    typed = (field or {}).get("profileObstacleFt")
    numbers = compare.numbers_in(typed) if isinstance(typed, str) else []
    return numbers[0] if numbers and numbers[0] > 0 else DEFAULT_HEIGHT_FT


def contour(positions_m, floor, radius_m=SMOOTH_M):
    """A smooth line over ``floor`` (heights at ``positions_m``, None where not known) that never goes under it: the highest floor within
    twice ``radius_m`` of each place, then averaged twice over ``radius_m``. Every value averaged into a place's height is at least that
    place's floor (each was the highest of a stretch that holds it), so the line clears the floor everywhere while rising early before
    a ridge or a stand of trees and easing back down after it, as a crew flies it. None where the floor is not known: a gap in the
    survey is not filled in."""
    known = [(x, f) for x, f in zip(positions_m, floor) if _finite(f)]

    def highest(x):
        reach = [f for at, f in known if abs(at - x) <= 2 * radius_m]
        return max(reach) if reach else None

    def averaged(values):
        out = []
        for x in positions_m:
            reach = [v for at, v in zip(positions_m, values) if v is not None and abs(at - x) <= radius_m]
            out.append(sum(reach) / len(reach) if reach else None)
        return out

    smooth = averaged(averaged([highest(x) for x in positions_m]))
    return [h if _finite(f) else None for h, f in zip(smooth, floor)]


def _ground_at(positions_m, ground, at_m):
    """The ground at ``at_m`` between the steps either side of it, or the nearest step's where it is past them."""
    steps = [(x, g) for x, g in zip(positions_m, ground) if _finite(g)]
    for (x0, g0), (x1, g1) in zip(steps, steps[1:]):
        if x0 <= at_m <= x1:
            return g0 + (g1 - g0) * (at_m - x0) / (x1 - x0) if x1 > x0 else g0
    return min(steps, key=lambda s: abs(s[0] - at_m))[1] if steps else None


def plan(lane, height_ft=DEFAULT_HEIGHT_FT, typed=None):
    """The approach's plan, from its lane as the snapshot keeps it: {angleDeg, minimumDeg, typed, raised, heightFt, tallestFt,
    aboveGroundFt, contourFt, descent}. ``angleDeg`` is the LiDAR's shallowest clear angle (``minimumDeg``), ``MIN_PLAN_DEG`` where that
    is less (``raised``), or the editor's ``typed`` angle; ``aboveGroundFt`` the least height over the ground it is flown at until its
    descent, ``height_ft`` above the tallest thing standing in the lane (``tallestFt``: ``path_height``), and ``contourFt`` the line
    it is flown along in each of the lane's steps (``contour``: over the ground by that much at least, never up and down over each
    rise); ``descent`` where a path at the angle meets it (``descent_point``), with ``heightFt``, the line's height there. None where
    the LiDAR has no angle along it (none measured, a lane from before version 5, no returns, no ground at the touchdown point)."""
    if not isinstance(lane, dict) or not isinstance(lane.get("start"), dict):
        return None
    clear = lane.get("clearance")
    if not isinstance(clear, dict) or not _finite(clear.get("angleDeg")):
        return None
    least = max(float(clear["angleDeg"]), 0.0)
    angle = typed if typed is not None else max(least, MIN_PLAN_DEG)
    bins = [b if isinstance(b, dict) else {} for b in lane.get("bins") or []]
    step = lane.get("binM") if _finite(lane.get("binM")) else obstacles.BIN_M
    tallest, above = obstacles.path_height(bins, height_ft)
    positions = [(k + 0.5) * step for k in range(len(bins))]
    ground = [b.get("groundFt") if _finite(b.get("groundFt")) else None for b in bins]
    line = contour(positions, [g + above if g is not None else None for g in ground])
    line = [round(h, 1) if h is not None else None for h in line]
    # The descent is worked out over the line flown: as if the ground were the line less the height over it.
    descent = obstacles.descent_point(angle, lane["start"].get("groundFt"),
                                      [h - above if h is not None else None for h in line], above, bin_m=step)
    if isinstance(descent, dict) and _finite(descent.get("fromTargetM")):
        at = descent["fromTargetM"]
        descent = {"fromTargetM": at, "groundFt": round(_ground_at(positions, ground, at), 1), "heightFt": round(descent["groundFt"] + above, 1)}
    return {"angleDeg": angle, "minimumDeg": least, "typed": typed is not None, "raised": typed is None and least < MIN_PLAN_DEG,
            "heightFt": height_ft, "tallestFt": tallest, "aboveGroundFt": above, "contourFt": line, "descent": descent}


def typed_of(rows):
    """The angle the editor typed over the approach's plan, where that choice stands in ``compare``'s rows; else None."""
    row = next((r for r in rows or [] if r.get("key") == "approach"), None)
    if not row or row.get("printed") != "typed":
        return None
    return compare.typed_angle((row.get("override") or {}).get("value"))


def approach_plan(field, snapshot, overrides, rows=None):
    """The approach's plan for a survey as it stands, or None where there is none: from the survey's own height, at the angle the editor
    typed where that choice stands (``rows``, ``compare``'s, worked out here where not given)."""
    found = (snapshot or {}).get("obstacles")
    if not isinstance(found, dict) or found.get("status") != "measured":
        return None
    typed = typed_of(compare.compare(field, snapshot, overrides) if rows is None else rows)
    return plan(found.get("approach"), height_of(field), typed)
