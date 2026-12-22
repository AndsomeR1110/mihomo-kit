#!/usr/bin/env bash
# 打包发布文件（GitHub Actions 与本地均可运行）：
#   dist/mihomo-kit-<ver>-offline.zip  离线完整包：已内置内核 / WinSW / 面板 / 规则集，解压即装
#   dist/mihomo-kit-<ver>-lite.zip     精简包：只有脚本，首次 install.cmd 时联网下载
#   dist/SHA256SUMS.txt
#   dist/update.json  签过名的更新说明，装好的套件靠它发现并核对新版（设了 KIT_SIGNING_KEY 才生成，见 docs/RELEASE.md）
# 两个 zip 里都带着编译好的本机助手（bin/kit*，源码在 kit/，需要 Go）。
# 下载地址与 scripts/prepare.ps1 保持一致（改版本时两边一起改）。
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT=$PWD
# shellcheck source=../../scripts/verify-asset.sh
. "$ROOT/scripts/verify-asset.sh"
MANIFEST="$ROOT/scripts/trusted-assets.sha256"
VER=$(tr -d ' \r\n' < VERSION)
KERNEL_VER=$(grep -oE "mihomo/releases/download/v[0-9.]+" scripts/prepare.ps1 | head -1 | sed 's#.*/v##')
WINSW_URL=$(grep -oE "https://github.com/winsw/[^']+" scripts/prepare.ps1 | head -1)
UI_URL='https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip'
RULE_BASE='https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo'

DIST=$ROOT/dist; WORK=$(mktemp -d)
rm -rf "$DIST"; mkdir -p "$DIST"
dl() { curl -fsSL --retry 3 --connect-timeout 15 -o "$2" "$1"; }

# 1) 套件文件：只取 git 跟踪的内容（不含 .github）
STAGE=$WORK/mihomo-kit
mkdir -p "$STAGE"
git archive --format=tar HEAD | tar -x -C "$STAGE"
rm -rf "$STAGE/.github"
# .cmd 统一 CRLF，避免个别环境下批处理解析异常
find "$STAGE" -name '*.cmd' -exec sed -i 's/\r$//; s/$/\r/' {} +

# 本机助手：同一份源码编译 4 个。公钥由签名私钥算出来编进程序，以后只认这把私钥签的更新
KEY=''
if [ -n "${KIT_SIGNING_KEY:-}" ]; then
    KEY="$(cd kit && go run . __sign pub)"
    # 发过第一版后把公钥存进 kit/release-key.pub：私钥要是换错了，这里就拦下来，不然老用户会永远收不到更新
    if [ -f kit/release-key.pub ] && [ "$(tr -d ' \r\n' < kit/release-key.pub)" != "$KEY" ]; then
        echo "::error::KIT_SIGNING_KEY 和已经发布过的公钥（kit/release-key.pub）对不上，用它发版会让所有老用户收不到更新"; exit 1
    fi
fi
build_kit() {
    ( cd "$ROOT/kit" && CGO_ENABLED=0 GOOS="$1" GOARCH="$2" go build -trimpath \
        -ldflags "-s -w -X main.buildVersion=$VER -X main.updateKey=$KEY ${4:-}" -o "$STAGE/bin/$3" . )
}
mkdir -p "$STAGE/bin"
build_kit windows amd64 kit.exe
build_kit windows amd64 mihomo-kit.exe -H=windowsgui
build_kit darwin arm64 kit-darwin-arm64
build_kit darwin amd64 kit-darwin-amd64

( cd "$WORK" && zip -qr9 "$DIST/mihomo-kit-$VER-lite.zip" mihomo-kit )

if [ -n "$KEY" ]; then
    awk -v v="$VER" '$0 ~ "^## "v"( |$)" {f=1; next} /^## / {f=0} f' CHANGELOG.md > "$WORK/notes.md"
    ( cd kit && go run . __sign "$DIST/mihomo-kit-$VER-lite.zip" "$VER" "$(date -u +%F)" "$WORK/notes.md" "$DIST/update.json" )
fi
[ "${1:-}" = --lite ] && { rm -rf "$WORK"; ls -l "$DIST"; exit 0; }   # 自动检查用：只打精简包

# 2) 离线包：补齐二进制与规则集
dl "https://github.com/MetaCubeX/mihomo/releases/download/v$KERNEL_VER/mihomo-windows-amd64-v$KERNEL_VER.zip" "$WORK/kernel.zip"
verify_asset "$MANIFEST" "mihomo-windows-amd64-v$KERNEL_VER.zip" "$WORK/kernel.zip"
unzip -qo "$WORK/kernel.zip" -d "$WORK/kernel"
mkdir -p "$STAGE/bin"
verify_asset "$MANIFEST" mihomo-windows-amd64.exe "$WORK/kernel/mihomo-windows-amd64.exe"
cp "$WORK/kernel/mihomo-windows-amd64.exe" "$STAGE/bin/mihomo.exe"
dl "$WINSW_URL" "$STAGE/bin/mihomo-service.exe"
verify_asset "$MANIFEST" WinSW-x64.exe "$STAGE/bin/mihomo-service.exe"

dl "$UI_URL" "$WORK/ui.zip"
unzip -qo "$WORK/ui.zip" -d "$WORK/ui"
UI_SRC=$WORK/ui; [ -d "$WORK/ui/dist" ] && UI_SRC=$WORK/ui/dist
mkdir -p "$STAGE/config/ui"; cp -r "$UI_SRC"/. "$STAGE/config/ui/"
test -f "$STAGE/config/ui/index.html"

RS=$STAGE/config/ruleset; mkdir -p "$RS"
dl "$RULE_BASE/geosite/private.mrs"            "$RS/private-domain.mrs"
dl "$RULE_BASE/geosite/anthropic.mrs"          "$RS/anthropic.mrs"
dl "$RULE_BASE/geosite/category-ai-!cn.mrs"    "$RS/ai.mrs"
dl "$RULE_BASE/geosite/cn.mrs"                 "$RS/cn-domain.mrs"
dl "$RULE_BASE/geosite/geolocation-!cn.mrs"    "$RS/global-domain.mrs"
dl "$RULE_BASE/geoip/cn.mrs"                   "$RS/cn-ip.mrs"

( cd "$WORK" && zip -qr9 "$DIST/mihomo-kit-$VER-offline.zip" mihomo-kit )

( cd "$DIST" && sha256sum *.zip > SHA256SUMS.txt )
rm -rf "$WORK"
echo "kernel v$KERNEL_VER"; ls -l "$DIST"; cat "$DIST/SHA256SUMS.txt"
