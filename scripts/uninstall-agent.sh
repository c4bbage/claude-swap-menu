#!/usr/bin/env bash
# Uninstall LaunchAgent
set -euo pipefail

BUNDLE_ID="com.cgy.claudeswapmenu"
PLIST_NAME="${BUNDLE_ID}.plist"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="${PLIST_DIR}/${PLIST_NAME}"

if launchctl list "${BUNDLE_ID}" &>/dev/null 2>&1; then
    launchctl bootout gui/$(id -u)/"${BUNDLE_ID}" 2>/dev/null || true
    echo "[uninstall] Agent unloaded."
else
    echo "[uninstall] Agent was not running."
fi

if [ -f "${PLIST_PATH}" ]; then
    rm "${PLIST_PATH}"
    echo "[uninstall] Plist removed: ${PLIST_PATH}"
else
    echo "[uninstall] Plist not found."
fi
