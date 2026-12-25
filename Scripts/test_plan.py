#!/usr/bin/env python3
"""Test selections shared by Fast CI, Full Regression and release fallback."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
UNIT_TARGET = "MalyshTests"
UI_TARGET = "MalyshUITests"

# Fast CI keeps the ordinary unit/integration suite and five critical UI paths:
# first launch + diary, timers after restart, a care entry, a Live Activity
# timer control, and the paid-feature boundary. Do not grow this set into a
# second full regression: the manual Full Regression workflow owns every UI test.
FAST_SHARDS = {
    "core": [
        UNIT_TARGET,
        "MalyshUITests/MalyshUITests/testFirstLaunchSavesConfirmedBirthdayAndOffersExistingProfile",
        "MalyshUITests/DiaryExportUITests/testLockedAdvancedExportPresentsDismissibleProPaywall",
    ],
    "timers": [
        "MalyshUITests/MalyshUITests/testBreastAndSleepTimersSurviveRestart",
        "MalyshUITests/MalyshUITests/testDiaperPersistsCanBeEditedAndDeleted",
        "MalyshUITests/LiveActivityUITests/testSleepSystemControlsSaveWhileAppStaysInBackground",
    ],
}

# The historical four-shard Full Regression split, preserved by measured
# runtime. Every UI test method belongs to exactly one shard.
FULL_SHARDS = {
    "app-timers": [
        "MalyshUITests/HealthNavigationUITests",
        "MalyshUITests/MalyshUITests/testBreastAndSleepTimersSurviveRestart",
        "MalyshUITests/MalyshUITests/testDiaperPersistsCanBeEditedAndDeleted",
        "MalyshUITests/MalyshUITests/testRedundantProfileCleanupRequiresConfirmationAndPreservesFamily",
        "MalyshUITests/MalyshUITests/testFirstLaunchCanReturnFromFamilyAndCreateBeforeBirthOffline",
        "MalyshUITests/MalyshUITests/testDiaryResetRequiresConfirmationAndStaysEmptyAfterRelaunch",
        "MalyshUITests/MalyshUITests/testMissingHealthKeyWarningCanBeCancelledWithoutDeletion",
        "MalyshUITests/MalyshUITests/testSnackExcludedFromRemindersKeepsLastFeedWithoutCountdown",
    ],
    "app-rest": [
        UNIT_TARGET,
        "MalyshUITests/MalyshUITests/testFeedingReminderSettingsPersistAndShowNextReminder",
        "MalyshUITests/MalyshUITests/testCareObservationsOptInInspectAndHide",
        "MalyshUITests/MalyshUITests/testFeedingReminderSettingsOfferSystemSettingsWhenDenied",
        "MalyshUITests/MalyshUITests/testFirstLaunchSavesConfirmedBirthdayAndOffersExistingProfile",
        "MalyshUITests/MalyshUITests/testInterfaceResolvesEnglishAndKazakhPreferences",
    ],
    "live-activity": [
        "MalyshUITests/LiveActivityUITests",
        "MalyshUITests/PhotoGalleryUITests",
        "MalyshUITests/MalyshUITests/testCloudModeChangesInSettingsWithoutClosingDiary",
    ],
    "profile-photos": [
        "MalyshUITests/ProfileUITests",
        "MalyshUITests/MilestoneUITests",
        "MalyshUITests/DiaryExportUITests",
        "MalyshUITests/MalyshUITests/testBottleCancelKeepsTodayActionsAvailable",
    ],
}

PLANS = {"fast": FAST_SHARDS, "full": FULL_SHARDS}

FAST_UI_SCENARIOS = {
    "first-launch-diary": "MalyshUITests/MalyshUITests/testFirstLaunchSavesConfirmedBirthdayAndOffersExistingProfile",
    "timers-restart": "MalyshUITests/MalyshUITests/testBreastAndSleepTimersSurviveRestart",
    "care-entry": "MalyshUITests/MalyshUITests/testDiaperPersistsCanBeEditedAndDeleted",
    "live-activity-control": "MalyshUITests/LiveActivityUITests/testSleepSystemControlsSaveWhileAppStaysInBackground",
    "paid-access": "MalyshUITests/DiaryExportUITests/testLockedAdvancedExportPresentsDismissibleProPaywall",
}


class PlanError(ValueError):
    """A test selection is stale, ambiguous or violates the fast budget."""


def ui_test_methods(root: Path = ROOT) -> dict[str, set[str]]:
    """Read UI test classes and methods directly from the XCTest sources."""
    classes: dict[str, set[str]] = {}
    for path in sorted((root / "UITests").glob("*.swift")):
        text = path.read_text(encoding="utf-8")
        names = re.findall(r"^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b", text, re.MULTILINE)
        if not names:
            # Shared UI helpers (for example UITestWaits.swift) are not test classes.
            continue
        methods = re.findall(r"^\s*func\s+(test\w+)\s*\(", text, re.MULTILINE)
        for name in names:
            classes.setdefault(name, set()).update(methods)
    if not classes:
        raise PlanError("No UI test classes found")
    return classes


def expanded_ui_methods(identifiers: list[str], classes: dict[str, set[str]]) -> list[str]:
    """Return the UI test methods selected by xcodebuild -only-testing args."""
    methods: list[str] = []
    for identifier in identifiers:
        if identifier == UNIT_TARGET:
            continue
        prefix = UI_TARGET + "/"
        if not identifier.startswith(prefix):
            raise PlanError(f"Unknown test target in selection: {identifier}")
        parts = identifier[len(prefix):].split("/")
        if len(parts) == 1:
            cls, method = parts[0], None
        elif len(parts) == 2:
            cls, method = parts
        else:
            raise PlanError(f"Unsupported UI selection: {identifier}")
        if cls not in classes:
            raise PlanError(f"Unknown UI test class: {cls}")
        if method is None:
            methods.extend(f"{UI_TARGET}/{cls}/{name}" for name in sorted(classes[cls]))
        elif method not in classes[cls]:
            raise PlanError(f"Unknown UI test method: {identifier}")
        else:
            methods.append(identifier)
    return methods


def validate_plans(root: Path = ROOT) -> None:
    """Fail if a selection is stale, overlaps or stops covering the full suite."""
    classes = ui_test_methods(root)
    all_ui = {f"{UI_TARGET}/{cls}/{name}" for cls, names in classes.items() for name in names}

    for name, shards in PLANS.items():
        if not shards:
            raise PlanError(f"Plan {name} has no shards")
        units = 0
        selected: list[str] = []
        for shard, identifiers in shards.items():
            if not identifiers:
                raise PlanError(f"Plan {name} shard {shard} is empty")
            for identifier in identifiers:
                if identifier == UNIT_TARGET:
                    units += 1
            selected.extend(expanded_ui_methods(identifiers, classes))
        if units != 1:
            raise PlanError(f"Plan {name} must run {UNIT_TARGET} exactly once, got {units}")
        if len(selected) != len(set(selected)):
            duplicates = sorted(set(item for item in selected if selected.count(item) > 1))
            raise PlanError(f"Plan {name} selects UI methods more than once: {', '.join(duplicates)}")
        if name == "full" and set(selected) != all_ui:
            missing = sorted(all_ui - set(selected))
            extra = sorted(set(selected) - all_ui)
            raise PlanError(f"Full plan must cover every UI method once; missing={missing}, extra={extra}")
        if name == "fast":
            if len(selected) != 5:
                raise PlanError(f"Fast CI must select five UI methods, got {len(selected)}")
            if set(selected) != set(FAST_UI_SCENARIOS.values()):
                raise PlanError("Fast CI UI selection does not match the five critical scenarios")
        if len(shards) > 2 and name == "fast":
            raise PlanError("Fast CI must use at most two test shards")


def selection(plan: str, shard: str) -> list[str]:
    try:
        identifiers = PLANS[plan][shard]
    except KeyError:
        raise PlanError(f"Unknown plan or shard: {plan}/{shard}") from None
    return [f"-only-testing:{identifier}" for identifier in identifiers]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validate", action="store_true", help="check every plan against the XCTest sources")
    parser.add_argument("plan", nargs="?")
    parser.add_argument("shard", nargs="?")
    args = parser.parse_args(argv)
    try:
        if args.validate:
            validate_plans()
            print("Test plans are valid: Fast CI has five UI methods in two shards; Full Regression covers all UI methods once.")
            return 0
        if not args.plan or not args.shard:
            parser.error("plan and shard are required unless --validate is used")
        for item in selection(args.plan, args.shard):
            print(item)
    except PlanError as error:
        print(f"Test plan error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
