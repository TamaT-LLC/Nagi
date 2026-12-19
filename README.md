<img src="docs/nagi.png" width="100" height="100" alt="Nagi のアイコン" align="right">

# Nagi

**仕事とプライベートを、左下のスペースで切り替える。** Nagi（凪）は Apple Silicon の Mac 向けのブラウザです。縦型タブ、よく使うページ、あとで読むブックマーク、GitHub のプルリクエストをひとつのサイドバーにまとめます。

[ダウンロード](https://github.com/TamaT-LLC/Nagi/releases/latest) · [使い方](docs/guide.md) · [ビルドとテスト](docs/build.md) · [MIT ライセンス](LICENSE)

![Nagi のスペース・縦型タブ・GitHub PR サイドバー画面](docs/screenshot-overview.png)

## インストール

対応環境は **macOS 14 以降の Apple Silicon 搭載 Mac** です。Intel Mac 向けのビルドはありません。

1. [GitHub Releases](https://github.com/TamaT-LLC/Nagi/releases) の **Assets** で、ファイル名が `-macos-arm64.dmg` で終わるディスクイメージを選びます。
2. DMG を開き、`Nagi.app` を「アプリケーション」にドラッグします。
3. Nagi を起動し、**⌘T** でアドレスや検索語を入力します。既定のブラウザにする場合は「Nagi」→「Nagi について」から設定できます。

配布用の DMG は Releases にだけ掲載します。GitHub の「Source code」にはアプリ本体は入っていません。

## 使い方

| やりたいこと | 操作 |
| --- | --- |
| 同じサイトに別のアカウントでログインする | **⇧⌘N** でスペースを追加。Cookie、ログイン状態、拡張機能をスペース別に保存します。 |
| よく使うページを常に上に置く | **⇧⌘B** でピン留め。ページを閉じても固定先が残ります。 |
| 資料をフォルダで整理する | **⌘D** でブックマークに保存。サイドバーから開くと通常タブが増えません。 |
| 開きっぱなしのタブを片付ける | 最後の表示から標準で 24 時間後に自動でアーカイブします。**⇧⌘A** から開き直せます。 |
| 担当する PR やレビュー依頼を確認する | **⌘,** →「GitHub の PR を表示」で組織やリポジトリを指定できます。[GitHub CLI](https://cli.github.com/) が必要です。 |
| ほかのブラウザから移行する | 「スペース」→「ブラウザから取り込む…」で Arc、Aside、Google Chrome やブックマーク HTML を選びます。 |

## 利用前に

- Nagi は初期の公開版です。自動アーカイブから復元できるのはページの URL です。入力途中の内容やスクロール位置は復元できません。
- GitHub の PR 一覧は Mac の `gh` のアカウントを全スペースで共有します。Web サイトのログインはスペースごとに独立しています。
- Nagi 本体の新しい配布版は起動時や 1 日 1 回の自動確認、または「Nagi」→「アップデートを確認…」から検出でき、SHA-256 と Developer ID 署名・Apple の公証を検証してから再起動で適用できます。FedCM を使うサインインや一部の拡張機能には制限があります。
- 配布版は CEF の公式バイナリを使用しているため、H.264 / AAC を使う動画（X の動画や一部の埋め込み動画など）は再生できません。YouTube などの VP9 / AV1 動画は再生できます。再生できないページは **⇧⌘O** で Google Chrome で開けます。手元ビルドで対応する方法は [ビルドとテスト](docs/build.md#h264--aac-動画に対応した手元ビルド) を参照してください。
- 保存される URL やページタイトルには個人情報が含まれることがあります。不具合を報告する際は [保存場所とプライバシー](docs/guide.md#保存場所とプライバシー) を確認してください。

## ソースから動かす

SwiftUI と AppKit でウインドウを構成し、ページ表示には Chromium Embedded Framework（CEF）を使います。Mac に Xcode または Command Line Tools、CMake、Python 3 を用意してください。

```bash
git clone https://github.com/TamaT-LLC/Nagi.git
cd Nagi
./check.sh
./build.sh
open dist/Nagi.app
```

初回ビルドで [Engine.lock](Engine.lock) に固定した CEF をダウンロードし、SHA-256 を検証します。開発版はアドホック署名で動作し、配布版とは別のプロファイルを使います。[開発手順と CI](docs/build.md) に構成と検査内容をまとめています。

## ライセンス

Nagi のコードは [MIT License](LICENSE) で公開しています。Copyright © 2026 TamaT-LLC。CEF と Chromium、および同梱ライブラリにはそれぞれのライセンスが適用されます。[第三者のライセンス](THIRD_PARTY_NOTICES.md) を参照してください。
