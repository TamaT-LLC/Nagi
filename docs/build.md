# 開発ガイド

## ソースからのビルド

Apple Silicon 搭載の Mac、Xcode または Command Line Tools、CMake、Python 3 が必要です。SwiftUI のマクロを含む SDK を使います。Command Line Tools だけで macOS 27 SDK のマクロが利用できない場合は、インストール済みの macOS 26 SDK を選びます。別の SDK は `SDKROOT` で指定できます。

```bash
./check.sh
./build.sh
open dist/Nagi.app
```

`Engine.lock` の 1 行目が CEF の版、2 行目が標準配布アーカイブの SHA-256 です。v0.1.0 のエンジンは CEF 158.0.7、Chromium 158.0.8127.108 です。初回は [CEF の公式配布元](https://cef-builds.spotifycdn.com/index.html) から macOS arm64 版を取得し、検証してから展開します。ビルドキャッシュは `.build/` です。CEF のライセンスと第三者の表示はアプリ内の `Contents/Resources/LICENSE.txt` と `CREDITS.html` にあります。

署名を明示しない開発ビルドはアドホック署名です。識別子に `.development` を付け、`Nagi/Development/` と `Nagi Dev Safe Storage` を使用します。再ビルド時にキーチェーンから再確認を求められることがあります。開発ビルドでは本番用プロファイルを使用しないでください。

`NAGI_BUILD_DIR` でキャッシュ先を、`NAGI_OUT_DIR` で出力先を変更できます。手元でビルドした CEF 標準配布ディレクトリを使う場合は `NAGI_CEF_DIR` で指定できます。ビルド先の Nagi が実行中なら終了してからビルドしてください。インストール済みアプリやデータを入れ替える処理はありません。

## H.264 / AAC 動画に対応した手元ビルド

CEF の公式配布バイナリは特許ライセンスの関係で `proprietary_codecs=false` のため、配布版では X などの H.264 / AAC 動画を再生できません。自分の Mac で使う手元ビルドを対応させたい場合は、`build-cef.sh` で `Engine.lock` と同じ版の CEF を `proprietary_codecs=true` / `ffmpeg_branding=Chrome` でビルドし、`NAGI_CEF_DIR` で差し替えて Nagi をビルドします。

前提として、フル版の Xcode（Command Line Tools のみ不可）、200GB 以上の空き容量、および数時間のビルド時間が必要です。作業パスに空白を含めることはできません。

```bash
# 対象バージョンと実行コマンドを事前確認
./build-cef.sh --dry-run

# H.264 / AAC 有効版の CEF を手元ビルド（時間がかかります）
./build-cef.sh

# 生成された CEF を使って Nagi をビルド
NAGI_ENGINE_LOCK= NAGI_CEF_DIR=".build/cef-src/chromium_git/chromium/src/cef/binary_distrib/nagi_macosarm64_proprietary" ./build.sh
open dist/Nagi.app
```

- 作業先を変えたい場合は `NAGI_CEF_WORK_DIR` を指定します（既定は `.build/cef-src`）。
- 手元でのリンク時間を短縮したい場合は、`NAGI_CEF_GN_DEFINES="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome use_thin_lto=false"` のように上書きできます。
- 途中で中断しても同じコマンドを再実行できます（同期・フックの未完了時は同期からやり直し、完了後のコンパイル中断時は増分ビルドで再開します）。
- **公開配布時の注意**: H.264 / AAC を有効にしたバイナリを第三者へ公開配布する場合は、関連する特許ライセンス条件を確認してください。Nagi の公式リリース版は引き続き公式 CEF バイナリを使用します。

## テストと CI

`./check.sh` でシェルと Python の構文、plist、Swift の書式、プライバシー権限の説明文、モデルのテストを確認します。テストだけなら `./test.sh` を使います。UI を変えたときは開発版を起動し、変更した操作を実際に試してください。

| 実行契機 | 検査 |
| --- | --- |
| [main 向けの PR](../.github/workflows/pr.yml) | テストと静的チェック |
| [main への反映](../.github/workflows/ci.yml) | 共通の検査、Apple Silicon 向けアプリのビルド、アドホック署名、バージョン、ライセンスの確認 |

PR のマージ判断には PR 用の結果を使います。main の CI はマージ後に自動実行されます。いずれも GitHub Actions のリポジトリ権限は読み取り専用です。配布用の署名と公証は [リリース手順](release.md) に沿ってローカルで行います。

## Chromium の更新

CEF 単体の更新確認とビルドは開発・ソースビルド向けの仕組みです。配布版の利用者向けには、GitHub Releases から署名・公証済みの Nagi 本体を検証して置き換える自動アップデート機能を提供しています。アプリは CEF のアーカイブを自動で取得したり署名したりしません。確認結果は CEF 公式の Apple Silicon 向け安定版との比較です。Google Chrome 本体や Nagi 本体の最新版を判定するものではありません。

```bash
./update-engine.sh --check
```

新しい安定版を使うときは次のコマンドで別のアプリを作れます。インストール済みと同じ署名が必要なら `NAGI_SIGN_IDENTITY` を明示します。省略すると開発版です。

```bash
NAGI_SIGN_IDENTITY='<同じ開発者の署名 ID>' ./update-engine.sh --build
```

1. 公式の HTTPS カタログから、対象プラットフォーム・配布種別・ファイル名が一致する安定版を選びます。Chromium の版と CEF の版を数値比較します。
2. 取得したアーカイブを配布元のサイズと SHA-1 に照合し、ローカルで SHA-256 を計算します。新しい版の SHA-256 は今後の固定用で、独立した配布者署名ではありません。信頼できるネットワークと配布元を使ってください。
3. テストとビルド後、`dist/<CEF の版>/Nagi.app` と更新用の `Engine.lock` の場所を出力します。既存のアプリとソースの `Engine.lock` は変更しません。
4. 変更内容と新しい署名を確認します。Nagi を終了してデータをバックアップし、検証したアプリと入れ替えます。継続利用する版の `Engine.lock` をソースに反映します。大きな版の変更では CEF API の修正やプロファイル互換性の検証が必要になる場合があります。

## 実装の見取り図

| ファイル | 担当 |
| --- | --- |
| `Sources/Favicons.swift` | 画像の検証と、スペース別の保存画像・Arc 取り込み画像の読み取り |
| `Sources/SpaceRemoval.swift` | スペースの削除、移動待ちデータの保護と再試行 |
| `Sources/Import.swift`、`SavedTabs.swift`、`ImportPanel.swift` | ブラウザのデータ読み取り、候補の確認と取り込み |
| `Sources/Bookmarks.swift` | ブックマークの一覧、検索、編集 |
| `Sources/main.swift` | AppKit の起動、メニュー、ショートカット、外部リンク |
| `Sources/PageWindow.swift` | スペースごとの Web ページ用ウインドウ、ナビゲーションと終了処理 |
| `Sources/DefaultBrowser.swift` | HTTP・HTTPS を開くアプリの確認と変更要求 |
| `Sources/Browser.swift` | 表示中のタブ、離脱確認、ダウンロード、スペースと PR の更新 |
| `Sources/Session.swift` | URL の判定、タブ、スペース、期限、復元、永続化 |
| `Sources/Bridge.mm`、`PageFeatures.inc`、`Tools.inc` | CEF、ネイティブビュー、権限と別ウインドウ |
| `Sources/Sidebar.swift`、`Window.swift`、`Panels.swift`、`PanelTools.swift` | SwiftUI のサイドバー、ナビゲーションと各パネル |
| `Sources/PinnedTabs.swift`、`SidebarDrag.swift`、`TabPlacement.swift` | 固定欄の表示、URL 入力、サイドバー内のドラッグと移動先の判定 |
| `Sources/Scenery.swift`、`Landscape.swift`、`QuickOpen.swift` | 新規タブの風景、時計、検索候補 |
| `Sources/Pulls.swift`、`Engine.swift` | GitHub の PR 取得と CEF の更新確認 |
| `Sources/Updater.swift`、`UpdateInstaller.swift` | GitHub Releases を使った Nagi 本体の更新確認、SHA-256・署名・公証検証、再起動置換 |
| `Tests/Tests.swift`、`Tests/DefaultBrowserTests.swift`、`Tests/UpdaterTests.swift`、`Tests/FaviconTests.swift`、`Tests/SpaceRemovalTests.swift`、`Tests/SidebarRevealTests.swift` | 外部通信を使わない 640 項目の確認 |
