#!/bin/bash
# Builds MacCast.app
set -euo pipefail
cd "$(dirname "$0")"
../make-key.sh
./make-signing.sh
# Built in a temporary folder, because folders synced by iCloud add file attributes that codesign refuses.
O=$(mktemp -d)
A=$O/MacCast.app/Contents
mkdir -p "$A/MacOS" "$A/Resources"
cp ../tv/assets/key.bin "$A"/Resources/key.bin
cp ../art/MacCast.icns "$A"/Resources/MacCast.icns
cat > "$A"/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.maccast</string>
<key>CFBundleIconFile</key><string>MacCast</string>
<key>CFBundleName</key><string>MacCast</string>
<key>CFBundleExecutable</key><string>MacCast</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>MacCast sends your screen to the TV on your home network.</string>
<key>NSBonjourServices</key><array><string>_maccast._tcp</string></array>
</dict></plist>
P
swiftc $(bash fix-modulemap.sh) -O -swift-version 5 -target arm64-apple-macos14.0 -o "$A"/MacOS/MacCast *.swift
# A fixed local signature lets macOS keep the Screen Recording permission across rebuilds.
K="$PWD/signing/maccast.keychain-db"
security unlock-keychain -p maccast "$K"
codesign -s "$(security find-identity -p codesigning "$K" | awk '/MacCast/{print $2; exit}')" --keychain "$K" -f --identifier local.maccast "$O/MacCast.app"
rsync -a --delete "$O/MacCast.app/" ../MacCast.app/
echo "built MacCast.app"
