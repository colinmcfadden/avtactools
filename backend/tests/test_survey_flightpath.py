"""How the approach to an LZ is planned (survey/flightpath.py; docs/LZ_SURVEYS.md §16): at the shallowest angle that passes 25 ft over
everything standing in the lane (3° at the least), or at the angle the survey's editor typed; flown until its descent on a smooth line about 50 ft over the treetops (the ground
where nothing stands), never up and down over each rise or tree."""

import math
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from survey import compare, flightpath  # noqa: E402

TAN_8_5 = math.tan(math.radians(8.5))
OVER_M = 50.0 * 0.3048


def lane(angle=8.5, start=1000.0, trees=None, ground=None, cleared=True):
    """A way's lane as survey/obstacles.py keeps it: open ground at ``start`` ft (or ``ground(k)`` in step ``k``), with a tree
    ``trees(k)`` ft tall standing in step ``k`` where that is not None; ``cleared``, the angle 25 ft over what stands, ``angle`` too
    (False: a lane measured before it)."""
    bins = []
    for k in range(100):
        under = ground(k) if ground else start
        tree = trees(k) if trees else None
        bins.append({"groundFt": under, "topFt": under + (tree or 0.0), "tallestFt": tree})
    return {"headingDeg": 360.0, "bearingDeg": 180.0, "start": {"groundFt": start}, "binM": 10.0, "bins": bins, "covered": 100,
            "clearance": {"angleDeg": angle, "obstacle": None}, "missing": None,
            **({"cleared": {"angleDeg": angle, "obstacle": None, "byFt": 25.0}} if cleared else {})}


def measured(approach=None):
    return {"obstacles": {"status": "measured", "approach": approach}}


class ContourTests(unittest.TestCase):
    def test_never_under_its_floor(self):
        positions = [k * 10.0 for k in range(100)]
        rough = [1000.0 + 40.0 * ((k * 7) % 5) + 3.0 * k for k in range(100)]              # a saw over a slope
        line = flightpath.contour(positions, rough)
        self.assertTrue(all(h >= f - 1e-9 for h, f in zip(line, rough)))
        # Smooth where the floor is not: each step of it changes far less than the floor's swings of 120 ft.
        self.assertLess(max(abs(b - a) for a, b in zip(line, line[1:])), 25.0)
        self.assertGreater(max(abs(b - a) for a, b in zip(rough, rough[1:])), 100.0)

    def test_level_ground_is_level(self):
        self.assertEqual(flightpath.contour([k * 10.0 for k in range(20)], [500.0] * 20), [500.0] * 20)

    def test_it_rises_early_before_a_stand_and_eases_down_after_it(self):
        floor = [100.0] * 60
        floor[30] = 200.0
        line = flightpath.contour([k * 10.0 for k in range(60)], floor)
        self.assertEqual(line[30], 200.0)
        self.assertGreater(line[25], 100.0)                                              # 50 m before it, already climbing
        self.assertEqual(line[0], 100.0)                                                 # and level well away from it

    def test_a_gap_in_the_survey_is_not_filled_in(self):
        line = flightpath.contour([0.0, 10.0, 20.0, 30.0], [100.0, None, 100.0, float('nan')])
        self.assertEqual(line, [100.0, None, 100.0, None])
        self.assertEqual(flightpath.contour([0.0, 10.0], [None, None]), [None, None])


