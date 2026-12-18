"""Fast CI / Full Regression test selections stay complete and compact."""

import importlib.util
import io
from pathlib import Path
import unittest
from contextlib import redirect_stdout

SPEC = importlib.util.spec_from_file_location("test_plan", Path(__file__).resolve().parents[1] / "test_plan.py")
test_plan = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(test_plan)


class TestPlanTests(unittest.TestCase):
    def test_repository_plans_validate(self):
        test_plan.validate_plans()

    def test_fast_plan_keeps_exactly_five_ui_methods_and_all_units(self):
        classes = test_plan.ui_test_methods()
        selections = sum(test_plan.FAST_SHARDS.values(), [])
        ui = test_plan.expanded_ui_methods(selections, classes)
        self.assertEqual(selections.count("MalyshTests"), 1)
        self.assertEqual(len(ui), 5)
        self.assertEqual(set(ui), set(test_plan.FAST_UI_SCENARIOS.values()))
        self.assertEqual(len(test_plan.FAST_SHARDS), 2)

    def test_full_plan_covers_every_ui_method_once_in_four_shards(self):
        classes = test_plan.ui_test_methods()
        all_ui = {f"MalyshUITests/{cls}/{method}" for cls, methods in classes.items() for method in methods}
        selections = sum(test_plan.FULL_SHARDS.values(), [])
        ui = test_plan.expanded_ui_methods(selections, classes)
        self.assertEqual(len(test_plan.FULL_SHARDS), 4)
        self.assertEqual(len(ui), len(set(ui)))
        self.assertEqual(set(ui), all_ui)
        self.assertEqual(selections.count("MalyshTests"), 1)

    def test_fast_ui_selection_is_a_subset_of_full_regression(self):
        classes = test_plan.ui_test_methods()
        fast = set(test_plan.expanded_ui_methods(sum(test_plan.FAST_SHARDS.values(), []), classes))
        full = set(test_plan.expanded_ui_methods(sum(test_plan.FULL_SHARDS.values(), []), classes))
        self.assertTrue(fast <= full)

    def test_selection_emits_only_testing_arguments(self):
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(test_plan.main(["fast", "core"]), 0)
        lines = output.getvalue().splitlines()
        self.assertEqual(lines[0], "-only-testing:MalyshTests")
        self.assertEqual(len(lines), len(test_plan.FAST_SHARDS["core"]))
        self.assertTrue(all(line.startswith("-only-testing:") for line in lines))

    def test_unknown_selection_fails_without_output(self):
        self.assertEqual(test_plan.main(["fast", "missing"]), 2)

    def test_stale_ui_method_is_rejected(self):
        original = test_plan.FAST_SHARDS["core"]
        test_plan.FAST_SHARDS["core"] = original + ["MalyshUITests/MalyshUITests/testDoesNotExist"]
        self.addCleanup(lambda: test_plan.FAST_SHARDS.__setitem__("core", original))
        with self.assertRaises(test_plan.PlanError):
            test_plan.validate_plans()

    def test_plan_cannot_grow_past_five_ui_methods(self):
        original = test_plan.FAST_SHARDS["timers"]
        test_plan.FAST_SHARDS["timers"] = original + [
            "MalyshUITests/ProfileUITests/testMeasurementAddEditAndImmediateDelete",
        ]
        self.addCleanup(lambda: test_plan.FAST_SHARDS.__setitem__("timers", original))
        with self.assertRaisesRegex(test_plan.PlanError, "five UI methods"):
            test_plan.validate_plans()


if __name__ == "__main__":
    unittest.main()
