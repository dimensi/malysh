#!/usr/bin/env bash
# Install the SwiftFormat/SwiftLint versions the repository was formatted and
# linted with. Hosted macOS images ship newer SwiftFormat, whose new default
# rules flag existing untouched sources, so CI pins the verified versions.
set -euo pipefail

TOOLS_DIR="${RUNNER_TEMP:-/tmp}/malysh-lint-tools"
mkdir -p "$TOOLS_DIR"

install_swiftformat() {
    local archive="$TOOLS_DIR/swiftformat.zip"
    curl -fsSL "https://github.com/nicklockwood/SwiftFormat/releases/download/0.64.6/swiftformat.zip" -o "$archive"
    printf '%s  %s\n' "70e6b2057647fb1c54d620ebbb6649274de56534c57f91f67461a129ebaaba3e" "$archive" | shasum -a 256 -c -
    unzip -q -o "$archive" swiftformat -d "$TOOLS_DIR"
    chmod +x "$TOOLS_DIR/swiftformat"
    "$TOOLS_DIR/swiftformat" --version
}

install_swiftlint() {
    local archive="$TOOLS_DIR/swiftlint.zip"
    curl -fsSL "https://github.com/realm/SwiftLint/releases/download/0.65.1/portable_swiftlint.zip" -o "$archive"
    printf '%s  %s\n' "c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0" "$archive" | shasum -a 256 -c -
    unzip -q -o "$archive" swiftlint -d "$TOOLS_DIR"
    chmod +x "$TOOLS_DIR/swiftlint"
    "$TOOLS_DIR/swiftlint" version
}

install_swiftformat
install_swiftlint

: "${GITHUB_PATH:?GITHUB_PATH must point to the GitHub Actions path file}"
printf '%s\n' "$TOOLS_DIR" >> "$GITHUB_PATH"
