#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$PWD/build/Spotlight Plus.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$PWD/build/module-cache"
cp Sources/SpotlightPlus.swift build/main.swift
xcrun swiftc build/main.swift Sources/FinderProtocol.swift Sources/FinderAddon.swift -o "$APP/Contents/MacOS/SpotlightPlus" -framework AppKit -framework SwiftUI -framework ApplicationServices -framework FinderSync -module-cache-path "$PWD/build/module-cache" -target "$(uname -m)-apple-macosx14.0" -O
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/SpotlightPlusIcon-v2.icns"
EXTENSION="$APP/Contents/PlugIns/SpotlightFinder.appex"
mkdir -p "$EXTENSION/Contents/MacOS"
xcrun swiftc FinderExtension/FinderSync.swift Sources/FinderProtocol.swift -o "$EXTENSION/Contents/MacOS/SpotlightFinder" -module-name SpotlightFinder -parse-as-library -emit-executable -Xlinker -e -Xlinker _NSExtensionMain -framework AppKit -framework FinderSync -application-extension -module-cache-path "$PWD/build/module-cache" -target "$(uname -m)-apple-macosx14.0" -O
cp FinderExtension/Info.plist "$EXTENSION/Contents/Info.plist"
codesign --force --sign - --entitlements FinderExtension/Entitlements.plist --identifier de.nils.spotlightplus.finder "$EXTENSION"
codesign --force --sign - --identifier de.nils.spotlightplus "$APP"
codesign --verify --deep --strict "$APP"
xcrun swiftc Sources/FinderProtocol.swift Tests/FinderAddonTests.swift -o build/finder-tests -module-cache-path "$PWD/build/module-cache" -target "$(uname -m)-apple-macosx14.0"
build/finder-tests
# Notify file metadata consumers that an existing app bundle has been updated.
touch "$APP"
"$APP/Contents/MacOS/SpotlightPlus" --self-test
printf 'Built: %s\n' "$APP"
