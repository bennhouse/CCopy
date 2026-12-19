#!/bin/zsh
# Builds CCopy with SwiftPM, assembles build/CCopy.app, signs it with the local identity,
# installs it in /Applications and launches it.
#   scripts/build-app.sh               build, sign, install
#   NO_INSTALL=1 scripts/build-app.sh  only build/CCopy.app
# Signing uses the local identity in signing/ (scripts/setup-signing.sh creates it): the same
# signature at every build keeps the folder permissions
# without new prompts. ADHOC=1 signs ad hoc.
#
# The app was called Spare: bundle identifier, keychain and certificate keep that name, so macOS keeps its permissions.
#
# Icon: swift ../IconKit/Reeder/make-icon-ccopy.swift carta Resources/icon-source.png
#   then ../IconKit/Reeder/make-icns.sh Resources/icon-source.png Resources/AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product CCopyApp
APP="build/CCopy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/CCopyApp "$APP/Contents/MacOS/CCopy"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"

ID="local.spare.Spare"
KC="$PWD/signing/spare.keychain-db"
if [[ "${ADHOC:-0}" == "1" ]]; then
    codesign --force --options runtime --sign - --identifier "$ID" "$APP"
else
    [[ -f "$KC" ]] || scripts/setup-signing.sh
    security unlock-keychain -p sparelocal "$KC"
    # codesign only finds identities in keychains on the search list: add ours for the duration.
    OLD=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
    security list-keychains -d user -s "${OLD[@]}" "$KC"
    codesign --force --options runtime --keychain "$KC" --sign "Spare Local Signing" --identifier "$ID" "$APP" || STATUS=$?
    security list-keychains -d user -s "${OLD[@]}"
    [[ -z "${STATUS:-}" ]] || exit $STATUS
fi
codesign --verify --strict "$APP"

if [[ "${NO_INSTALL:-0}" != "1" ]]; then
    osascript -e 'tell application id "local.spare.Spare" to quit' 2>/dev/null || true
    for _ in {1..50}; do pgrep -qf "/Applications/CCopy.app/Contents/MacOS/" || break; sleep 0.1; done
    rm -rf "/Applications/CCopy.app"
    ditto "$APP" "/Applications/CCopy.app"
    open "/Applications/CCopy.app"
    echo "Installed and launched /Applications/CCopy.app"
else
    echo "Built $PWD/$APP"
fi
