"""How the approach is planned (docs/LZ_SURVEYS.md §16; the owners, 2026-12-01 and 2026-12-02): at the shallowest angle that passes
``CLEAR_BY_FT`` over everything standing in the lane (the trees, and what is built; the ground where it rises with no margin), never
under ``MIN_PLAN_DEG``, or at the angle the survey's editor typed. At the LiDAR's shallowest clear angle, with no margin, the path
grazed the tree line. Until its descent
the approach is flown about ``OVER_TREES_FT`` over what stands along the lane, the treetops where there are trees and the ground where
there are none, on a smooth line that only loosely follows them, as a crew flies it (``contour``), never up and down over each rise or
tree; its descent begins where the path meets that line (``descent_point``), which is at the tree line round the LZ, about 50 ft over
it, where the trees are what the angle clears.

Worked out from the lane's 10 m steps whenever the page or the editor asks, never kept in the snapshot.
"""

from __future__ import annotations

import math

from survey import compare, obstacles

# An approach is never planned shallower than this, though nothing stands in the way: a lane with nothing in it clears at 0°.
MIN_PLAN_DEG = 3.0
# How high over the treetops (the ground, where nothing stands) the approach is flown until its descent.
OVER_TREES_FT = 50.0
# How far over everything standing in the lane the approach passes (survey/obstacles.py's, kept with the lane it measured).
CLEAR_BY_FT = obstacles.CLEAR_BY_FT
# How loosely the line flown follows the ground: each height is the highest floor within twice this, averaged twice over this.
SMOOTH_M = 75.0


def _finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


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


def cleared(lane):
    """The shallowest angle that passes ``CLEAR_BY_FT`` over everything standing in the lane, and what sets it: {angleDeg, obstacle,
    byFt}. The lane's own (``cleared``, measured from every return), else, for a lane measured before it, worked out from its 10 m
    steps: what stands highest in each, as near the touchdown point as its step reaches (half a step at the least), which can only be
    steeper than the returns' own, never shallower. None where the lane has no clearance."""
    clear = lane.get("clearance") if isinstance(lane, dict) else None
    if not isinstance(clear, dict) or not _finite(clear.get("angleDeg")):
        return None
    own = lane.get("cleared")
    if isinstance(own, dict) and _finite(own.get("angleDeg")):
        return {"angleDeg": float(own["angleDeg"]), "obstacle": own.get("obstacle"), "byFt": own.get("byFt", CLEAR_BY_FT)}
    start = (lane.get("start") or {}).get("groundFt")
    step = lane.get("binM") if _finite(lane.get("binM")) else obstacles.BIN_M
    best, obstacle = max(float(clear["angleDeg"]), 0.0), clear.get("obstacle")
    if _finite(start):
        for k, b in enumerate(lane.get("bins") or []):
            if not isinstance(b, dict) or not _finite(b.get("tallestFt")) or not _finite(b.get("topFt")):
                continue
            near = max(k * step, step / 2.0)
            angle = math.degrees(math.atan2((b["topFt"] - start + CLEAR_BY_FT) / obstacles.FEET_PER_METRE, near))
            if angle > best:
                best = angle
                obstacle = {"kind": "other", "heightFt": b["tallestFt"], "fromTargetM": round(near, 1),
                            "riseFt": round(b["topFt"] - start, 1)}
    return {"angleDeg": math.ceil(best * 10.0 - 1e-9) / 10.0, "obstacle": obstacle, "byFt": CLEAR_BY_FT}   # up: the margin whole


