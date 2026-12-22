#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target="${TEST_ARCH:-$(uname -m)}-apple-macosx14.2"
mkdir -p .build/ModuleCache
xcrun clang -std=c17 -O2 -Wall -Wextra -Werror -target "$target" \
    Tests/EngineTests.c Sources/Engine/DSP.c Sources/Engine/Calibration.c \
    -framework AudioToolbox -framework CoreAudio -o .build/engine-tests
.build/engine-tests
xcrun swiftc -module-cache-path .build/ModuleCache -target "$target" \
    -import-objc-header Sources/Engine/Bridge.h \
    Sources/App/Profiles.swift Sources/App/HAL.swift Tests/ProfileTests.swift -o .build/profile-tests
.build/profile-tests

probe="$PWD/.build/LocalizationTests.app"
mkdir -p "$probe/Contents/MacOS" "$probe/Contents/Resources"
cp Sources/App/Info.plist "$probe/Contents/Info.plist"
cp -R Sources/Resources/. "$probe/Contents/Resources/"
xcrun swiftc -parse-as-library -module-cache-path .build/ModuleCache -target "$target" \
    Sources/App/AppLanguage.swift Tests/LocalizationTests.swift -o "$probe/Contents/MacOS/SemAudioExtender"
for spec in en:en ru:ru de-DE:de fr-CA:fr es-MX:es zh-CN:zh-Hans zh-TW:zh-Hant hi-IN:hi pt-BR:pt-BR pt-PT:pt-PT ja:en; do
    "$probe/Contents/MacOS/SemAudioExtender" "${spec#*:}" -AppleLanguages "(${spec%:*})"
done
