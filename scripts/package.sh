#!/usr/bin/env bash
# Build release binary and assemble minimal .app bundle with ad-hoc codesign
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${PROJECT_DIR}/.build/release"
APP_NAME="ClaudeSwapMenu"
APP_DIR="${PROJECT_DIR}/build/${APP_NAME}.app"
CONTENTS="${APP_DIR}/Contents"
BUNDLE_ID="com.cgy.claudeswapmenu"

echo "[package] Building release..."
swift build -c release

echo "[package] Assembling .app bundle..."
rm -rf "${APP_DIR}"
mkdir -p "${CONTENTS}/MacOS"

BINARY="${BUILD_DIR}/claude-swap-menu"
if [ ! -f "${BINARY}" ]; then
    echo "[package] ERROR: Binary not found at ${BINARY}" >&2
    exit 1
fi

cp "${BINARY}" "${CONTENTS}/MacOS/claude-swap-menu"

cat > "${CONTENTS}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>claude-swap-menu</string>
  <key>CFBundleName</key><string>Claude Swap Menu</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>NSAppSleepDisabled</key><true/>
</dict>
</plist>
EOF

echo "[package] Ad-hoc codesign..."
codesign -s - --force --deep "${APP_DIR}"

echo "[package] Done: ${APP_DIR}"
ls -la "${CONTENTS}/MacOS/claude-swap-menu"
