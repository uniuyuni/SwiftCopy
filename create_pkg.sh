#!/bin/bash
# Builds SwiftCopy_Installer.pkg. The version comes from the Xcode project.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="SwiftCopy"
BUILD_DIR="./build_pkg_root"
OUTPUT_PKG="SwiftCopy_Installer.pkg"

echo "🚀 Starting Package Creation..."

# 1. Build the App
echo "🛠  Building SwiftCopy for Release..."
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

rm -f "$OUTPUT_PKG" "SwiftCopy_Component.pkg" components.plist
trap 'rm -rf ./build_temp "$BUILD_DIR" SwiftCopy_Component.pkg components.plist' EXIT

xcodebuild -scheme SwiftCopy -configuration Release -derivedDataPath ./build_temp -quiet 2>&1 \
    | { grep -v -e "dyld" -e "ld: warning" || true; }

SOURCE_APP="./build_temp/Build/Products/Release/$APP_NAME.app"
if [ ! -d "$SOURCE_APP" ]; then
    echo "❌ Build failed: $SOURCE_APP not found"
    exit 1
fi

# Copy app to build root
cp -R "$SOURCE_APP" "$BUILD_DIR/"

codesign --verify --deep "$BUILD_DIR/$APP_NAME.app"

# 2. Extract Version
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$BUILD_DIR/$APP_NAME.app/Contents/Info.plist")
echo "   App Version: $VERSION"

# 2b. Generate Component Plist (Disable Relocation)
cat > components.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
    <dict>
        <key>BundleHasStrictIdentifier</key>
        <true/>
        <key>BundleIsRelocatable</key>
        <false/>
        <key>BundleIsVersionChecked</key>
        <true/>
        <key>BundleOverwriteAction</key>
        <string>upgrade</string>
        <key>RootRelativeBundlePath</key>
        <string>SwiftCopy.app</string>
    </dict>
</array>
</plist>
EOF

# 3. Create PKG
echo "📦 Building Component Package..."

# DEBUG: Check structure
echo "🔍 Checking Bundle Structure:"
ls -R "$BUILD_DIR"
echo "🔍 Checking Info.plist Version:"
plutil -p "$BUILD_DIR/$APP_NAME.app/Contents/Info.plist" | grep "CFBundleShortVersionString"

# Intermediate component package
# REMOVED --version "$VERSION" argument to avoid mismatch if Info.plist inside app is different
pkgbuild --root "$BUILD_DIR" \
         --component-plist components.plist \
         --identifier "com.uniuyuni.SwiftCopy" \
         --install-location "/Applications" \
         --scripts ./pkg_scripts \
         "SwiftCopy_Component.pkg"

echo "📦 Building Distribution Package..."

# Synthesize distribution package (Standard macOS Installer)
productbuild --package "SwiftCopy_Component.pkg" \
             "$OUTPUT_PKG"

echo "🎉 Package Created: $OUTPUT_PKG ($VERSION)"
