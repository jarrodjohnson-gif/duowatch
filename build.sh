#!/bin/zsh
# Build DuoWatch.app (universal: Apple Silicon + Intel) and zip it to send.
set -e
cd "${0:A:h}"
APP=build/DuoWatch.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -target $arch-apple-macos13 DuoWatch.swift -o build/DuoWatch-$arch
done
lipo -create build/DuoWatch-arm64 build/DuoWatch-x86_64 -output "$APP/Contents/MacOS/DuoWatch"
rm build/DuoWatch-arm64 build/DuoWatch-x86_64

cp DuoWatch.icns "$APP/Contents/Resources/"
cp catalog.json "$APP/Contents/Resources/catalog.json"   # starter catalog
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.duowatch</string>
  <key>CFBundleName</key><string>DuoWatch</string>
  <key>CFBundleDisplayName</key><string>DuoWatch</string>
  <key>CFBundleExecutable</key><string>DuoWatch</string>
  <key>CFBundleIconFile</key><string>DuoWatch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --deep --sign - "$APP"

mkdir -p build/DuoWatch
mv "$APP" build/DuoWatch/
cp "READ ME FIRST.txt" build/DuoWatch/
ditto -c -k --keepParent build/DuoWatch build/DuoWatch.zip
ls -la build/DuoWatch.zip
