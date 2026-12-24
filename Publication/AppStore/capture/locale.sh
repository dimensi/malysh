# Shared input and safety checks for dedicated storefront capture scripts.
capture_locale=${MALYSH_CAPTURE_LOCALE:-ru-RU}
capture_usage() {
    echo "Usage: $0 [--locale ru-RU|en-US|kk-KZ] $1" >&2
}
configure_capture_locale() {
    local raw_root="$capture/../raw"
    case "$capture_locale" in
        ru-RU) capture_language=ru; capture_region=RU ;;
        en-US) capture_language=en-US; capture_region=US ;;
        kk-KZ) capture_language=kk-Cyrl; capture_region=KZ ;;
        *) echo "Unsupported capture locale: $capture_locale" >&2; return 2 ;;
    esac
    capture_system_locale="${capture_language%%-*}_$capture_region"
    if [[ "$capture_locale" != ru-RU ]]; then
        raw_root="$raw_root/$capture_locale"
        if [[ -z "${MALYSH_CAPTURE_REF:-}" ]]; then
            echo "Set MALYSH_CAPTURE_REF to a reviewed, localized app revision." >&2
            return 2
        fi
        if [[ -z "${MALYSH_CAPTURE_REVIEWED_REF:-}" ]]; then
            echo "Set MALYSH_CAPTURE_REVIEWED_REF to the exact commit only after copy review." >&2
            return 2
        fi
    fi
    capture_raw_root="$raw_root"
    export MALYSH_CAPTURE_LOCALE="$capture_locale"
}
validate_capture_system_locale() {
    python3 "$capture/system-locale.py" "$udid" "$capture_locale"
}
validate_capture_source() {
    local commit
    commit="$(git -C "$repo" rev-parse --verify "$ref^{commit}")"
    if [[ "$capture_locale" != ru-RU ]]; then
        if [[ "${MALYSH_CAPTURE_REVIEWED_REF:-}" != "$commit" ]]; then
            echo "MALYSH_CAPTURE_REVIEWED_REF must match the exact selected commit: $commit" >&2
            return 2
        fi
        git -C "$repo" show "$commit:Resources/Localizable.xcstrings" | python3 -c '
import json, sys
locale = sys.argv[1]
strings = json.load(sys.stdin)["strings"]
if not any(entry.get("localizations", {}).get(locale, {}).get("stringUnit", {}).get("value")
           for entry in strings.values()):
    sys.exit("Selected capture revision does not contain the requested app locale: " + locale)
' "$capture_language"
    fi
    # Archive and provenance must use the same immutable revision that was checked.
    ref="$commit"
}
validate_capture_output() {
    python3 - "$capture" "$capture_locale" "$output" <<'PY'
import pathlib, sys
capture, locale, output = sys.argv[1:]
raw = pathlib.Path(capture).resolve().parent / "raw"
out = pathlib.Path(output).resolve()
try:
    parts = out.relative_to(raw).parts
except ValueError:
    sys.exit("Capture output must be inside " + str(raw))
if locale == "ru-RU":
    valid = not parts or parts[0] not in {"ru-RU", "en-US", "kk-KZ"}
else:
    valid = bool(parts) and parts[0] == locale
if not valid:
    sys.exit("Capture output does not match locale: " + locale)
PY
}
capture_paths() {
    paths=(Malysh.xcodeproj Malysh.xcworkspace Derived Resources Sources Tests UITests WidgetExtension WatchApp WatchShared WatchWidgets)
    local optional
    for optional in PartnerNotificationExtension Packages Milestones; do
        if git -C "$repo" cat-file -e "${ref}:$optional" 2>/dev/null; then
            paths+=("$optional")
        fi
    done
}
