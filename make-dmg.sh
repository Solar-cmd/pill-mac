#!/bin/zsh
# Builds Pill.app and packages it as Pill-<version>.dmg with a drag-to-Applications layout.
set -e
cd "$(dirname "$0")"
./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
STAGE=$(mktemp -d)
cp -R Pill.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "Pill-$VERSION.dmg"
hdiutil create -volname "Pill" -srcfolder "$STAGE" -ov -format UDZO "Pill-$VERSION.dmg" >/dev/null
rm -rf "$STAGE"
echo "Made $(pwd)/Pill-$VERSION.dmg"
