#!/usr/bin/env bash
# 打包发布文件（GitHub Actions 与本地均可运行）：
#   dist/mihomo-kit-<ver>-offline.zip  离线完整包：已内置内核 / WinSW / 面板 / 规则集，解压即装
#   dist/mihomo-kit-<ver>-lite.zip     精简包：只有脚本，首次 install.cmd 时联网下载
#   dist/SHA256SUMS.txt
#   dist/update.json  签过名的更新说明，装好的套件靠它发现并核对新版（设了 KIT_SIGNING_KEY 才生成，见 docs/RELEASE.md）
# 两个 zip 里都带着编译好的本机助手（bin/kit*，源码在 kit/，需要 Go）。
# 选项：--lite 只打精简包；--ci 自动检查用，允许拿临时私钥签名（正式发版绝不能带）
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

LITE=''; CI_KEY=''
for a in "$@"; do
    case "$a" in --lite) LITE=1 ;; --ci) CI_KEY=1 ;; *) echo "不认识的选项：$a"; exit 1 ;; esac
done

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
    if [ -z "$CI_KEY" ] && [ -f kit/release-key.pub ] && [ "$(tr -d ' \r\n' < kit/release-key.pub)" != "$KEY" ]; then
        echo "::error::KIT_SIGNING_KEY 和已经发布过的公钥（kit/release-key.pub）对不上，用它发版会让所有老用户收不到更新"; exit 1
    fi
elif [ -f kit/release-key.pub ]; then
    # 没有私钥（拉取请求里的试装包）：认正式的公钥，装了试装包的人以后照样收得到正式更新，只是不生成 update.json
    KEY="$(tr -d ' \r\n' < kit/release-key.pub)"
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

if [ -n "${KIT_SIGNING_KEY:-}" ]; then
    awk -v v="$VER" '$0 ~ "^## "v"( |$)" {f=1; next} /^## / {f=0} f' CHANGELOG.md > "$WORK/notes.md"
    ( cd kit && go run . __sign "$DIST/mihomo-kit-$VER-lite.zip" "$VER" "$(date -u +%F)" "$WORK/notes.md" "$DIST/update.json" "$KERNEL_VER" "$MANIFEST" )
fi
[ -n "$LITE" ] && { rm -rf "$WORK"; ls -l "$DIST"; exit 0; }   # 自动检查用：只打精简包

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
# 发布包里没有版本文件：从跳转地址里取，更新中心靠它知道现在是哪一版
UI_VER="$(curl -fsSI --retry 3 "${UI_URL%%/latest/*}/latest" | sed -n 's#^[Ll]ocation:.*/tag/\(v[0-9.]*\).*#\1#p' | tr -d '\r')" || UI_VER=''
[ -z "$UI_VER" ] || echo "$UI_VER" > "$STAGE/config/ui/.kit-version"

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
