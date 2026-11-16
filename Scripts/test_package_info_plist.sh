#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/Scripts/product-identity.env"
PACKAGE_SCRIPT="$ROOT/Scripts/package_app.sh"
PLIST_SCRIPT=$(mktemp "${TMPDIR:-/tmp}/codexbar-package-info-plist-script.XXXXXX")
TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/codexbar-package-info-plist.XXXXXX")
trap 'rm -f "$PLIST_SCRIPT"; rm -rf "$TEMP_DIR"' EXIT

python3 - "$PACKAGE_SCRIPT" "$PLIST_SCRIPT" <<'PY'
import sys
from pathlib import Path

script = Path(sys.argv[1]).read_text()
start = script.index('cat > "$APP/Contents/Info.plist" <<PLIST')
end = script.index('\nPLIST\n', start) + len('\nPLIST\n')
Path(sys.argv[2]).write_text(script[start:end])
PY

APP="$TEMP_DIR/$AGENTBAR_APP_BUNDLE_NAME"
mkdir -p "$APP/Contents"
BUNDLE_ID="$AGENTBAR_TEST_BUNDLE_ID"
MARKETING_VERSION=0.0.0
BUILD_NUMBER=0
AUTO_CHECKS=false
BUILD_TIMESTAMP=2026-01-01T00:00:00Z
GIT_COMMIT=test
APP_TEAM_ID=TESTTEAM
source "$PLIST_SCRIPT"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$APP/Contents/Info.plist"
fi
python3 - "$APP/Contents/Info.plist" "$AGENTBAR_COPYRIGHT" <<'PY'
import plistlib
import sys
from pathlib import Path

plist = plistlib.loads(Path(sys.argv[1]).read_bytes())
assert "SUFeedURL" not in plist
assert "SUPublicEDKey" not in plist
assert plist["SUEnableAutomaticChecks"] is False
assert plist["CFBundleName"] == plist["CFBundleDisplayName"] == "Agent Bar"
assert plist["CFBundleExecutable"] == "AgentBar"
assert plist["NSHumanReadableCopyright"] == sys.argv[2]
assert plist.get("LSEnvironment") == {"MallocLargeCache": "0"}
declarations = plist.get("UTExportedTypeDeclarations")
assert declarations == [{
    "UTTypeIdentifier": "com.bensheridanedwards.agentbar.menu-layout-item",
    "UTTypeDescription": "Agent Bar menu bar layout token",
    "UTTypeConformsTo": ["public.data"],
    "UTTypeTagSpecification": {},
}]
PY

echo "Package Info.plist tests passed."