class PlanTests(unittest.TestCase):
    def test_at_the_shallowest_angle_that_clears_the_tree_line(self):
        planned = flightpath.plan(lane(8.5))
        self.assertEqual({k: planned[k] for k in ("angleDeg", "minimumDeg", "typed", "raised", "heightFt")},
                         {"angleDeg": 8.5, "minimumDeg": 8.5, "typed": False, "raised": False, "heightFt": 50.0})
        self.assertEqual(planned["descent"], {"fromTargetM": round(OVER_M / TAN_8_5, 1), "groundFt": 1000.0, "heightFt": 1050.0})
        self.assertEqual((planned["tallestFt"], planned["aboveGroundFt"]), (None, 50.0))      # nothing stands: 50 ft over the ground
        self.assertEqual(planned["contourFt"], [1050.0] * 100)
        steep = flightpath.plan(lane(41.0))
        self.assertEqual((steep["angleDeg"], steep["minimumDeg"], steep["raised"]), (41.0, 41.0, False))
        self.assertAlmostEqual(steep["descent"]["fromTargetM"], OVER_M / math.tan(math.radians(41.0)), delta=0.1)

    def test_25_ft_over_what_stands(self):
        # The owner's (2026-12-02): at the LiDAR's shallowest clear angle the path grazed the trees; it is planned 25 ft over them, the
        # LiDAR's own angle beside it, and the thing it passes over.
        tree = {"kind": "vegetation", "heightFt": 106.0, "fromTargetM": 148.0, "riseFt": 106.0}
        measured_lane = lane(12.4)
        measured_lane["cleared"] = {"angleDeg": 15.1, "obstacle": tree, "byFt": 25.0}
        planned = flightpath.plan(measured_lane)
        self.assertEqual({k: planned[k] for k in ("angleDeg", "minimumDeg", "clearedDeg", "clearByFt", "obstacle", "raised")},
                         {"angleDeg": 15.1, "minimumDeg": 12.4, "clearedDeg": 15.1, "clearByFt": 25.0, "obstacle": tree,
                          "raised": False})
        # Never shallower than the LiDAR's own, whatever the lane says.
        measured_lane["cleared"]["angleDeg"] = 10.0
        self.assertEqual(flightpath.plan(measured_lane)["angleDeg"], 12.4)

    def test_25_ft_over_what_stands_in_a_lane_measured_before_it(self):
        # From the lane's steps: what stands highest in each, as near as its step reaches, so never shallower than the returns' own.
        old = lane(8.5, trees=lambda k: 98.4 if k == 20 else None, cleared=False)          # a 98 ft tree 200-210 m out
        planned = flightpath.plan(old)
        expected = math.degrees(math.atan2((98.4 + 25.0) * 0.3048, 200.0))
        self.assertAlmostEqual(planned["angleDeg"], round(expected, 1), delta=0.05)
        self.assertEqual(planned["obstacle"], {"kind": "other", "heightFt": 98.4, "fromTargetM": 200.0, "riseFt": 98.4})
        # The path at that angle passes at least 25 ft over the tree's top wherever it stands in its step.
        for at in (200.0, 205.0, 210.0):
            self.assertGreaterEqual(at * math.tan(math.radians(planned["angleDeg"])) * 3.28084, 98.4 + 25.0 - 0.3)
        # Nothing standing: the LiDAR's own angle (the ground keeps no margin), never under 3°.
        bare = flightpath.plan(lane(1.2, cleared=False))
        self.assertEqual((bare["angleDeg"], bare["clearedDeg"], bare["raised"]), (flightpath.MIN_PLAN_DEG, 1.2, True))

    def test_never_shallower_than_the_least_planned(self):
        for least in (-2.0, 0.0, 1.2, 3.0):                                          # nothing above the touchdown point: 0°
            planned = flightpath.plan(lane(least))
            self.assertEqual((planned["angleDeg"], planned["minimumDeg"], planned["raised"]),
                             (max(least, flightpath.MIN_PLAN_DEG), max(least, 0.0), least < flightpath.MIN_PLAN_DEG), least)

    def test_50_ft_over_the_treetops(self):
        # The owner's (2026-12-01): the descent starts at the tree line, about 50 ft over it.
        canopy = lane(8.5, trees=lambda k: 98.4)                                     # 30 m of trees all the way out
        planned = flightpath.plan(canopy)
        self.assertAlmostEqual(planned["descent"]["fromTargetM"], (30.0 + OVER_M) / TAN_8_5, delta=0.1)
        self.assertEqual((planned["heightFt"], planned["tallestFt"], planned["aboveGroundFt"]), (50.0, 98.4, 148.4))
        self.assertAlmostEqual(flightpath.plan(canopy, 100.0)["descent"]["fromTargetM"], (30.0 + 30.48) / TAN_8_5, delta=0.1)
        # Open ground for the first 150 m, then the trees: the line is up over them from before they start, and the descent is 50 ft
        # over the treetops wherever the path meets it.
        edge = flightpath.plan(lane(8.5, trees=lambda k: 98.4 if k >= 15 else None))
        self.assertAlmostEqual(edge["descent"]["fromTargetM"], (30.0 + OVER_M) / TAN_8_5, delta=0.1)

    def test_over_a_smooth_line_not_up_and_down_over_each_rise(self):
        # The owners' (2026-10-27, 2026-12-01): trees of other heights, and gaps between them, do not take the line up and down: over
        # a stand of 98 and 40 ft trees and gaps it is 50 ft over the tallest all the way.
        mixed = flightpath.plan(lane(8.5, trees=lambda k: (98.4, 40.0, None)[k % 3]))
        self.assertEqual(mixed["contourFt"][10:90], [1148.4] * 80)
        self.assertAlmostEqual(mixed["descent"]["fromTargetM"], (30.0 + OVER_M) / TAN_8_5, delta=0.1)
        # One 98 ft tree 400 m out: the line rises early before it and eases down after it, and the descent is where the path meets it.
        lone = flightpath.plan(lane(8.5, trees=lambda k: 98.4 if k == 40 else None))
        self.assertEqual(lone["contourFt"][40], 1148.4)
        self.assertEqual(lone["contourFt"][0], 1050.0)
        at = lone["descent"]["fromTargetM"]
        self.assertTrue(OVER_M / TAN_8_5 < at < 400.0, at)
        self.assertAlmostEqual(lone["descent"]["heightFt"], 1000.0 + at * TAN_8_5 * 3.28084, delta=0.5)
        # Ground in 10 m waves of 20 ft: the line flown keeps 50 ft over every crest and changes far less than the ground does.
        wavy = flightpath.plan(lane(8.5, ground=lambda k: 1000.0 + 20.0 * (k % 2)))
        ground = [b["groundFt"] for b in lane(ground=lambda k: 1000.0 + 20.0 * (k % 2))["bins"]]
        self.assertTrue(all(h >= g + 50.0 - 0.05 for h, g in zip(wavy["contourFt"], ground)))
        self.assertLess(max(abs(b - a) for a, b in zip(wavy["contourFt"], wavy["contourFt"][1:])), 1.0)
        # The descent's height is the line's, its ground the ground there.
        at = wavy["descent"]["fromTargetM"]
        self.assertAlmostEqual(wavy["descent"]["heightFt"], 1000.0 + at * TAN_8_5 * 3.28084, delta=0.3)
        self.assertTrue(1000.0 <= wavy["descent"]["groundFt"] <= 1020.0)

    def test_at_the_angle_the_editor_typed(self):
        for least, typed in ((8.5, 12.0), (8.5, 35.0), (41.0, 12.0)):
            planned = flightpath.plan(lane(least), typed=typed)
            self.assertEqual((planned["angleDeg"], planned["minimumDeg"], planned["typed"], planned["raised"]),
                             (typed, least, True, False), (least, typed))
            self.assertAlmostEqual(planned["descent"]["fromTargetM"], OVER_M / math.tan(math.radians(typed)), delta=0.1)

    def test_a_lane_from_the_snapshot_is_read_as_loosely_as_it_is_kept(self):
        loose = lane(8.5)
        del loose["binM"]                                                            # 10 m steps
        loose["bins"][3] = None
        planned = flightpath.plan(loose)
        self.assertEqual(planned["descent"]["fromTargetM"], round(OVER_M / TAN_8_5, 1))
        self.assertIsNone(planned["contourFt"][3])

    def test_the_lane_s_own_steps(self):
        # Over 20 m steps the line flown is the same over level ground, and the descent where the path meets it.
        wide = lane(8.5)
        wide["binM"] = 20.0
        self.assertEqual(flightpath.plan(wide)["descent"]["fromTargetM"], round(OVER_M / TAN_8_5, 1))

    def test_a_descent_past_the_lane(self):
        planned = flightpath.plan(lane(0.5), typed=0.5)
        self.assertEqual(planned["descent"], {"fromTargetM": None, "pastM": 1000.0, "groundFt": None})

    def test_no_plan_where_the_lidar_has_no_angle(self):
        earlier = lane()
        del earlier["start"]                                                         # from before version 5, from the LZ's edge
        for found in (None, "lane", earlier, {**lane(), "clearance": None}, {**lane(), "clearance": {"angleDeg": None}},
                      {**lane(), "clearance": {"angleDeg": float("nan")}}, {**lane(), "clearance": {"angleDeg": True}}):
            self.assertIsNone(flightpath.plan(found), found)


