#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode=${1:-release}
case "$mode" in
    release)
        : "${DEVELOPER_ID_APPLICATION:?Set a Developer ID Application signing identity}"
        : "${NOTARY_PROFILE:?Set the notarytool keychain profile name}"
        ;;
    preview) ;;
    *) echo "Usage: $0 [preview|release]" >&2; exit 2 ;;
esac

tools=.build/dmg-tools/bin
if [[ ! -x "$tools/dmgbuild" ]]; then
    echo "Install the packaging tools listed in Scripts/dmg/requirements.txt into .build/dmg-tools first." >&2
    exit 1
fi

./Scripts/test.sh
./Scripts/build.sh
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
mountpoint="$work/volume"
cleanup() {
    if [[ -d "$mountpoint/SemAudioExtender.app" ]]; then
        hdiutil detach "$mountpoint" || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT

app="$work/SemAudioExtender.app"
ditto dist/SemAudioExtender.app "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="SemAudioExtender-$version"
if [[ "$mode" == preview ]]; then
    name="$name-preview"
else
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" \
        --entitlements Sources/App/SemAudioExtender.entitlements "$app"
    codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
fi
codesign --verify --deep --strict "$app"

image="$work/$name.dmg"
"$tools/dmgbuild" -s Scripts/dmg/settings.py -D "app=$app" SemAudioExtender "$image"
if [[ "$mode" == release ]]; then
    codesign --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$image"
    xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    codesign --verify --strict "$image"
    spctl --assess --type open --context context:primary-signature "$image"
fi

hdiutil verify "$image"
hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$image"
test "$(readlink "$mountpoint/Applications")" = /Applications
test -s "$mountpoint/.DS_Store"
test -s "$mountpoint/.background.tiff"
test -s "$mountpoint/.VolumeIcon.icns"
codesign --verify --deep --strict "$mountpoint/SemAudioExtender.app"
cmp "$app/Contents/MacOS/SemAudioExtender" "$mountpoint/SemAudioExtender.app/Contents/MacOS/SemAudioExtender"
hdiutil detach "$mountpoint"
mv "$image" "dist/$name.dmg"
shasum -a 256 "dist/$name.dmg"
