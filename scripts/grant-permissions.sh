#!/bin/zsh
# Grants Pill (bundle id local.pill.ask) the Screen Recording permission (for /screen) and the
# Accessibility permission (so you can type into Pill without it taking focus, and /highlight can
# read highlighted text) by writing the system TCC database directly. Only works with SIP disabled. Run: sudo ./grant-permissions.sh
# The grants are tied to the bundle identifier (not the build), so they survive rebuilds.
set -e
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
DB="/Library/Application Support/com.apple.TCC/TCC.db"
TMP=$(mktemp)
echo 'identifier "local.pill.ask"' | csreq -r- -b "$TMP"
REQ=$(xxd -p "$TMP" | tr -d '\n'); rm -f "$TMP"
for SERVICE in kTCCServiceScreenCapture kTCCServiceAccessibility; do
  sqlite3 "$DB" "INSERT OR REPLACE INTO access
    (service, client, client_type, auth_value, auth_reason, auth_version, csreq, flags, indirect_object_identifier)
    VALUES ('$SERVICE', 'local.pill.ask', 0, 2, 4, 1, X'$REQ', 0, 'UNUSED');"
done
killall tccd 2>/dev/null || true
echo "Granted Screen Recording and Accessibility to Pill. Quit Pill (/quit) and open it again."
