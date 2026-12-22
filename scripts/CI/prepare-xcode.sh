#!/bin/bash
set -euo pipefail

# Pin this job's tools to the Xcode selected by setup-xcode.
export DEVELOPER_DIR="${XCODE_APP_PATH:?Selected Xcode path is required}/Contents/Developer"
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
printf 'DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR" >> "${GITHUB_ENV:?}"
printf '%s/usr/bin\n' "$DEVELOPER_DIR" >> "${GITHUB_PATH:?}"

xcodebuild -version
xcodebuild -downloadComponent MetalToolchain
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    xcodebuild -downloadPlatform iOS
fi
xcrun metal --version
