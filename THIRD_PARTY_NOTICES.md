# 第三者のライセンス

Nagi の [MIT ライセンス](LICENSE) は、第三者のライブラリやツールには適用されません。

## Chromium Embedded Framework と Chromium

[Chromium Embedded Framework（CEF）](https://github.com/chromiumembedded/cef) の macOS arm64 向け標準アーカイブを [CEF Builds](https://cef-builds.spotifycdn.com/) からビルド時に取得します。対象バージョンとアーカイブの SHA-256 は [Engine.lock](Engine.lock) に記録しています。

アプリは CEF のフレームワークとラッパーを使い、補助プロセスを CEF 付属の `tests/cefsimple/process_helper_mac.cc` からビルドします。アーカイブ内のライセンスとクレジットをアプリに同梱します。

| アプリ内のファイル | 内容 |
| --- | --- |
| `Contents/Resources/Nagi-LICENSE.txt` | Nagi のライセンス |
| `Contents/Resources/LICENSE.txt` | CEF の著作権表示、再配布条件、免責事項 |
| `Contents/Resources/CREDITS.html` | Chromium とその構成要素のクレジット、ライセンス |

Finder で `Nagi.app` を右クリックし「パッケージの内容を表示」から参照できます。再配布時も同梱ファイルを保持してください。

## 外部ツールと拡張機能

GitHub の PR 連携には利用者がインストールした [GitHub CLI](https://github.com/cli/cli)、ディスクイメージの作成には [dmgbuild](https://github.com/dmgbuild/dmgbuild) を利用します。これらのツールや 1Password 拡張機能は Nagi に同梱していません。
