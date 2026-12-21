#!/usr/bin/env bash
set -euo pipefail

if (( $# < 2 || $# > 3 )); then
  echo "Usage: bash $0 UDID NEW_OUTPUT_DIR [--export-only|week|month|year|both|all]" >&2
  exit 2
fi

udid=$1
bundle_id=dev.dimensi.malysh.milestonedemo
case "${3:-}" in
  ""|--export-only) scenarios=() ;;
  week) scenarios=(week) ;;
  month) scenarios=(month) ;;
  year) scenarios=(year) ;;
  both) scenarios=(month year) ;;
  all) scenarios=(week month year) ;;
  *) echo "Choose --export-only, week, month, year, both or all." >&2; exit 2 ;;
esac

demo=$(cd -- "$(dirname -- "$0")" && pwd -P)
worktree=$(cd -- "$demo/../.." && pwd -P)
parent=$(cd -- "$(dirname -- "$2")" && pwd -P)
output=$parent/$(basename -- "$2")
case "$output" in
  "$worktree"|"$worktree"/*) echo "Choose an output directory outside the worktree." >&2; exit 2 ;;
esac

if [[ -n ${scenarios[0]:-} ]]; then
  command -v ffmpeg >/dev/null
  command -v ffprobe >/dev/null
  command -v python3 >/dev/null
fi

container=$(xcrun simctl get_app_container "$udid" "$bundle_id" data)
documents=$container/Documents
exports=$documents/AudioExport
anchor=$documents/AudioAnchor.txt
mkdir -- "$output"
rm -f -- "$exports/success.txt" "$exports/failure.txt"
xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" -exportAudio

for (( attempt = 0; attempt < 120; attempt++ )); do
  [[ ! -f "$exports/failure.txt" ]] || { cat "$exports/failure.txt" >&2; exit 1; }
  [[ ! -f "$exports/success.txt" ]] || break
  sleep 1
done
[[ -f "$exports/success.txt" ]] || { echo "Timed out waiting for -exportAudio." >&2; exit 1; }

for file in month01-cues.json week01-cues.json month06-cues.json month12-cues.json year-cues.json week.wav month.wav year.wav; do
  cp -- "$exports/$file" "$output/$file"
done

recorder=
timer=
raw=
cleanup() {
  if [[ -n $timer ]]; then
    kill "$timer" 2>/dev/null || true
    wait "$timer" 2>/dev/null || true
  fi
  if [[ -n $recorder ]]; then
    kill -INT "$recorder" 2>/dev/null || true
    wait "$recorder" || true
  fi
  if [[ -n $raw ]]; then
    rm -f -- "$raw"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -n ${scenarios[0]:-} ]]; then
  for scenario in "${scenarios[@]}"; do
    wav=$output/$scenario.wav
    duration=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$wav")
    wait_seconds=$(awk -v duration="$duration" 'BEGIN {print int(duration) + 5}')
    rm -f -- "$anchor"
    raw=$output/.$scenario-capture.mp4
    case "$scenario" in
      week) launch_args=(-demo month -kind week01 -audioCapture) ;;
      month) launch_args=(-demo month -audioCapture) ;;
      year) launch_args=(-demo year -audioCapture) ;;
      *) echo "Unknown scenario: $scenario" >&2; exit 2 ;;
    esac
    xcrun simctl terminate "$udid" "$bundle_id"
    sleep 1 # Let SpringBoard replace the previous demo before recording.
    xcrun simctl io "$udid" recordVideo --codec=h264 --mask=ignored "$raw" &
    recorder=$!
    sleep 1
    xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" "${launch_args[@]}"

    sleep "$wait_seconds" &
    timer=$!
    wait "$timer"
    timer=
    kill -INT "$recorder"
    wait "$recorder" || true # simctl can exit nonzero after finalizing on SIGINT.
    recorder=

    python3 "$demo/audio-mux.py" "$raw" "$wav" "$anchor" "$output/$scenario-audio.mp4"
    rm -- "$raw"
    raw=
  done
fi
