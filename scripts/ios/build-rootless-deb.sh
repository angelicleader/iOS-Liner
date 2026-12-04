#!/usr/bin/env bash
set -euo pipefail

# Packages a built arm64 Liner.app into a Dopamine Rootless .deb (/var/jb/Applications/Liner.app).
# Run scripts/ios/build-ipa.sh first (or pass custom APP_PATH as $1).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IOS_DIR="$ROOT_DIR/ios"
RELEASE_DIR="$ROOT_DIR/release"
BUILD_DIR="$IOS_DIR/build"

VERSION="$(node -p "require('$ROOT_DIR/package.json').version")"
APP_PATH="${1:-$BUILD_DIR/Build/Products/Release-iphoneos/Liner.app}"
STAGE_DIR="$BUILD_DIR/deb-rootless"
DEB_PATH="$RELEASE_DIR/com.hkamori.liner_${VERSION}_iphoneos-arm64.deb"

if [ ! -d "$APP_PATH" ]; then
  echo "ERROR: Built Liner.app not found at $APP_PATH"
  echo "Run scripts/ios/build-ipa.sh first."
  exit 1
fi

echo "==> Staging Dopamine Rootless package (/var/jb/Applications/Liner.app)..."
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/DEBIAN"
mkdir -p "$STAGE_DIR/var/jb/Applications"
cp -R "$APP_PATH" "$STAGE_DIR/var/jb/Applications/Liner.app"
rm -rf "$STAGE_DIR/var/jb/Applications/Liner.app/embedded.mobileprovision"

ENTITLEMENTS="$IOS_DIR/Liner/Entitlements/Liner-rootless.entitlements"
if command -v ldid >/dev/null 2>&1; then
  ldid -S"$ENTITLEMENTS" "$STAGE_DIR/var/jb/Applications/Liner.app/Liner"
elif command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$STAGE_DIR/var/jb/Applications/Liner.app/Liner"
fi

cat > "$STAGE_DIR/DEBIAN/control" <<EOF
Package: com.hkamori.liner
Name: Liner
Version: ${VERSION}
Architecture: iphoneos-arm64
Description: Liner Music Player for iOS (Dopamine Rootless / iOS 16+) — syllable-synced lyrics, dynamic Kawarp visuals, official Liner backend.
Maintainer: Liner iOS Fork
Author: hkamori / iOS Fork
Section: Applications
Depends: firmware (>= 16.0), uikittools (>= 2.1.2)
EOF

cat > "$STAGE_DIR/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ -x /var/jb/usr/bin/uicache ]; then
  /var/jb/usr/bin/uicache -p /var/jb/Applications/Liner.app || true
elif [ -x /usr/bin/uicache ]; then
  /usr/bin/uicache -p /var/jb/Applications/Liner.app || true
fi
exit 0
EOF

cat > "$STAGE_DIR/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if [ -x /var/jb/usr/bin/uicache ]; then
  /var/jb/usr/bin/uicache -u /var/jb/Applications/Liner.app || true
elif [ -x /usr/bin/uicache ]; then
  /usr/bin/uicache -u /var/jb/Applications/Liner.app || true
fi
exit 0
EOF

chmod 0755 "$STAGE_DIR/DEBIAN/postinst" "$STAGE_DIR/DEBIAN/postrm"
chmod 0755 "$STAGE_DIR/var/jb/Applications/Liner.app/Liner"

mkdir -p "$RELEASE_DIR"
rm -f "$DEB_PATH"

if command -v dpkg-deb >/dev/null 2>&1; then
  dpkg-deb -Zgzip --root-owner-group -b "$STAGE_DIR" "$DEB_PATH"
else
  echo "ERROR: dpkg-deb not found. Install dpkg (e.g. brew install dpkg)."
  exit 1
fi

echo "==> Done! Dopamine Rootless DEB created at:"
echo "    $DEB_PATH"
