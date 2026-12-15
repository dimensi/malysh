#!/usr/bin/env bash
set -euo pipefail

# Invoke with the UDID of a dedicated Malysh capture simulator.
capture="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${MALYSH_CAPTURE_REPO:-$(cd "$capture/../../.." && pwd)}"
ref="${MALYSH_CAPTURE_REF:-v1.13.0}"
udid="${1:?Usage: capture-iphone.sh UDID [raw-directory] [XCTest-selection]}"
output="${2:-$capture/../raw}"
selection="${3:-MalyshUITests/StorefrontScenes}"
mkdir -p "$output"

run() {
    if command -v rtk >/dev/null 2>&1; then
        rtk proxy "$@"
    else
        "$@"
    fi
}

device="$(run xcrun simctl list devices -j | python3 -c '
import json,sys
devices = json.load(sys.stdin)["devices"]
print(next((d["name"] for runtime, group in devices.items() if ".iOS-" in runtime
            for d in group if d["udid"] == sys.argv[1]), ""))
' "$udid")"
[[ "$device" == "Malysh – App Store Launch"* ]] || {
    echo "The capture device must be a dedicated simulator named Malysh – App Store Launch." >&2
    exit 1
}

build="${MALYSH_CAPTURE_BUILD_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/malysh-storefront.XXXXXX")}"
mkdir -p "$build/source"
echo "Capture build directory: $build"
paths=(Malysh.xcodeproj Malysh.xcworkspace Derived Resources Sources Tests UITests WidgetExtension WatchApp WatchShared WatchWidgets)
if run git -C "$repo" cat-file -e "${ref}:PartnerNotificationExtension" 2>/dev/null; then
    paths+=(PartnerNotificationExtension)
fi
run git -C "$repo" archive "$ref" "${paths[@]}" \
    | run tar -x -C "$build/source"
python3 - "$capture" "$build/source" <<'PY'
import pathlib, plistlib, sys

capture, build = map(pathlib.Path, sys.argv[1:])
store = build / "Sources/AppStore.swift"
source = store.read_text()
if_needle = 'if arguments.contains("--ui-testing"), !arguments.contains("--test-onboarding") {'
guard_needle = 'guard arguments.contains("--ui-testing"), !arguments.contains("--test-onboarding") else { return }'
fixture = """
                    #if targetEnvironment(simulator)
                        if arguments.contains("--storefront-fixture"), try persistence.babies().isEmpty {
                            try prepareStorefrontFixture()
                        }
                    #endif
"""
if source.count(if_needle) == 1:
    source = source.replace(if_needle, if_needle + fixture)
elif source.count(guard_needle) == 1:
    source = source.replace(guard_needle, guard_needle + fixture)
else:
    raise AssertionError("Could not locate the UI-testing fixture guard in AppStore.swift")
reminder_needle = '        let suite = testing ? "dev.dimensi.malysh.feeding-reminders.ui-testing" :'
assert source.count(reminder_needle) == 1
source = source.replace(reminder_needle, """
        #if DEBUG && targetEnvironment(simulator)
            if testing, arguments.contains("--storefront-reminder-system") {
                let suite = "dev.dimensi.malysh.feeding-reminders.storefront"
                let defaults = UserDefaults(suiteName: suite)!
                if arguments.contains("--reset-data") {
                    defaults.removePersistentDomain(forName: suite)
                }
                return FeedingReminderService(defaults: defaults)
            }
        #endif
""" + reminder_needle)
# Only this separate demonstration scene suppresses the app's automatic reconciliation.
source = source.replace("self.activityCoordinator = activityCoordinator", """
#if DEBUG && targetEnvironment(simulator)
        self.activityCoordinator = ProcessInfo.processInfo.arguments.contains("--storefront-live-states") ? nil : activityCoordinator
#else
        self.activityCoordinator = activityCoordinator
#endif
""")
store.write_text(source + (capture / "Fixture.swift").read_text())
application = build / "Sources/MalyshApp.swift"
application_source = application.read_text().replace("await store.resumeInvitation()", """await store.resumeInvitation()
                    #if DEBUG && targetEnvironment(simulator)
                    await StorefrontActivityScene.install(store: store)
                    #endif""")
