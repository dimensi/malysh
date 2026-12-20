#!/usr/bin/env bash
set -euo pipefail

if (( $# < 3 || $# > 6 )); then
  echo "Usage: $0 UDID BUNDLE_ID NEW_OUTPUT_DIR [month|year|both] [MONTH_OFFSET_SECONDS] [YEAR_OFFSET_SECONDS]" >&2
  exit 2
fi

udid=$1
bundle_id=$2
selection=${4:-both}
month_offset=${5:-1.65}
year_offset=${6:-1.65}

case "$selection" in
  month) scenarios=(month) ;;
  year) scenarios=(year) ;;
  both) scenarios=(month year) ;;
  *) echo "Choose month, year or both." >&2; exit 2 ;;
esac

worktree=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
parent=$(cd -- "$(dirname -- "$3")" && pwd -P)
output=$parent/$(basename -- "$3")
case "$output" in
  "$worktree"|"$worktree"/*) echo "Choose an output directory outside the worktree." >&2; exit 2 ;;
esac
command -v ffmpeg >/dev/null
mkdir -- "$output"

recorder=
timer=
cleanup() {
  if [[ -n $timer ]]; then
    kill "$timer" 2>/dev/null || true
    wait "$timer" 2>/dev/null || true
  fi
  if [[ -n $recorder ]]; then
    kill -INT "$recorder" 2>/dev/null || true
    wait "$recorder" || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

record() {
  local scenario=$1 duration=$2 offset=$3 spec time name video frames
  shift 3
  video=$output/$scenario.mp4
  frames=$output/$scenario-frames
  mkdir -- "$frames"

  xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" -demo "$scenario" -time 0
  xcrun simctl io "$udid" recordVideo --codec=h264 "$video" &
  recorder=$!
  sleep 1
  xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" -demo "$scenario"

  sleep "$duration" &
  timer=$!
  wait "$timer"
  timer=
  kill -INT "$recorder"
  wait "$recorder" || true # A recorder stopped by SIGINT may return nonzero.
  recorder=

  for spec in "$@"; do
    time=$(awk -v t="${spec%%:*}" -v offset="$offset" 'BEGIN { printf "%.3f", t + offset }')
    name=${spec#*:}
    ffmpeg -hide_banner -loglevel error -ss "$time" -i "$video" -frames:v 1 "$frames/$name.png"
  done
  ffmpeg -hide_banner -loglevel error -pattern_type glob -i "$frames/*.png" \
    -vf "scale=240:-2,tile=3x$(( ($# + 2) / 3 )):padding=4:margin=4" \
    -frames:v 1 "$output/$scenario-contact.png"
}

for scenario in "${scenarios[@]}"; do
  case "$scenario" in
    month) record month 17 "$month_offset" \
      0.98:01-digit 1.65:02-greeting 2.75:03-greeting-cta \
      6.43:04-experience-25 7.30:05-experience-50 8.82:06-experience-90 \
      10.15:07-preburst 10.48:08-burst 10.83:09-flight \
      13.8:10-summary 14.8:11-summary-settled ;;
    year) record year 43 "$year_offset" \
      4.5:01-opening 19.5:02-middle 23.7:03-build 25.7:04-late \
      30:05-finale 39.55:06-finale-settled ;;
  esac
done
