#!/bin/sh
# Builds build/Nits.app and build/Nits-<version>.dmg. Needs Xcode command line tools (swiftc).
#   ./build-app.sh install   also copies the app to ~/Applications, starts it, and sets it to launch at login
set -e
version=0.2.0
app=build/Nits.app/Contents
mkdir -p $app/MacOS
swiftc -O -parse-as-library app/Nits.swift -o $app/MacOS/Nits
$app/MacOS/Nits selftest
cat > $app/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.nits.app</string>
  <key>CFBundleName</key><string>Nits</string>
  <key>CFBundleExecutable</key><string>Nits</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force -s - build/Nits.app

# Installer: a disk image holding the app and an Applications shortcut to drag it onto.
mkdir -p build/dmg
ditto build/Nits.app build/dmg/Nits.app
ln -sfn /Applications build/dmg/Applications
hdiutil create -quiet -volname Nits -srcfolder build/dmg -ov -format UDZO "build/Nits-$version.dmg"
echo "Built build/Nits-$version.dmg"

if [ "$1" = install ]; then
  dest="$HOME/Applications/Nits.app"  # per-user: /Applications needs admin rights on managed Macs
  ditto build/Nits.app "$dest"
  "$dest/Contents/MacOS/Nits" login on
  open "$dest"
  echo "Installed $dest (launches at login)"
fi
