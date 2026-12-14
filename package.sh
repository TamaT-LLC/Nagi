#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$PWD/dist/Nagi.app}"
[[ -d "$app" ]] || { echo "先に ./build.sh を実行してください。"; exit 1; }
app="$(cd "$app" && pwd -P)"
[[ "$(basename "$app")" == "Nagi.app" ]] || { echo "Nagi.app を指定してください。"; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
output="${2:-$PWD/dist/Nagi-$version.dmg}"
[[ ! -e "$output" ]] || { echo "同名のイメージが存在します。別の出力先を選んでください。"; exit 1; }
codesign --verify --strict --deep "$app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sdk="${SDKROOT:-$(xcrun --show-sdk-path)}"
if [[ -z "${SDKROOT:-}" && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
  sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
fi
swiftc -sdk "$sdk" -target arm64-apple-macos14.0 -warnings-as-errors \
  Sources/Landscape.swift Sources/Session.swift Sources/Pulls.swift Tools/InstallerBackdrop.swift -o "$work/Backdrop"
"$work/Backdrop" "$work"
builder="${DMGBUILD:-dmgbuild}"
"$builder" -s Tools/ImageSettings.py -D "bundle=$app" -D "backdrop=$work/Nagi.png" \
  "Nagi $version" "$work/Nagi.dmg"
hdiutil verify "$work/Nagi.dmg"
mkdir -p "$(dirname "$output")"
mv "$work/Nagi.dmg" "$output"
echo "$output"
