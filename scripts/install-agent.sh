#!/usr/bin/env bash
# Install LaunchAgent for auto-start at login
# Usage: ./scripts/install-agent.sh [APP_PATH]
#   APP_PATH defaults to ~/Applications/ClaudeSwapMenu.app or /Applications/ClaudeSwapMenu.app
set -euo pipefail

APP_NAME="ClaudeSwapMenu"
BUNDLE_ID="com.cgy.claudeswapmenu"
PLIST_NAME="${BUNDLE_ID}.plist"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="${PLIST_DIR}/${PLIST_NAME}"

APP_PATH="${1:-}"

if [ -z "${APP_PATH}" ]; then
    if [ -d "$HOME/Applications/${APP_NAME}.app" ]; then
        APP_PATH="$HOME/Applications/${APP_NAME}.app"
    elif [ -d "/Applications/${APP_NAME}.app" ]; then
        APP_PATH="/Applications/${APP_NAME}.app"
    else
        echo "[install] ERROR: ${APP_NAME}.app not found in ~/Applications or /Applications" >&2
        echo "[install] Build and copy first: ./scripts/package.sh then cp build/${APP_NAME}.app ~/Applications/" >&2
        exit 1
    fi
fi

# Security check: reject relative traversal in the raw input BEFORE normalization (T099)
if [[ "${APP_PATH}" == *".."* ]]; then
    echo "[install] ERROR: Path contains '..' (security check failed)" >&2
    exit 1
fi

if [ ! -d "${APP_PATH}" ]; then
    echo "[install] ERROR: ${APP_NAME}.app not found at ${APP_PATH}" >&2
    exit 1
fi

APP_PATH="$(cd "${APP_PATH}" && pwd)"

BINARY_PATH="${APP_PATH}/Contents/MacOS/claude-swap-menu"
if [ ! -f "${BINARY_PATH}" ]; then
    echo "[install] ERROR: Binary not found in .app bundle at ${BINARY_PATH}" >&2
    exit 1
fi

mkdir -p "${PLIST_DIR}"

cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${BUNDLE_ID}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BINARY_PATH}</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
</dict>
</plist>
EOF

chmod 644 "${PLIST_PATH}"

if launchctl list "${BUNDLE_ID}" &>/dev/null; then
    echo "[install] Reloading existing agent..."
    launchctl bootout gui/$(id -u)/"${BUNDLE_ID}" 2>/dev/null || true
fi

launchctl bootstrap gui/$(id -u) "${PLIST_PATH}"

echo "[install] LaunchAgent installed: ${PLIST_PATH}"
echo "[install] Binary: ${BINARY_PATH}"
echo "[install] Agent will auto-start at login. Manage in System Settings > General > Login Items."
