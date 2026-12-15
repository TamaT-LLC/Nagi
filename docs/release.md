# macOS 配布版の作成

この作業は配布担当者の Mac で行います。通常の開発には [開発用ビルド](build.md) を使ってください。GitHub Actions には配布証明書や公証用の認証情報を渡しません。

## 1. 配布対象の確認

公開するコミットをクリーンな作業ディレクトリに用意します。`Resources/Info.plist` の `CFBundleShortVersionString` をタグの先頭の `v` を除いた値に合わせ、`CFBundleVersion` を更新します。ビルド前に変更と依存関係をレビューし、`./check.sh` を実行してください。

署名に使う Developer ID Application 証明書を `security find-identity -v -p codesigning` で確認します。環境変数 `NAGI_SIGN_IDENTITY` に使用する証明書のハッシュ、`NAGI_NOTARY_PROFILE` に自分のキーチェーン上の公証プロファイル名を指定します。必要な場合は `xcrun notarytool store-credentials` の対話入力で設定してください。認証情報、ビルドログ、キーチェーンはコミットしません。

## 2. アプリとディスクイメージの署名

新しいターミナルで作業する場合も、指定したシェル変数は以下の手順の最後まで保持します。出力先に同名の DMG がある場合は、新しい出力先を選んでください。

```bash
set -euo pipefail
: "${NAGI_SIGN_IDENTITY:?Developer ID Application の署名 ID が必要です}"
: "${NAGI_NOTARY_PROFILE:?公証プロファイル名が必要です}"
test "$NAGI_SIGN_IDENTITY" != "-"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
out="$PWD/dist/release"
app="$out/Nagi.app"
dmg="$out/Nagi-$version-macos-arm64.dmg"
export NAGI_SIGN_IDENTITY
unset NAGI_CEF_DIR
NAGI_OUT_DIR="$out" ./build.sh
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dv --verbose=4 "$app"

# アプリ単体でも公証チケットを検証できるようにする。
ditto -c -k --keepParent "$app" "$out/Nagi.zip"
xcrun notarytool submit "$out/Nagi.zip" --keychain-profile "$NAGI_NOTARY_PROFILE" --wait
```

結果が **Accepted** の場合のみ、アプリにチケットを添付して DMG を作成します。検証用の ZIP は公開しません。

```bash
xcrun stapler staple "$app"
xcrun stapler validate "$app"
syspolicy_check distribution "$app"
python3 -m venv .build/packaging
.build/packaging/bin/python3 -m pip install 'dmgbuild==2.0.0'
DMGBUILD="$PWD/.build/packaging/bin/dmgbuild" ./package.sh "$app" "$dmg"
identifier="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
codesign --timestamp --sign "$NAGI_SIGN_IDENTITY" --identifier "$identifier.dmg" "$dmg"
codesign --verify --strict "$dmg"
```

`build.sh` は動的ライブラリ、CEF、ヘルパー、アプリの順に署名します。Developer ID 署名では Hardened Runtime とタイムスタンプを使用します。署名者の名前が配布ファイルに含まれるので、証明書の名義と対象チームを確認してください。

## 3. Apple への提出と検証

配布する DMG を提出します。Apple の [配布用パッケージの作り方](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) と [公証手順](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) も参照してください。

```bash
xcrun notarytool submit "$dmg" --keychain-profile "$NAGI_NOTARY_PROFILE" --wait
```

結果が **Accepted** になったことを確認してから次へ進みます。審査中の場合は提出 ID を使って `xcrun notarytool info` で確認します。失敗した場合は `xcrun notarytool log` で理由を調べ、修正後に作り直します。

```bash
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
hdiutil verify "$dmg"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > SHA256SUMS)
```

DMG を開き、アプリの署名、バージョン、起動、同梱ライセンスを確認します。GitHub Releases の対象タグが配布対象のコミットを指すことを確認し、DMG と `SHA256SUMS` をリリースの添付ファイルとして公開します。公開したファイルをダウンロードし直し、同じフォルダに置いて `shasum -a 256 -c SHA256SUMS` を実行します。

## 4. 自動アップデートとの整合確認

配布版の自動アップデートは GitHub Releases の最新安定版（`/releases/latest`）を参照します。公開時に以下がそろっていることを確認してください。

- タグ名は `vX.Y.Z`（`Info.plist` の `CFBundleShortVersionString` と一致する 3 桁の安定版、先頭の小文字 `v` 必須）であり、Draft や Pre-release にせず、GitHub の **Latest リリース（Set as the latest release）** に設定すること。
- 添付ファイル名が `Nagi-<version>-macos-arm64.dmg` と `SHA256SUMS` に一致し、`SHA256SUMS` に DMG の SHA-256 が記載されていること。
- `Nagi.app` が既存の配布版と同じ `CFBundleIdentifier`・同じ Developer ID チームで署名され、Apple の公証とチケット添付（`xcrun stapler staple`）および `syspolicy_check distribution` が完了していること。
- 公開後、DMG と `SHA256SUMS` の再ダウンロード照合に加えて、`/releases/latest` が対象タグを返すことを確認すること。

```bash
curl -fsSL -H 'Accept: application/vnd.github+json' \
  https://api.github.com/repos/TamaT-LLC/Nagi/releases/latest \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])'
```
