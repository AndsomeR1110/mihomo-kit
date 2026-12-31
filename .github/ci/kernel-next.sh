#!/usr/bin/env bash
# CI 专用：下载一个比套件自带更新的官方内核，对过摘要后解开，用来试内核热更新。
#   kernel-next.sh 目录 → 打印 MIHOMO_BIN_NEW=…（给 $GITHUB_ENV）
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../scripts/verify-asset.sh
. "$here/../../scripts/verify-asset.sh"
pins="$here/kernel-next.sha256"
ver="$(sed -n 's/^# 版本 //p' "$pins" | tr -d '\r')"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) f="mihomo-linux-amd64-v$ver.gz" ;;
    Darwin-arm64) f="mihomo-darwin-arm64-v$ver.gz" ;;
    Darwin-x86_64) f="mihomo-darwin-amd64-v$ver.gz" ;;
    *) f="mihomo-windows-amd64-v$ver.zip" ;;
esac
dir="$(mktemp -d "${1//\\//}/kernel-next.XXXXXX")"
curl -fsSL --retry 3 -o "$dir/$f" "https://github.com/MetaCubeX/mihomo/releases/download/v$ver/$f"
tr -d '\r' < "$pins" > "$dir/pins"
verify_asset "$dir/pins" "$f" "$dir/$f"
if [ "${f##*.}" = zip ]; then
    7z x -y -o"$dir/x" "$dir/$f" >/dev/null
    mv "$dir"/x/*.exe "$dir/mihomo.exe"
    echo "MIHOMO_BIN_NEW=$(cygpath -w "$dir/mihomo.exe")"
else
    gunzip -c "$dir/$f" > "$dir/mihomo" && chmod +x "$dir/mihomo"
    echo "MIHOMO_BIN_NEW=$dir/mihomo"
fi
