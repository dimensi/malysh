#!/usr/bin/env bash
# Shared simulator build/test runner for Fast CI, Full Regression and the
# release fallback. It always uses a shared build product (never rebuilds per
# shard), the existing simulator selection and the existing targeted XCTest
# retry.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

ARTIFACTS_DIR="${ARTIFACTS_DIR:-Artifacts}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-DerivedData/CI}"

usage() {
    cat >&2 <<'EOF'
Usage:
  Scripts/ci-test.sh build
  Scripts/ci-test.sh prepare-simulator
  Scripts/ci-test.sh run <fast|full> <shard>
  Scripts/ci-test.sh shutdown-simulator
EOF
}

build_test_products() {
    mkdir -p "$ARTIFACTS_DIR"
    echo "Build commit: $(git rev-parse HEAD)"
    echo "Build tree: $(git rev-parse 'HEAD^{tree}')"
    xcodebuild -workspace Malysh.xcworkspace -scheme Malysh \
        -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$DERIVED_DATA_PATH" \
        CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
        ONLY_ACTIVE_ARCH=YES \
        ARCHS=arm64 \
        COMPILER_INDEX_STORE_ENABLE=NO \
        build-for-testing 2>&1 | tee "$ARTIFACTS_DIR/build.log"
    tar -czf "$ARTIFACTS_DIR/build-products.tar.gz" -C "$DERIVED_DATA_PATH" Build/Products
}

prepare_simulator() {
    mkdir -p "$ARTIFACTS_DIR"
    xcodebuild -version
    sysctl -n hw.ncpu hw.memsize
    xcrun simctl list devices available -j > "$ARTIFACTS_DIR/simulators.json"
    local simulator_id
    simulator_id="$(python3 Scripts/simulator-id.py --ci < "$ARTIFACTS_DIR/simulators.json")"
    echo "Simulator: $simulator_id"
    : "${GITHUB_ENV:?GITHUB_ENV must point to the GitHub Actions environment file}"
    printf 'SIMULATOR_ID=%s\n' "$simulator_id" >> "$GITHUB_ENV"
    # Boot while the caller downloads the shared build products.
    xcrun simctl bootstatus "$simulator_id" -b > "$ARTIFACTS_DIR/simulator-boot.log" 2>&1 &
}

shutdown_simulator() {
    if [[ -n "${SIMULATOR_ID:-}" ]]; then
        # Leave no booted simulator for the runner's orphan-process cleanup.
        xcrun simctl shutdown "$SIMULATOR_ID" >/dev/null 2>&1 || true
    fi
}

run_selection() {
    local plan="$1"
    local shard="$2"
    : "${SIMULATOR_ID:?Run ci-test.sh prepare-simulator first}"
    mkdir -p "$ARTIFACTS_DIR" "$DERIVED_DATA_PATH"

    [[ -f "$ARTIFACTS_DIR/build-products.tar.gz" ]] || {
        echo "Missing shared build products: $ARTIFACTS_DIR/build-products.tar.gz" >&2
        exit 1
    }
    tar -xzf "$ARTIFACTS_DIR/build-products.tar.gz" -C "$DERIVED_DATA_PATH"

    if ! xcrun simctl bootstatus "$SIMULATOR_ID" -b >> "$ARTIFACTS_DIR/simulator-boot.log" 2>&1; then
        echo "Simulator boot failed; see $ARTIFACTS_DIR/simulator-boot.log" >&2
        exit 1
    fi
    echo "boots finished $(date -u +%H:%M:%S)"

    local xctestrun
    xctestrun="${XCTESTRUN:-$(find "$DERIVED_DATA_PATH/Build/Products" -maxdepth 1 -name '*.xctestrun' -print -quit)}"
    [[ -n "$xctestrun" ]] || {
        echo "No .xctestrun found in the downloaded build products" >&2
        exit 1
    }
    echo "Shared xctestrun: $xctestrun"

    local selection=()
    local argument
    while IFS= read -r argument; do
        [[ -n "$argument" ]] && selection+=("$argument")
    done < <(python3 Scripts/test_plan.py "$plan" "$shard")
    if [[ ${#selection[@]} -eq 0 ]]; then
        echo "No tests selected for $plan/$shard" >&2
        exit 1
    fi

    local xcode_args=(
        -xctestrun "$xctestrun"
        -destination "platform=iOS Simulator,id=$SIMULATOR_ID"
        -derivedDataPath "$DERIVED_DATA_PATH"
        CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-
        ARCHS=arm64
        -parallel-testing-enabled NO
        -testLanguage ru -testRegion RU
        -test-timeouts-enabled YES
        # Same allowances as the previous release CI. They were not raised for
        # Fast CI; genuine hangs still fail and a failed method gets one
        # targeted retry below.
        -default-test-execution-time-allowance 600
        -maximum-test-execution-time-allowance 900
    )

    trap 'echo "shard finished $(date -u +%H:%M:%S)"' EXIT
    echo "shard started $(date -u +%H:%M:%S)"
    local statuses
    if xcodebuild "${xcode_args[@]}" -resultBundlePath "$ARTIFACTS_DIR/Tests.xcresult" \
        "${selection[@]}" test-without-building 2>&1 | tee "$ARTIFACTS_DIR/tests.log"; then
        return 0
    else
        statuses=("${PIPESTATUS[@]}")
    fi
    [[ "${statuses[0]}" == 65 && "${statuses[1]}" == 0 ]] || return 1

    local failed
    failed="$(python3 Scripts/testflight-test-results.py "$ARTIFACTS_DIR/Tests.xcresult")"
    local retry_ids=()
    local retry_selection=()
    local identifier
    while IFS= read -r identifier; do
        [[ -n "$identifier" ]] || continue
        retry_ids+=("$identifier")
        retry_selection+=("-only-testing:$identifier")
    done <<< "$failed"
    printf 'Retrying failed test: %s\n' "${retry_ids[@]}"
    xcodebuild "${xcode_args[@]}" -resultBundlePath "$ARTIFACTS_DIR/Retry.xcresult" \
        "${retry_selection[@]}" test-without-building 2>&1 | tee "$ARTIFACTS_DIR/retry.log"
    python3 Scripts/testflight-test-results.py "$ARTIFACTS_DIR/Retry.xcresult" --verify "${retry_ids[@]}"
}

case "${1:-}" in
    build)
        [[ $# -eq 1 ]] || { usage; exit 2; }
        build_test_products
        ;;
    prepare-simulator)
        [[ $# -eq 1 ]] || { usage; exit 2; }
        prepare_simulator
        ;;
    shutdown-simulator)
        [[ $# -eq 1 ]] || { usage; exit 2; }
        shutdown_simulator
        ;;
    run)
        [[ $# -eq 3 ]] || { usage; exit 2; }
        run_selection "$2" "$3"
        ;;
    *)
        usage
        exit 2
        ;;
esac
