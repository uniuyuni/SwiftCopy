#!/bin/bash
# Builds SwiftCopy.app (with the Finder extension) into the project folder.
# The version comes from MARKETING_VERSION / CURRENT_PROJECT_VERSION in the Xcode project.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="SwiftCopy"
DERIVED="./build_temp"
trap 'rm -rf "$DERIVED"' EXIT

echo "🚀 Building $APP_NAME with xcodebuild..."
rm -rf "$DERIVED"
xcodebuild -scheme SwiftCopy -configuration Release -derivedDataPath "$DERIVED" -quiet 2>&1 \
    | { grep -v -e "dyld" -e "ld: warning" || true; }

SOURCE_APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
if [ ! -d "$SOURCE_APP" ]; then
    echo "❌ Build failed: $SOURCE_APP not found"
    exit 1
fi

rm -rf "./$APP_NAME.app"
cp -R "$SOURCE_APP" "./"
codesign --verify --deep "./$APP_NAME.app"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "./$APP_NAME.app/Contents/Info.plist")
echo "🎉 Done! $APP_NAME.app $VERSION is ready."