application.write_text(application_source + (capture / "LiveActivityScene.swift").read_text())
# Preserve the local widget App Group while removing all CloudKit and APS entitlement paths.
entitlements = build / "Resources/Malysh.entitlements"
existing = plistlib.loads(entitlements.read_bytes())
key = "com.apple.security.application-groups"
entitlements.write_bytes(plistlib.dumps({key: existing[key]}))
# Preserve the actual file written by the native PDF flow for marketing export.
pdf = build / "Sources/DiaryPDFReportView.swift"
pdf_source = pdf.read_text()
pdf_source = pdf_source.replace("try file.protectContents()", """try file.protectContents()
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--storefront-fixture") {
                    let export = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("StorefrontReport.pdf")
                    try? FileManager.default.removeItem(at: export)
                    try FileManager.default.copyItem(at: file.url, to: export)
                }
                #endif""")
pdf.write_text(pdf_source)
tests = build / "UITests/MalyshUITests.swift"
tests.write_text(tests.read_text() + (capture / "Scenes.swift").read_text()
                 + (capture / "features/FeatureScenes.swift").read_text()
                 + (capture / "LiveActivityScenes.swift").read_text())
widget = build / "UITests/WidgetSystemUITests.swift"
widget_source, trailing = widget.read_text().rsplit("}", 1)
widget_scene = (capture / "WidgetScene.swift").read_text()
if "private enum HomeWidget" not in widget_source:
    widget_scene = widget_scene.replace(
        'let sleep = try installWidget(.smallSleep, in: springboard)',
        """let sleep = widgetHost("Сон", in: springboard)
        let existing = widgetControl("widget.sleep.start", label: "Начать сон", in: sleep)
        if !existing.waitForExistence(timeout: 15) {
            installWidget("Сон", in: springboard, within: sleep)
        }""",
    )
widget.write_text(widget_source + widget_scene + "}" + trailing)

PY
python3 "$capture/album.py" "$build/source/Resources/Assets.xcassets"

# Use the real clock so that the status bar agrees with the seeded diary's dates.
run xcrun simctl status_bar "$udid" clear
run xcrun simctl status_bar "$udid" override --operatorName "" --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
run xcrun simctl ui "$udid" appearance light

result="$(mktemp -d "$build/results.XXXXXX")"
extra=()
if [[ "$selection" == "MalyshUITests/StorefrontScenes" ]]; then
    extra=(-skip-testing:MalyshUITests/StorefrontScenes/testToday -skip-testing:MalyshUITests/StorefrontScenes/testDuoScreens -skip-testing:MalyshUITests/StorefrontScenes/testSupportLinksAtAccessibilitySize -skip-testing:MalyshUITests/StorefrontScenes/testPrivatePaywall)
fi
for additional in "${@:4}"; do
    extra+=("-only-testing:$additional")
done
status=0
run xcodebuild -workspace "$build/source/Malysh.xcworkspace" -scheme Malysh -configuration Debug \
    -destination "platform=iOS Simulator,id=$udid" -parallel-testing-enabled NO \
    -derivedDataPath "$build/DerivedData" -resultBundlePath "$result/Capture.xcresult" \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- -only-testing:"$selection" ${extra[@]+"${extra[@]}"} test || status=$?

if [[ -d "$result/Capture.xcresult" ]]; then
    run xcrun xcresulttool export attachments --path "$result/Capture.xcresult" --output-path "$result/attachments"
    if [[ "${MALYSH_CAPTURE_NATIVE_DISPLAY:-}" != "3" ]]; then
        python3 "$capture/finalize-capture.py" "$capture" "$repo" "$ref" "$udid" "$result/attachments" "$output"
    fi
fi
exit "$status"
