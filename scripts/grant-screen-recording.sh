#!/bin/zsh
# Grants Pill (bundle id local.pill.ask) the Screen Recording permission by writing the
# system TCC database directly. Only works with SIP disabled. Run: sudo ./grant-screen-recording.sh
# The grant is tied to the bundle identifier (not the build), so it survives rebuilds.
set -e
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
DB="/Library/Application Support/com.apple.TCC/TCC.db"
TMP=$(mktemp)
echo 'identifier "local.pill.ask"' | csreq -r- -b "$TMP"
REQ=$(xxd -p "$TMP" | tr -d '\n'); rm -f "$TMP"
sqlite3 "$DB" "INSERT OR REPLACE INTO access
  (service, client, client_type, auth_value, auth_reason, auth_version, csreq, flags, indirect_object_identifier)
  VALUES ('kTCCServiceScreenCapture', 'local.pill.ask', 0, 2, 4, 1, X'$REQ', 0, 'UNUSED');"
killall tccd 2>/dev/null || true
echo "Granted Screen Recording to Pill. Quit Pill (/quit) and open it again."
