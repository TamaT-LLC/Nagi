#!/bin/bash
# Engine.lock と同じ版の CEF（macOS arm64）を H.264 / AAC 有効で手元ビルドする補助スクリプト。
# 注意: H.264 / AAC を有効にしたバイナリを公開配布する場合は、特許ライセンス条件を確認してください。
set -euo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")"

mode="build"
case "${1:-}" in
  "") ;;
  --dry-run) mode="dry-run" ;;
  -h|--help)
    cat <<'EOF'
使い方: ./build-cef.sh [--dry-run]

Engine.lock に固定された版の CEF（macOS arm64）を
proprietary_codecs=true / ffmpeg_branding=Chrome で手元ビルドします。

主な環境変数:
  NAGI_CEF_WORK_DIR    作業用ディレクトリ（既定: ./.build/cef-src、空白を含めない）
  NAGI_CEF_GN_DEFINES  GN_DEFINES の上書き（既定: is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome）
  NAGI_ENGINE_LOCK     参照する Engine.lock のパス（既定: Engine.lock）
EOF
    exit 0
    ;;
  *)
    echo "使い方: ./build-cef.sh [--dry-run]" >&2
    exit 2
    ;;
esac

[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple Silicon の Mac が必要です。" >&2; exit 1; }

lock="${NAGI_ENGINE_LOCK:-Engine.lock}"
if [[ "$lock" != /* && -n "${NAGI_ENGINE_LOCK:-}" ]]; then
  lock="$caller_dir/$lock"
fi
[[ -f "$lock" ]] || { echo "Engine.lock が見つかりません: $lock" >&2; exit 1; }
version="$(sed -n '1p' "$lock")"
if [[ ! "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+g([0-9a-f]+)\+chromium-[0-9]+\.[0-9]+\.([0-9]+)\.[0-9]+$ ]]; then
  echo "Engine.lock を確認してください。" >&2
  exit 1
fi
checkout="${BASH_REMATCH[2]}"
branch="${BASH_REMATCH[3]}"

work_raw="${NAGI_CEF_WORK_DIR:-$PWD/.build/cef-src}"
if [[ "$work_raw" != /* ]]; then
  work_raw="$caller_dir/$work_raw"
fi
if [[ "$work_raw" =~ [[:space:]] ]]; then
  echo "NAGI_CEF_WORK_DIR に空白を含めることはできません: $work_raw" >&2
  exit 1
fi

gn_defines="${NAGI_CEF_GN_DEFINES:-is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome}"
distrib_subdir="nagi_macosarm64_proprietary"
automate_url="https://raw.githubusercontent.com/chromiumembedded/cef/$checkout/tools/automate/automate-git.py"

build_common_args() {
  local root="$1"
  common_args=(
    "--download-dir=$root/chromium_git"
    "--depot-tools-dir=$root/depot_tools"
    "--url=https://github.com/chromiumembedded/cef.git"
    "--branch=$branch"
    "--checkout=$checkout"
    "--arm64-build"
    "--with-pgo-profiles"
    "--no-debug-build"
    "--no-debug-tests"
    "--no-release-tests"
    "--no-distrib-symbols"
    "--no-distrib-docs"
    "--no-distrib-archive"
    "--distrib-subdir=$distrib_subdir"
  )
}

if [[ "$mode" == "dry-run" ]]; then
  build_common_args "$work_raw"
  output="$work_raw/chromium_git/chromium/src/cef/binary_distrib/$distrib_subdir"
  echo "CEF バージョン: $version"
  echo "ブランチ / コミット: $branch / $checkout"
  echo "GN_DEFINES: $gn_defines"
  echo "automate-git.py: $automate_url"
  echo "出力先: $output"
  printf '同期コマンド（未完了時のみ）: python3 %q' "$work_raw/automate/automate-git.py"
  printf ' %q' "${common_args[@]}" --force-update --no-build --no-distrib
  printf '\n'
  printf 'ビルドコマンド: python3 %q' "$work_raw/automate/automate-git.py"
  printf ' %q' "${common_args[@]}" --no-update --force-build
  printf '\n'
  exit 0
fi

for tool in git python3 curl; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool が見つかりません。" >&2; exit 1; }
done
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "CEF のソースビルドにはフル版の Xcode が必要です（xcode-select で Xcode.app を選択してください）。" >&2
  exit 1
fi

mkdir -p "$work_raw/automate"
work="$(cd "$work_raw" && pwd -P)"
if [[ "$work" =~ [[:space:]] ]]; then
  echo "作業ディレクトリの物理パスに空白を含めることはできません: $work" >&2
  exit 1
fi

avail_kb="$(df -k "$work" | awk 'NR==2 {print $4}')"
if [[ -n "$avail_kb" && "$avail_kb" -lt 209715200 ]]; then
  echo "警告: 空き容量が 200GB 未満です（現在およそ $((avail_kb / 1048576))GB）。ビルド途中で容量不足になる可能性があります。" >&2
fi

automate_script="$work/automate/automate-git.py"
curl --fail --location --proto '=https' --proto-redir '=https' --retry 3 \
  "$automate_url" -o "$automate_script"

build_common_args "$work"
output="$work/chromium_git/chromium/src/cef/binary_distrib/$distrib_subdir"
sync_stamp="$work/.synced-$version"
cef_gn="$work/chromium_git/chromium/src/cef/BUILD.gn"
export GN_DEFINES="$gn_defines"

# 依存同期と gclient runhooks の完了をスタンプで管理し、途中中断後の再実行でも
# 未完了の同期・フックを確実に完了させたうえで、コンパイル再開時は増分成果物を維持する。
if [[ ! -f "$sync_stamp" || ! -f "$cef_gn" || ! -d "$work/depot_tools" ]]; then
  rm -f "$work"/.synced-*
  python3 "$automate_script" "${common_args[@]}" --force-update --no-build --no-distrib
  printf '%s\n' "$version" > "$sync_stamp"
fi

python3 "$automate_script" "${common_args[@]}" --no-update --force-build

[[ -f "$output/include/cef_version.h" && -d "$output/Release/Chromium Embedded Framework.framework" ]] || {
  echo "ビルド成果物が見つかりませんでした: $output" >&2
  exit 1
}

echo "CEF のビルドが完了しました。"
echo "次のコマンドで Nagi をビルドできます:"
printf '  NAGI_ENGINE_LOCK= NAGI_CEF_DIR=%q %q\n' "$output" "$PWD/build.sh"