class ApproachPlanTests(unittest.TestCase):
    FIELD = {"profileObstacleFt": "140", "profileDistanceM": "200"}

    def test_50_ft_over_the_trees_whatever_the_survey_s_height(self):
        planned = flightpath.approach_plan(self.FIELD, measured(lane(8.5)), {})
        self.assertEqual((planned["heightFt"], planned["angleDeg"]), (50.0, 8.5))
        self.assertIsNone(flightpath.approach_plan(self.FIELD, measured(), {}))                       # no approach measured

    def test_at_the_angle_the_editor_typed_while_that_choice_stands(self):
        snapshot = measured(lane(8.5))
        row = next(r for r in compare.compare(self.FIELD, snapshot, {}) if r["key"] == "approach")
        choice = {"approach": {"choice": "typed", "value": 12.0, "reason": "Cut in 2024", "field": row["field"],
                               "computed": row["computed"]}}
        planned = flightpath.approach_plan(self.FIELD, snapshot, choice)
        self.assertEqual((planned["angleDeg"], planned["typed"]), (12.0, True))
        rows = compare.compare(self.FIELD, snapshot, choice)
        self.assertEqual(flightpath.typed_of(rows), 12.0)
        self.assertEqual(flightpath.approach_plan(self.FIELD, snapshot, {}, rows)["angleDeg"], 12.0)          # the rows given
        # Measured again to another angle, it no longer stands: the LiDAR's again.
        again = measured(lane(9.0))
        self.assertEqual(flightpath.approach_plan(self.FIELD, again, choice)["angleDeg"], 9.0)
        self.assertIsNone(flightpath.typed_of(compare.compare(self.FIELD, again, choice)))
        self.assertIsNone(flightpath.typed_of([]))

    def test_nothing_planned_without_the_lidar(self):
        for snapshot in (None, {}, {"obstacles": None}, {"obstacles": {"status": "unavailable", "approach": lane()}}):
            self.assertIsNone(flightpath.approach_plan(self.FIELD, snapshot, {}))


if __name__ == "__main__":
    unittest.main()
