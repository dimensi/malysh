#!/usr/bin/env bash
# Static checks and release-tooling tests reused by Fast CI, Full Regression
# and the TestFlight verification job.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

MODE="${1:-all}"
case "$MODE" in
    all|tooling) ;;
    *)
        echo "Usage: $0 [all|tooling]" >&2
        exit 2
        ;;
esac

bash -n Scripts/ci-test.sh Scripts/ci-checks.sh Scripts/ci-lint-tools.sh Scripts/check.sh Scripts/release.sh
python3 Scripts/test_plan.py --validate

if [[ "$MODE" == "all" ]]; then
    swiftformat Sources Tests UITests WidgetExtension PartnerNotificationExtension \
        WatchApp WatchShared WatchWidgets Project.swift --lint
    swiftlint lint --strict
fi

python3 -m unittest discover -s Scripts/tests -v
python3 Scripts/cloudkit_schema.py check-model
ruby Scripts/tests/test_testflight_delivery.rb
ruby Scripts/tests/test_ci_workflows.rb
bundle exec fastlane lanes
