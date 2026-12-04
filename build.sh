#!/usr/bin/env bash
# Build Wholescreen and put it together as an app: build/Wholescreen.app.
#
#   ./build.sh               build it for this Mac
#   ./build.sh test          run the tests first
#   ./build.sh universal     for Apple silicon and Intel both (what a release is)
#
# Who signs it: the certificate WHOLESCREEN_SIGN_IDENTITY names, or else "Wholescreen
# Local Signing" if your keychain has it (`./install.sh certificate` makes it), or else
# nobody in particular (ad hoc).
#
# macOS ties what an app has been allowed (Accessibility, Screen Recording) to who signed
# it. With a certificate every build is the same app to it; an ad hoc signature is
# different for every build, and each new build has to be allowed again.
#
# A "Developer ID Application" certificate is what a release is signed with: that signature
# gets the hardened runtime and a timestamp, which notarizing needs (see
# .github/workflows/release.yml).

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

TEST=0 ARCHS=()
for word in "$@"; do
    case "$word" in
        test) TEST=1 ;;
        universal) ARCHS=(--arch arm64 --arch x86_64) ;;
        *) echo "usage: ./build.sh [test] [universal]" >&2; exit 2 ;;
    esac
done

if (( TEST )); then swift test; fi

VERSION="$(sed -n 's/^let appVersion = "\(.*\)"$/\1/p' Sources/wholescreen/Version.swift)"
[[ -n $VERSION ]] || { echo "No version in Sources/wholescreen/Version.swift" >&2; exit 1; }

swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/wholescreen"
APP=build/Wholescreen.app

# The icon, when what draws it has changed.
if [[ ! -f build/AppIcon.icns || Resources/icon.swift -nt build/AppIcon.icns ]]; then
    rm -rf build/AppIcon.iconset
    mkdir -p build
    swift Resources/icon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
    rm -rf build/AppIcon.iconset
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN" "$APP/Contents/MacOS/wholescreen"
# What it was built from, so that install.sh can tell a new build from the same one
# (signing changes the files).
{ shasum -a 256 "$BIN"; shasum -a 256 build/AppIcon.icns "$APP/Contents/Info.plist"; } | cut -d' ' -f1 > "$APP/Contents/Resources/build-hash"

IDENTITY="${WHOLESCREEN_SIGN_IDENTITY:-}"
LOCAL="Wholescreen Local Signing"
if [[ -z $IDENTITY ]] && security find-certificate -c "$LOCAL" >/dev/null 2>&1; then IDENTITY=$LOCAL; fi
if [[ $IDENTITY == "Developer ID Application"* ]]; then
    codesign --force --options runtime --timestamp --entitlements Resources/Wholescreen.entitlements \
        --sign "$IDENTITY" --identifier org.caldwell.Wholescreen "$APP"
    echo "Signed as \"$IDENTITY\", with the hardened runtime"
elif [[ -n $IDENTITY ]]; then
    echo "Signing as \"$IDENTITY\". If this waits, macOS is asking for your login password to let codesign use the key: look for its window, and choose Always Allow."
    # (No timestamp: that would be a question put to Apple's servers on every build.)
    codesign --force --timestamp=none --sign "$IDENTITY" --identifier org.caldwell.Wholescreen "$APP"
    echo "Signed as \"$IDENTITY\""
else
    codesign --force --sign - --identifier org.caldwell.Wholescreen "$APP"
    echo "Signed ad hoc"
fi
echo "Built Wholescreen $VERSION: $PWD/$APP"
