#!/bin/bash
# PR と main で共通の、ネットワークや署名用の秘密情報を使わない検査。
set -euo pipefail
cd "$(dirname "$0")"
for script in ./*.sh; do
  bash -n "$script"
done
plutil -lint Resources/*.plist
python3 -c 'import ast, pathlib; p = pathlib.Path("Tools/ImageSettings.py"); ast.parse(p.read_text(), filename=str(p))'
xcrun swift-format lint --strict Sources/*.swift Tests/*.swift Tools/*.swift
./test.sh
