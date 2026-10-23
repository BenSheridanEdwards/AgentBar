#!/bin/sh -p
# -p blocks inherited functions and startup hooks before validation; it does not elevate privileges.
set -eu

APP="/Applications/Agent Bar.app"
HELPER="$APP/Contents/Helpers/agentbar"

if [ ! -x "$HELPER" ]; then
  /bin/echo "agentbar helper not found at $HELPER. Please reinstall Agent Bar." >&2
  exit 1
fi

# Clear startup hooks and exported functions before entering the administrator shell.
/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/osascript - "$HELPER" <<'APPLESCRIPT'
on run argv
  set helperPath to item 1 of argv
  set installCommand to "set -eu" & linefeed & ¬
    "/bin/mkdir -p /usr/local/bin /opt/homebrew/bin" & linefeed & ¬
    "/bin/ln -sf " & quoted form of helperPath & " /usr/local/bin/agentbar" & linefeed & ¬
    "/bin/ln -sf " & quoted form of helperPath & " /opt/homebrew/bin/agentbar"

  do shell script installCommand with administrator privileges
end run
APPLESCRIPT

/bin/echo "Agent Bar CLI installed. Try: agentbar usage"
