#!/bin/sh
# Build a universal Notionist.app and copy it to App/ for distribution.
set -eu

root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
derived="$root/build/DerivedData"
product="$derived/Build/Products/Release/Notionist.app"
appex="$product/Contents/PlugIns/NotionistWidgetExtension.appex"
dest="$root/App/Notionist.app"

cd "$root"

xcodebuild \
  -project NotionistWidget.xcodeproj \
  -scheme NotionistWidgetApp \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived" \
  ARCHS='arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  build

/usr/bin/xattr -cr "$product"

if [ -d "$appex" ]; then
  /usr/bin/codesign --force --sign - --entitlements "$root/WidgetExtension/NotionistWidget.entitlements" "$appex"
fi
/usr/bin/codesign --force --sign - "$product"

rm -rf "$dest"
/usr/bin/ditto --noextattr --norsrc "$product" "$dest"
/usr/bin/xattr -cr "$dest"

echo "Release app copied to App/Notionist.app"
