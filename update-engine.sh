#!/bin/bash
# CEF 公式カタログから安定版を確認する。--build を指定したときだけ新しいアプリを作る。
set -euo pipefail
cd "$(dirname "$0")"
mode="${1:---check}"
[[ "$mode" == "--check" || "$mode" == "--build" ]] || { echo "使い方  ./update-engine.sh [--check|--build]"; exit 2; }
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
current="$(head -n 1 Engine.lock)"
swiftc -warnings-as-errors Sources/Engine.swift Tools/EngineCheck.swift -o "$scratch/check"
"$scratch/check" "$current" > "$scratch/release"
if [[ ! -s "$scratch/release" ]]; then
  echo "このソースで指定した CEF は最新の安定版です。"
  exit 0
fi
version="$(sed -n '1p' "$scratch/release")"
file="$(sed -n '2p' "$scratch/release")"
checksum="$(sed -n '3p' "$scratch/release")"
length="$(sed -n '4p' "$scratch/release")"
echo "新しい安定版 $version が利用できます。"
[[ "$mode" == "--build" ]] || exit 0
work="${NAGI_BUILD_DIR:-$PWD/.build}/update-$version"
mkdir -p "$work"
archive="$work/cef.tar.bz2"
curl --fail --location --proto '=https' --proto-redir '=https' --retry 3 \
  "https://cef-builds.spotifycdn.com/${file//+/%2B}" -o "$archive"
[[ "$(stat -f '%z' "$archive")" == "$length" ]] || { echo "アーカイブのサイズが一致しません。"; exit 1; }
echo "$checksum  $archive" | shasum -a 1 -c -
printf '%s\n%s\n' "$version" "$(shasum -a 256 "$archive" | awk '{print $1}')" > "$scratch/Engine.lock"
./test.sh
unset NAGI_CEF_DIR
NAGI_BUILD_DIR="$work" NAGI_ENGINE_LOCK="$scratch/Engine.lock" \
  NAGI_OUT_DIR="${NAGI_OUT_DIR:-$PWD/dist/$version}" ./build.sh
cp "$scratch/Engine.lock" "$work/Engine.lock"
echo "実行中のアプリと元のソースは変更していません。検証後に $work/Engine.lock を採用できます。"
