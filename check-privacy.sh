#!/bin/bash
set -euo pipefail
plist="${1:-Resources/Info.plist}"
for key in NSBluetoothAlwaysUsageDescription NSCameraUsageDescription NSMicrophoneUsageDescription; do
  if ! description="$(plutil -extract "$key" raw -expect string "$plist")" || [[ ! "$description" =~ [^[:space:]] ]]; then
    echo "$plist に $key の利用目的が必要です。" >&2
    exit 1
  fi
done
