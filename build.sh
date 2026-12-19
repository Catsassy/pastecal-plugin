#!/bin/zsh
# Build PasteCal เป็น universal binary (Apple Silicon + Intel) แล้วแพ็กเป็น zip
set -euo pipefail
cd "$(dirname "$0")"

PKG="PasteCal.dynamiclakeplugin"
VERSION=$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$PKG"'/plugin.json"))["version"])')
mkdir -p build

for arch in arm64 x86_64; do
  echo "→ compiling $arch"
  xcrun swiftc -O -swift-version 5 \
    -target "${arch}-apple-macos13.0" \
    Sources/main.swift -o "build/PasteCal-$arch" \
    -framework AppKit -framework EventKit
done

lipo -create build/PasteCal-arm64 build/PasteCal-x86_64 -output "$PKG/PasteCal"
chmod +x "$PKG/PasteCal"
codesign --force --sign - "$PKG/PasteCal"

rm -f "build/PasteCal-$VERSION.zip"
ditto -c -k --keepParent "$PKG" "build/PasteCal-$VERSION.zip"

echo "✓ $PKG พร้อมติดตั้ง  (zip: build/PasteCal-$VERSION.zip)"
