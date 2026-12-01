"""How the approach to an LZ is planned (survey/flightpath.py; docs/LZ_SURVEYS.md §16): at the LiDAR's shallowest clear angle (3° at
the least), or at the angle the survey's editor typed; flown until its descent on a smooth line at least the survey's own height above
the tallest thing in the lane (100 ft where it gives none) over the ground, never up and down over each rise or tree."""

import math
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from survey import compare, flightpath  # noqa: E402

TAN_8_5 = math.tan(math.radians(8.5))


def lane(angle=8.5, start=1000.0, trees=None, ground=None):
    """A way's lane as survey/obstacles.py keeps it: open ground at ``start`` ft (or ``ground(k)`` in step ``k``), with a tree
    ``trees(k)`` ft tall standing in step ``k`` where that is not None."""
    bins = []
    for k in range(100):
        under = ground(k) if ground else start
        tree = trees(k) if trees else None
        bins.append({"groundFt": under, "topFt": under + (tree or 0.0), "tallestFt": tree})
    return {"headingDeg": 360.0, "bearingDeg": 180.0, "start": {"groundFt": start}, "binM": 10.0, "bins": bins, "covered": 100,
            "clearance": {"angleDeg": angle, "obstacle": None}, "missing": None}


def measured(approach=None):
    return {"obstacles": {"status": "measured", "approach": approach}}


class HeightTests(unittest.TestCase):
    def test_the_survey_s_own_height_or_100_ft(self):
        for typed, height in (("100", 100.0), ("140 ft", 140.0), ("75′", 75.0), ("about 125", 125.0), ("150.5", 150.5),
                              ("140 ft (43 m)", 140.0)):
            self.assertEqual(flightpath.height_of({"profileObstacleFt": typed}), height, typed)
        # Nothing to read, nothing over 0, a number nobody typed, no field: 100 ft.
        for typed in ("", "about", "0", "-140", "−140", "9" * 400, None, 140):
            self.assertEqual(flightpath.height_of({"profileObstacleFt": typed}), 100.0, typed)
        self.assertEqual(flightpath.height_of({}), 100.0)
        self.assertEqual(flightpath.height_of(None), 100.0)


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
                         {"angleDeg": 8.5, "minimumDeg": 8.5, "typed": False, "raised": False, "heightFt": 100.0})
        self.assertEqual(planned["descent"], {"fromTargetM": round(30.48 / TAN_8_5, 1), "groundFt": 1000.0, "heightFt": 1100.0})
        self.assertEqual((planned["tallestFt"], planned["aboveGroundFt"]), (None, 100.0))      # nothing stands: 100 ft over the ground
        self.assertEqual(planned["contourFt"], [1100.0] * 100)
        steep = flightpath.plan(lane(41.0))
        self.assertEqual((steep["angleDeg"], steep["minimumDeg"], steep["raised"]), (41.0, 41.0, False))
        self.assertAlmostEqual(steep["descent"]["fromTargetM"], 30.48 / math.tan(math.radians(41.0)), delta=0.1)

    def test_never_shallower_than_the_least_planned(self):
        for least in (-2.0, 0.0, 1.2, 3.0):                                          # nothing above the touchdown point: 0°
            planned = flightpath.plan(lane(least))
            self.assertEqual((planned["angleDeg"], planned["minimumDeg"], planned["raised"]),
                             (max(least, flightpath.MIN_PLAN_DEG), max(least, 0.0), least < flightpath.MIN_PLAN_DEG), least)

    def test_from_the_survey_s_own_height_above_the_tallest_tree(self):
        canopy = lane(8.5, trees=lambda k: 98.4)                                     # 30 m of trees all the way out
        self.assertAlmostEqual(flightpath.plan(canopy, 140.0)["descent"]["fromTargetM"], (30.0 + 42.672) / TAN_8_5, delta=0.1)
        self.assertAlmostEqual(flightpath.plan(canopy)["descent"]["fromTargetM"], (30.0 + 30.48) / TAN_8_5, delta=0.1)
        planned = flightpath.plan(canopy, 140.0)
        self.assertEqual((planned["heightFt"], planned["tallestFt"], planned["aboveGroundFt"]), (140.0, 98.4, 238.4))

    def test_over_a_smooth_line_not_up_and_down_over_each_rise(self):
        # The owners' (2026-10-27, 2026-12-01): one 98 ft tree 400 m out sets how high the approach is flown all the way in, 198 ft
        # over the ground at least, though nothing stands where it descends; trees of other heights, and gaps, change nothing.
        lone = flightpath.plan(lane(8.5, trees=lambda k: 98.4 if k == 40 else None))
        self.assertAlmostEqual(lone["descent"]["fromTargetM"], 198.4 * 0.3048 / TAN_8_5, delta=0.1)
        mixed = flightpath.plan(lane(8.5, trees=lambda k: (98.4, 40.0, None)[k % 3]))
        self.assertEqual((mixed["descent"], mixed["aboveGroundFt"]), (lone["descent"], 198.4))
        # Ground in 10 m waves of 20 ft: the line flown keeps 198 ft over every crest and changes far less than the ground does.
        wavy = flightpath.plan(lane(8.5, trees=lambda k: 98.4 if k == 40 else None, ground=lambda k: 1000.0 + 20.0 * (k % 2)))
        ground = [b["groundFt"] for b in lane(ground=lambda k: 1000.0 + 20.0 * (k % 2))["bins"]]
        self.assertTrue(all(h >= g + 198.4 - 0.05 for h, g in zip(wavy["contourFt"], ground)))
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
            self.assertAlmostEqual(planned["descent"]["fromTargetM"], 30.48 / math.tan(math.radians(typed)), delta=0.1)

    def test_a_lane_from_the_snapshot_is_read_as_loosely_as_it_is_kept(self):
        loose = lane(8.5)
        del loose["binM"]                                                            # 10 m steps
        loose["bins"][3] = None
        planned = flightpath.plan(loose)
        self.assertEqual(planned["descent"]["fromTargetM"], round(30.48 / TAN_8_5, 1))
        self.assertIsNone(planned["contourFt"][3])

    def test_the_lane_s_own_steps(self):
        # Over 20 m steps the line flown is the same over level ground, and the descent where the path meets it.
        wide = lane(8.5)
        wide["binM"] = 20.0
        self.assertEqual(flightpath.plan(wide)["descent"]["fromTargetM"], round(30.48 / TAN_8_5, 1))

    def test_a_descent_past_the_lane(self):
        planned = flightpath.plan(lane(1.0), typed=1.0)
        self.assertEqual(planned["descent"], {"fromTargetM": None, "pastM": 1000.0, "groundFt": None})

    def test_no_plan_where_the_lidar_has_no_angle(self):
        earlier = lane()
        del earlier["start"]                                                         # from before version 5, from the LZ's edge
        for found in (None, "lane", earlier, {**lane(), "clearance": None}, {**lane(), "clearance": {"angleDeg": None}},
                      {**lane(), "clearance": {"angleDeg": float("nan")}}, {**lane(), "clearance": {"angleDeg": True}}):
            self.assertIsNone(flightpath.plan(found), found)


class ApproachPlanTests(unittest.TestCase):
    FIELD = {"profileObstacleFt": "140", "profileDistanceM": "200"}

    def test_from_the_survey_s_height(self):
        planned = flightpath.approach_plan(self.FIELD, measured(lane(8.5)), {})
        self.assertEqual((planned["heightFt"], planned["angleDeg"]), (140.0, 8.5))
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
