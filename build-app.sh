#!/bin/sh
# Builds Nits.app (menu-bar app with the nits CLI bundled inside) and dist/Nits-<version>.dmg.
set -e
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml)
cargo build --release
app=Nits.app/Contents
mkdir -p $app/MacOS $app/Resources
swiftc -O -parse-as-library app/Nits.swift -o $app/MacOS/Nits
cp target/release/nits $app/Resources/nits  # not MacOS/: "nits" and "Nits" collide on case-insensitive disks
cat > $app/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.nits</string>
  <key>CFBundleName</key><string>Nits</string>
  <key>CFBundleExecutable</key><string>Nits</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --deep -s - Nits.app

# Installer: a disk image holding the app and an Applications shortcut to drag it onto.
mkdir -p dist/dmg
ditto Nits.app dist/dmg/Nits.app
ln -sfn /Applications dist/dmg/Applications
hdiutil create -quiet -volname Nits -srcfolder dist/dmg -ov -format UDZO "dist/Nits-$version.dmg"
echo "Built dist/Nits-$version.dmg"
