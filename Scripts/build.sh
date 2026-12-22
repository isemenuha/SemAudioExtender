#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="$PWD/.build"
product="$PWD/dist/SemAudioExtender.app"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$build/ModuleCache" "$product/Contents/MacOS" "$product/Contents/Resources"

binaries=()
for arch in arm64 x86_64; do
    target="$arch-apple-macosx14.2"
    output="$build/$arch"
    mkdir -p "$output"
    engine_objects=()
    for source in Sources/Engine/*.c; do
        object="$output/$(basename "${source%.c}").o"
        xcrun clang -std=c17 -O3 -Wall -Wextra -Werror -target "$target" -isysroot "$sdk" \
            -c "$source" -o "$object"
        engine_objects+=("$object")
    done

    xcrun swiftc -O -swift-version 5 -target "$target" -sdk "$sdk" \
        -module-name SemAudioExtender -module-cache-path "$build/ModuleCache" \
        -import-objc-header Sources/Engine/Bridge.h Sources/App/*.swift "${engine_objects[@]}" \
        -framework CoreAudio -framework AudioToolbox -o "$output/SemAudioExtender"
    binaries+=("$output/SemAudioExtender")
done

executable="$product/Contents/MacOS/SemAudioExtender"
xcrun lipo -create "${binaries[@]}" -output "$executable"
xcrun lipo "$executable" -verify_arch arm64
xcrun lipo "$executable" -verify_arch x86_64
cp Sources/App/Info.plist "$product/Contents/Info.plist"
cp Sources/Resources/SemAudioExtender.icns "$product/Contents/Resources/"
for localization in Sources/Resources/*.lproj; do
    directory="$product/Contents/Resources/$(basename "$localization")"
    mkdir -p "$directory"
    cp "$localization"/*.strings "$directory/"
done
/usr/bin/codesign --force --sign - --entitlements Sources/App/SemAudioExtender.entitlements "$product"
/usr/bin/codesign --verify --strict "$product"
# Notify Finder when an in-place rebuild changes bundle resources.
/usr/bin/touch "$product"
printf '%s\n' "$product"
