#!/bin/bash
set -euo pipefail

# Simple script to launch CodexBar (kills existing instance first)
# Usage: ./Scripts/launch.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/product-identity.env"
APP_PATH="$PROJECT_ROOT/$AGENTBAR_APP_BUNDLE_NAME"

echo "==> Killing existing CodexBar instances"
pkill -x "$AGENTBAR_EXECUTABLE_NAME" || pkill -f "$AGENTBAR_APP_BUNDLE_NAME/Contents/MacOS/$AGENTBAR_EXECUTABLE_NAME" || true
sleep 0.5

if [[ ! -d "$APP_PATH" ]]; then
    echo "ERROR: CodexBar.app not found at $APP_PATH"
    echo "Run ./Scripts/package_app.sh first to build the app"
    exit 1
fi

echo "==> Launching CodexBar from $APP_PATH"
open -n "$APP_PATH"

# Wait a moment and check if it's running
sleep 1
if pgrep -x "$AGENTBAR_EXECUTABLE_NAME" > /dev/null; then
    echo "OK: CodexBar is running."
else
    echo "ERROR: App exited immediately. Check crash logs in Console.app (User Reports)."
    exit 1
fi

