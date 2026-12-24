#!/usr/bin/env bash
set -euo pipefail

capture="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${MALYSH_CAPTURE_REPO:-$(cd "$capture/../../.." && pwd)}"
ref="${MALYSH_CAPTURE_REF:-v1.13.0}"
source "$capture/locale.sh"
if [[ "${1:-}" == --locale ]]; then
    [[ $# -ge 2 ]] || { capture_usage "WATCH-UDID [raw-directory]"; exit 2; }
    capture_locale="$2"
    shift 2
fi
if [[ $# -eq 0 || "${1:-}" == --* ]]; then capture_usage "WATCH-UDID [raw-directory]"; exit 2; fi
configure_capture_locale
udid="$1"
output="${2:-$capture_raw_root/watch}"
validate_capture_output
validate_capture_source

build="${MALYSH_WATCH_CAPTURE_BUILD_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/malysh-watch-storefront.XXXXXX")}"
bundle_id=dev.dimensi.malysh.watchkitapp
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
print(next((d["name"] for k,g in devices.items() if ".watchOS-" in k for d in g if d["udid"] == sys.argv[1]), ""))
' "$udid")"
[[ "$device" == "Malysh – App Store Launch Watch"* ]] || {
    echo "The capture device must be a dedicated Watch simulator named Malysh – App Store Launch Watch." >&2
    exit 1
}

# A prebuilt app cannot be tied to the checked ref.
if [[ -n "${MALYSH_WATCH_CAPTURE_APP:-}" ]]; then
    echo "Prebuilt Watch apps cannot be verified against the selected ref; build it from source." >&2
    exit 2
fi
mkdir -p "$build"
source_dir="$(mktemp -d "$build/source.XXXXXX")"
trap 'rm -rf "$source_dir"' EXIT
capture_paths
run git -C "$repo" archive "$ref" "${paths[@]}" | run tar -x -C "$source_dir"
run xcodebuild -workspace "$source_dir/Malysh.xcworkspace" -scheme MalyshWatch -configuration Debug \
    -destination "platform=watchOS Simulator,id=$udid" -derivedDataPath "$build" \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
app="$build/Build/Products/Debug-watchsimulator/MalyshWatch.app"
run xcrun simctl install "$udid" "$app"
group="$(run xcrun simctl get_app_container "$udid" "$bundle_id" group.dev.dimensi.malysh)"
[[ -d "$group" && "$group" == *"/$udid/data/Containers/Shared/AppGroup/"* ]]

snapshot="$group/WatchDiary.json"
staging="$(mktemp -d "${TMPDIR:-/tmp}/malysh-watch-capture.XXXXXX")"
trap 'rm -rf "$staging" "$source_dir"' EXIT
# These changes affect only the designated simulator's local App Group.
run xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
python3 "$capture/watch-fixture.py" "$snapshot" home --locale "$capture_locale"
run xcrun simctl launch "$udid" "$bundle_id" -AppleLanguages "($capture_language)" -AppleLocale "$capture_system_locale"
sleep 8
run xcrun simctl io "$udid" screenshot "$staging/01-watch-diary.png"

run xcrun simctl terminate "$udid" "$bundle_id"
python3 "$capture/watch-fixture.py" "$snapshot" active --locale "$capture_locale"
run xcrun simctl launch "$udid" "$bundle_id" -AppleLanguages "($capture_language)" -AppleLocale "$capture_system_locale"
sleep 8
run xcrun simctl io "$udid" screenshot "$staging/02-watch-feeding.png"

run xcrun simctl terminate "$udid" "$bundle_id"
python3 "$capture/watch-fixture.py" "$snapshot" sleep --locale "$capture_locale"
run xcrun simctl launch "$udid" "$bundle_id" -AppleLanguages "($capture_language)" -AppleLocale "$capture_system_locale"
sleep 8
run xcrun simctl io "$udid" screenshot "$staging/03-watch-sleep.png"

python3 "$capture/publish-capture.py" --capture "$capture" --repo "$repo" --release "$ref" --locale "$capture_locale" --udid "$udid" \
    --file "$staging/01-watch-diary.png" "$output/01-watch-diary.png" \
    --file "$staging/02-watch-feeding.png" "$output/02-watch-feeding.png" \
    --file "$staging/03-watch-sleep.png" "$output/03-watch-sleep.png"
