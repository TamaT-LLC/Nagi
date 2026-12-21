#!/bin/bash
set -euo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")"
./check-privacy.sh Resources/Info.plist
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo 'Apple Silicon の Mac が必要です。'; exit 1; }
work="${NAGI_BUILD_DIR:-$PWD/.build}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
build="$work/build"
custom_cef="${NAGI_CEF_DIR:-}"
if [[ -n "$custom_cef" && -n "${NAGI_ENGINE_LOCK:-}" ]]; then
  echo "NAGI_CEF_DIR と NAGI_ENGINE_LOCK は同時に指定できません。" >&2
  exit 1
fi
if [[ -n "$custom_cef" ]]; then
  if [[ "$custom_cef" != /* ]]; then custom_cef="$caller_dir/$custom_cef"; fi
  [[ -d "$custom_cef" ]] || { echo "NAGI_CEF_DIR が見つかりません: $custom_cef"; exit 1; }
  cef="$(cd "$custom_cef" && pwd -P)"
  for required in \
    "$cef/include/cef_version.h" \
    "$cef/CMakeLists.txt" \
    "$cef/Release/Chromium Embedded Framework.framework" \
    "$cef/tests/cefsimple/process_helper_mac.cc" \
    "$cef/LICENSE.txt" \
    "$cef/CREDITS.html"; do
    [[ -e "$required" ]] || { echo "NAGI_CEF_DIR に CEF 標準配布の必要なファイルが揃っていません: $required"; exit 1; }
  done
  version="$(sed -n 's/^#define CEF_VERSION "\([^"]*\)"$/\1/p' "$cef/include/cef_version.h" | head -n 1)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "NAGI_CEF_DIR の CEF_VERSION を読み取れません。"; exit 1; }
else
  cef="$work/cef"
  lock="${NAGI_ENGINE_LOCK:-Engine.lock}"
  version=$(sed -n '1p' "$lock")
  digest=$(sed -n '2p' "$lock")
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$digest" =~ ^[a-f0-9]{64}$ ]] || { echo "Engine.lock を確認してください。"; exit 1; }
fi
identity="${NAGI_SIGN_IDENTITY:--}"
identifier=$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)
app_version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
sign() {
  if [[ "$identity" == "-" ]]; then
    # アドホック署名は Team ID がないため、開発ビルドだけ通常の署名を使う。
    codesign --force --sign - --timestamp=none "$@"
  else
    codesign --force --sign "$identity" --options runtime --timestamp "$@"
  fi
}
if [[ -z "$custom_cef" ]] && { [[ ! -f "$cef/include/cef_version.h" ]] || ! grep -Fq "CEF_VERSION \"$version\"" "$cef/include/cef_version.h"; }; then
  url="https://cef-builds.spotifycdn.com/cef_binary_${version//+/%2B}_macosarm64.tar.bz2"
  if [[ ! -e "$work/cef.tar.bz2" ]] || ! echo "$digest  $work/cef.tar.bz2" | shasum -a 256 -c - >/dev/null; then
    curl --fail --location --proto '=https' --proto-redir '=https' --retry 3 "$url" -o "$work/cef.tar.bz2"
  fi
  echo "$digest  $work/cef.tar.bz2" | shasum -a 256 -c -
  unpack="$(mktemp -d "$work/unpack.XXXXXX")"
  tar xf "$work/cef.tar.bz2" --strip-components 1 -C "$unpack"
  if [[ -e "$cef" ]]; then mv "$cef" "$work/cef-old-$(date +%s)"; fi
  mv "$unpack" "$cef"
fi
cef="$(cd "$cef" && pwd -P)"
if [[ -f "$build/CMakeCache.txt" ]]; then
  cached_source="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$build/CMakeCache.txt" | head -n 1)"
  if [[ "$cached_source" != "$cef" ]]; then
    rm -rf "$build" "$work/Helper" "$work/Bridge.o"
  fi
fi
# CEF の診断文字列にビルドしたユーザーのホームディレクトリを埋め込まない。
cef_map="-ffile-prefix-map=$cef=cef"
cmake -S "$cef" -B "$build" -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CXX_FLAGS:STRING="\"$cef_map\"" -DCMAKE_OSX_SYSROOT="$(xcrun --show-sdk-path)" > "$work/configure.log" 2>&1 || { cat "$work/configure.log"; exit 1; }
cmake --build "$build" --target libcef_dll_wrapper --parallel 8 > "$work/compile.log" 2>&1 || { tail -60 "$work/compile.log"; exit 1; }
wrapper="$build/libcef_dll_wrapper/libcef_dll_wrapper.a"
flags=("$cef_map" -std=c++20 -O2 -arch arm64 -mmacosx-version-min=14.0 -DNDEBUG -DCEF_USE_SANDBOX -I"$cef" -fno-rtti -fno-exceptions -Wall -Werror)
if [[ ! -e "$work/Helper" || "$wrapper" -nt "$work/Helper" || "$cef/tests/cefsimple/process_helper_mac.cc" -nt "$work/Helper" ]]; then
  clang++ "${flags[@]}" "$cef/tests/cefsimple/process_helper_mac.cc" "$wrapper" \
    -framework AppKit -framework IOSurface -o "$work/Helper"
fi
clang++ "${flags[@]}" -fobjc-arc -c Sources/Bridge.mm -o "$work/Bridge.o"
sdk="${SDKROOT:-$(xcrun --show-sdk-path)}"
if [[ -z "${SDKROOT:-}" && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
  # CLT 単体では macOS 27 SDK の SwiftUI マクロが入っていない場合がある。
  sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
fi
swiftc -sdk "$sdk" -target arm64-apple-macos14.0 -swift-version 5 -warnings-as-errors -O \
  -import-objc-header Sources/Bridge.h Sources/*.swift "$work/Bridge.o" "$wrapper" \
  -lc++ -framework IOSurface -framework AppKit -framework Security -o "$work/Nagi"
dest="${NAGI_OUT_DIR:-$PWD/dist}"
mkdir -p "$dest"
package=$(mktemp -d "$work/package.XXXXXX")
trap 'rm -rf "$package"' EXIT
bundle="$package/Nagi.app"
contents="$bundle/Contents"
frameworks="$contents/Frameworks"
mkdir -p "$contents/MacOS" "$contents/Resources" "$frameworks"
cp "$work/Nagi" "$contents/MacOS/Nagi"
cp Resources/Info.plist "$contents"
plutil -insert NagiCEFVersion -string "$version" "$contents/Info.plist"
if [[ "$identity" == "-" ]]; then
  identifier="$identifier.development"
  plutil -replace CFBundleIdentifier -string "$identifier" "$contents/Info.plist"
fi
cp LICENSE "$contents/Resources/Nagi-LICENSE.txt"
cp "$cef/LICENSE.txt" "$cef/CREDITS.html" "$contents/Resources/"
if [[ -f Resources/Nagi.icns ]]; then cp Resources/Nagi.icns "$contents/Resources/"; fi
framework="$frameworks/Chromium Embedded Framework.framework"
ditto "$cef/Release/Chromium Embedded Framework.framework" "$framework"
for library in "$framework"/Libraries/*.dylib; do sign "$library"; done
sign "$framework"
for suffix in "" " (GPU)" " (Renderer)" " (Alerts)" " (Plugin)"; do
  name="Nagi Helper$suffix"
  helper="$frameworks/$name.app/Contents"
  mkdir -p "$helper/MacOS"
  cp "$work/Helper" "$helper/MacOS/$name"
  tag="$(echo "$suffix" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')"
  sed -e "s/org.cef.cefsimple/$identifier/g" -e 's/cefsimple/Nagi/g' -e "s/\${VERSION_SHORT}/$app_version/g" \
    "$build/tests/cefsimple/helper-Info${tag:+_}${tag}.plist" > "$helper/Info.plist"
  case "$tag" in
    gpu|renderer) sign --entitlements Resources/JIT.plist "$frameworks/$name.app" ;;
    *) sign "$frameworks/$name.app" ;;
  esac
done
sign "$bundle"
codesign -v --strict --deep "$bundle"
if [[ -e "$dest/Nagi.app" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Nagi.app/Contents/Info.plist")" == "$identifier" ]] || { echo "別のアプリが存在します。出力先を変更してください。"; exit 1; }
  exe="$(cd "$dest/Nagi.app/Contents/MacOS" && pwd -P)/Nagi"
  if ps -ax -o comm= | grep -Fx "$exe" >/dev/null; then
    echo "出力先の Nagi を終了してから、やり直してください。"; exit 1
  fi
  mv "$dest/Nagi.app" "$package/previous.app"
fi
if ! mv "$bundle" "$dest/"; then
  if [[ -d "$package/previous.app" ]]; then mv "$package/previous.app" "$dest/Nagi.app"; fi
  exit 1
fi
echo "$dest/Nagi.app"
