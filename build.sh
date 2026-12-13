#!/bin/zsh
# Builds a universal (Apple silicon + Intel) Pill.app next to this script.
# Needs only the Xcode Command Line Tools. Usage: ./build.sh
set -e
cd "$(dirname "$0")"
swift build -c release --triple arm64-apple-macosx15.0
swift build -c release --triple x86_64-apple-macosx15.0
APP=Pill.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
lipo -create .build/arm64-apple-macosx/release/Pill .build/x86_64-apple-macosx/release/Pill \
     -output "$APP/Contents/MacOS/Pill"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
