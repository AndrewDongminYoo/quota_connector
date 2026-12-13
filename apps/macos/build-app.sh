#!/bin/sh
set -eu

root=$(dirname "$0")
swift build --package-path "$root" -c release
bin=$(swift build --package-path "$root" -c release --show-bin-path)
app="$root/.build/QuotaBar.app"
mkdir -p "$app/Contents/MacOS"
ditto "$bin/QuotaBar_QuotaBar.bundle" "$app/Contents/Resources/QuotaBar_QuotaBar.bundle"
install -m 755 "$bin/QuotaBar" "$app/Contents/MacOS/QuotaBar"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>QuotaBar</string>
    <key>CFBundleIdentifier</key><string>local.quota-connector.QuotaBar</string>
    <key>CFBundleName</key><string>QuotaBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
