#!/usr/bin/env bash
set -euo pipefail

# Invoke with the UDID of a dedicated Malysh capture simulator.
capture="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${MALYSH_CAPTURE_REPO:-$(cd "$capture/../../.." && pwd)}"
ref="${MALYSH_CAPTURE_REF:-v1.13.0}"
source "$capture/locale.sh"
if [[ "${1:-}" == --locale ]]; then
    [[ $# -ge 2 ]] || { capture_usage "UDID [raw-directory] [XCTest-selection]"; exit 2; }
    capture_locale="$2"
    shift 2
fi
if [[ $# -eq 0 || "${1:-}" == --* ]]; then capture_usage "UDID [raw-directory] [XCTest-selection]"; exit 2; fi
configure_capture_locale
udid="$1"
output="${2:-$capture_raw_root}"
validate_capture_output
validate_capture_source

selection="${3:-MalyshUITests/StorefrontScenes}"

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
validate_capture_system_locale
mkdir -p "$output"

build="${MALYSH_CAPTURE_BUILD_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/malysh-storefront.XXXXXX")}"
mkdir -p "$build"
source_dir="$(mktemp -d "$build/source.XXXXXX")"
trap 'rm -rf "$source_dir"' EXIT
echo "Capture build directory: $build"
capture_paths
run git -C "$repo" archive "$ref" "${paths[@]}" \
    | run tar -x -C "$source_dir"
python3 - "$capture" "$source_dir" "$capture_language" "$capture_system_locale" <<'PY'
import pathlib, plistlib, re, sys

capture, build = map(pathlib.Path, sys.argv[1:3])
language, system_locale = sys.argv[3:]
locale_code = (capture / "CaptureLocale.swift").read_text().replace(
    "__STOREFRONT_LANGUAGE__", language
).replace("__STOREFRONT_LOCALE__", system_locale)
store = build / "Sources/AppStore.swift"
source = store.read_text()
if_needle = 'if arguments.contains("--ui-testing"), !arguments.contains("--test-onboarding") {'
modern_needle = 'guard !arguments.contains("--test-onboarding") else { return }'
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
elif source.count(modern_needle) == 1:
    source = source.replace(modern_needle, modern_needle + fixture)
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
assert source.count("self.activityCoordinator = activityCoordinator") == 1, "Missing activityCoordinator capture hook"
source = source.replace("self.activityCoordinator = activityCoordinator", """
#if DEBUG && targetEnvironment(simulator)
        self.activityCoordinator = ProcessInfo.processInfo.arguments.contains("--storefront-live-states") ? nil : activityCoordinator
#else
        self.activityCoordinator = activityCoordinator
#endif
""")
fixture_source = (capture / "Fixture.swift").read_text()
if "enum FamilyMemberAcceptance:" in (build / "Sources/Sharing.swift").read_text():
    fixture_source, count = re.subn(r'status: StorefrontLocale\.label\([^\n]*?\), isCurrentUser:',
                                    'acceptance: .accepted, isCurrentUser:', fixture_source)
    assert count == 2
store.write_text(source + locale_code + fixture_source)
# Expose the actual ActivityKit ID only as the timer button's accessibility
# value in this disposable build; this does not alter the captured pixels.
timer_sources = [build / "Sources/Today/ActiveTimerCards.swift", build / "Sources/ContentView.swift"]
modern = '.accessibilityIdentifier(finishIdentifier)'
legacy = '.accessibilityIdentifier("timer.finish.\\(event.id.uuidString)")'
matches = []
for timer_source in timer_sources:
    if not timer_source.exists(): continue
    timer_code = timer_source.read_text()
    if modern in timer_code:
        matches.append((timer_source, timer_code, modern, "finishIdentifier"))
    elif legacy in timer_code:
        matches.append((timer_source, timer_code, legacy, '"timer.finish.\\(event.id.uuidString)"'))
assert len(matches) == 1, "Cannot safely bind capture timer to ActivityKit identity"
timer_source, timer_code, needle, identifier = matches[0]
timer_source.write_text(timer_code.replace(needle, needle + '\n                .accessibilityValue(StorefrontActivityIdentity.forTimer(' + identifier + '))'))
application = build / "Sources/MalyshApp.swift"
application_source = application.read_text()
assert application_source.count("await store.resumeInvitation()") == 1, "Missing resumeInvitation capture hook"
application_source = application_source.replace("await store.resumeInvitation()", """await store.resumeInvitation()
                    #if DEBUG && targetEnvironment(simulator)
                    await StorefrontActivityScene.install(store: store)
                    #endif""", 1)
activity_scene = (capture / "LiveActivityScene.swift").read_text()
activity_attributes = build / "Sources/LiveActivities/FeedingReminderActivityAttributes.swift"
if "let elapsedMinutes: Int?" in activity_attributes.read_text():
    activity_scene = activity_scene.replace("elapsedLabel: reminderElapsed)", "elapsedLabel: reminderElapsed, elapsedMinutes: 180)")
application.write_text(application_source + activity_scene)
# Preserve the local widget App Group while removing all CloudKit and APS entitlement paths.
entitlements = build / "Resources/Malysh.entitlements"
existing = plistlib.loads(entitlements.read_bytes())
key = "com.apple.security.application-groups"
entitlements.write_bytes(plistlib.dumps({key: existing[key]}))
# Preserve the actual file written by the native PDF flow for marketing export.
pdf = build / "Sources/DiaryPDFReportView.swift"
pdf_source = pdf.read_text()
assert pdf_source.count("try file.protectContents()") == 1, "Missing PDF capture hook"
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
tests.write_text(tests.read_text() + locale_code + (capture / "Scenes.swift").read_text()
                 + (capture / "features/FeatureScenes.swift").read_text()
                 + (capture / "LiveActivityScenes.swift").read_text())
widget = build / "UITests/WidgetSystemUITests.swift"
if widget.exists() and language == "ru":
    widget_source, trailing = widget.read_text().rsplit("}", 1)
    widget_scene = (capture / "WidgetScene.swift").read_text()
    widget_scene = widget_scene.replace("StorefrontLocale.launchArguments", '["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]')
    widget_scene = widget_scene.replace(
        'StorefrontLocale.label("Начать сон", "Start sleep", "Ұйқыны бастау")', '"Начать сон"'
    )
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
else:
    tests.write_text(tests.read_text() + (capture / "PreparedWidgetScene.swift").read_text())

PY
python3 "$capture/album.py" "$source_dir/Resources/Assets.xcassets"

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
if [[ "$capture_locale" != ru-RU ]]; then
    extra+=(-testLanguage "${capture_language%%-*}" -testRegion "$capture_region")
fi
status=0
run xcodebuild -workspace "$source_dir/Malysh.xcworkspace" -scheme Malysh -configuration Debug \
    -destination "platform=iOS Simulator,id=$udid" -parallel-testing-enabled NO \
    -derivedDataPath "$build/DerivedData" -resultBundlePath "$result/Capture.xcresult" \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- -only-testing:"$selection" ${extra[@]+"${extra[@]}"} test || status=$?

if [[ "$status" != 0 ]]; then
    echo "Capture tests failed; do not finalize attachments." >&2
    exit "$status"
fi
if [[ -d "$result/Capture.xcresult" ]]; then
    run xcrun xcresulttool export attachments --path "$result/Capture.xcresult" --output-path "$result/attachments"
    if [[ "${MALYSH_CAPTURE_NATIVE_DISPLAY:-}" != "3" ]]; then
        validate_capture_system_locale
        python3 "$capture/finalize-capture.py" "$capture" "$repo" "$ref" "$udid" "$result/attachments" "$output" "$capture_locale"
    fi
fi
exit "$status"
