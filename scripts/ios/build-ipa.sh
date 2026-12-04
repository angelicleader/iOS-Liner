#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned (ad-hoc ldid) arm64 .ipa for TrollStore Lite / Dopamine (iPhone 8, iOS 16.7.16).
# Requires macOS with Xcode, xcodegen, node/pnpm, and ldid (optional; falls back to codesign --sign -).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IOS_DIR="$ROOT_DIR/ios"
RELEASE_DIR="$ROOT_DIR/release"
BUILD_DIR="$IOS_DIR/build"

VERSION="$(node -p "require('$ROOT_DIR/package.json').version")"
APP_PATH="$BUILD_DIR/Build/Products/Release-iphoneos/Liner.app"
IPA_PATH="$RELEASE_DIR/Liner-iOS-${VERSION}-unsigned.ipa"

echo "==> [1/5] Building Liner iOS web bundle (dist-ios)..."
cd "$ROOT_DIR"
pnpm build:ios

echo "==> [2/5] Copying web bundle into ios/Liner/www..."
rm -rf "$IOS_DIR/Liner/www"
mkdir -p "$IOS_DIR/Liner/www"
cp -R "$ROOT_DIR/dist-ios/." "$IOS_DIR/Liner/www/"

echo "==> [3/5] Generating Xcode project via XcodeGen..."
cd "$IOS_DIR"
xcodegen generate --spec "$IOS_DIR/project.yml"

echo "==> [4/5] Compiling arm64 Release Liner.app (NO CODE SIGNING)..."
rm -rf "$BUILD_DIR"
xcodebuild \
  -project "$IOS_DIR/Liner.xcodeproj" \
  -scheme Liner \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath "$BUILD_DIR" \
  IPHONEOS_DEPLOYMENT_TARGET=16.0 \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  DEVELOPMENT_TEAM="" \
  build

if [ ! -d "$APP_PATH" ]; then
  echo "ERROR: Expected built app at $APP_PATH"
  exit 1
fi

echo "==> [5/5] Fake-signing (ldid ad-hoc entitlements) and packaging unsigned .ipa..."
ENTITLEMENTS="$IOS_DIR/Liner/Entitlements/Liner.entitlements"
if command -v ldid >/dev/null 2>&1; then
  ldid -S"$ENTITLEMENTS" "$APP_PATH/Liner"
else
  echo "WARN: ldid not found; applying ad-hoc codesign (-) with entitlements..."
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_PATH/Liner"
fi

rm -rf "$BUILD_DIR/Payload"
mkdir -p "$BUILD_DIR/Payload" "$RELEASE_DIR"
cp -R "$APP_PATH" "$BUILD_DIR/Payload/Liner.app"

# Remove any Xcode code signature / provisioning leftovers
rm -rf "$BUILD_DIR/Payload/Liner.app/embedded.mobileprovision"

cd "$BUILD_DIR"
rm -f "$IPA_PATH"
zip -qry "$IPA_PATH" Payload

echo "==> Done! Unsigned TrollStore Lite IPA created at:"
echo "    $IPA_PATH"
