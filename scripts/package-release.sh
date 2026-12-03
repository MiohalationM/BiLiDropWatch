#!/bin/zsh
set -eu

cd -- "${0:A:h:h}"

derived_data=${BILIDROPWATCH_RELEASE_DERIVED_DATA:-/tmp/bilidropwatch-release-build}
app=$derived_data/Build/Products/Release/BiLiDropWatch.app

xcodegen generate
xcodebuild -project BiLiDropWatch.xcodeproj -scheme BiLiDropWatch -configuration Release \
    -arch arm64 -derivedDataPath "$derived_data" ENABLE_DEBUG_DYLIB=NO build

# Ad-hoc signature: no personal Apple ID / certificate metadata ends up in the public build.
codesign --force --deep --sign - --timestamp=none "$app"
codesign --verify --strict "$app"

details=$(codesign --display --verbose=2 "$app" 2>&1)
if ! print -- "$details" | grep -q "Signature=adhoc"; then
    print -u2 "Expected an ad-hoc signature."
    exit 1
fi
if print -- "$details" | grep -q "^Authority="; then
    print -u2 "Build carries a personal signing authority; refusing to package."
    exit 1
fi

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
dmg_name="BiLiDropWatch-${version}-arm64.dmg"

rm -rf dist
mkdir -p dist
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT

ditto "$app" "$staging/BiLiDropWatch.app"
ln -s /Applications "$staging/Applications"

hdiutil create -volname "BiLiDropWatch" -srcfolder "$staging" -ov -format UDZO "dist/$dmg_name"
hdiutil verify "dist/$dmg_name"

(cd dist && shasum -a 256 "$dmg_name" > SHA256SUMS.txt)

print "Created dist/$dmg_name"
cat dist/SHA256SUMS.txt