def plan(lane, over_ft=OVER_TREES_FT, typed=None):
    """The approach's plan, from its lane as the snapshot keeps it: {angleDeg, minimumDeg, clearedDeg, clearByFt, obstacle, typed,
    raised, heightFt, tallestFt, aboveGroundFt, contourFt, descent}. ``angleDeg`` is the shallowest angle that passes ``clearByFt``
    over what stands in the lane (``clearedDeg``, ``cleared``; ``obstacle`` what sets it), ``MIN_PLAN_DEG`` where that is less
    (``raised``), or the editor's ``typed`` angle; ``minimumDeg`` is the LiDAR's shallowest clear angle, with no margin; ``contourFt`` the line it is flown along in each of the lane's steps until
    its descent, ``over_ft`` (``heightFt``) over what stands highest in that step (its treetops, else its ground), smoothed
    (``contour``); ``descent`` where a path at the angle meets that line (``descent_point``), with ``heightFt`` the line's height there
    and ``aboveGroundFt`` its height over the ground there; ``tallestFt`` the tallest thing standing in the lane. None where the LiDAR
    has no angle along it (none measured, a lane from before version 5, no returns, no ground at the touchdown point)."""
    if not isinstance(lane, dict) or not isinstance(lane.get("start"), dict):
        return None
    clear = lane.get("clearance")
    if not isinstance(clear, dict) or not _finite(clear.get("angleDeg")):
        return None
    least = max(float(clear["angleDeg"]), 0.0)
    over = cleared(lane)
    if over["angleDeg"] < least:                       # passing over by nothing is never steeper: kept apart, the LiDAR's stands
        over = {"angleDeg": least, "obstacle": clear.get("obstacle"), "byFt": 0.0}
    clears = over["angleDeg"]
    angle = typed if typed is not None else max(clears, MIN_PLAN_DEG)
    bins = [b if isinstance(b, dict) else {} for b in lane.get("bins") or []]
    step = lane.get("binM") if _finite(lane.get("binM")) else obstacles.BIN_M
    tallest = max((b["tallestFt"] for b in bins if _finite(b.get("tallestFt"))), default=None)
    positions = [(k + 0.5) * step for k in range(len(bins))]
    ground = [b.get("groundFt") if _finite(b.get("groundFt")) else None for b in bins]
    stands = [max(g, b["topFt"]) if g is not None and _finite(b.get("topFt")) else g for g, b in zip(ground, bins)]
    line = contour(positions, [s + over_ft if s is not None else None for s in stands])
    line = [round(h, 1) if h is not None else None for h in line]
    # The descent is worked out over the line flown: as if the ground were the line less the height over it.
    descent = obstacles.descent_point(angle, lane["start"].get("groundFt"),
                                      [h - over_ft if h is not None else None for h in line], over_ft, bin_m=step)
    above = None
    if isinstance(descent, dict) and _finite(descent.get("fromTargetM")):
        at = descent["fromTargetM"]
        under = round(_ground_at(positions, ground, at), 1)
        height = round(descent["groundFt"] + over_ft, 1)
        descent = {"fromTargetM": at, "groundFt": under, "heightFt": height}
        above = round(height - under, 1)
    return {"angleDeg": angle, "minimumDeg": least, "clearedDeg": clears, "clearByFt": over["byFt"], "obstacle": over["obstacle"],
            "typed": typed is not None, "raised": typed is None and clears < MIN_PLAN_DEG,
            "heightFt": over_ft, "tallestFt": tallest, "aboveGroundFt": above, "contourFt": line, "descent": descent}


def typed_of(rows):
    """The angle the editor typed over the approach's plan, where that choice stands in ``compare``'s rows; else None."""
    row = next((r for r in rows or [] if r.get("key") == "approach"), None)
    if not row or row.get("printed") != "typed":
        return None
    return compare.typed_angle((row.get("override") or {}).get("value"))


def approach_plan(field, snapshot, overrides, rows=None):
    """The approach's plan for a survey as it stands, or None where there is none: at the angle the editor typed where that choice
    stands (``rows``, ``compare``'s, worked out here where not given)."""
    found = (snapshot or {}).get("obstacles")
    if not isinstance(found, dict) or found.get("status") != "measured":
        return None
    typed = typed_of(compare.compare(field, snapshot, overrides) if rows is None else rows)
    return plan(found.get("approach"), OVER_TREES_FT, typed)
