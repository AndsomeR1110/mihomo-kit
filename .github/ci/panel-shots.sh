#!/bin/bash
# CI 专用：真实内核 + 最新 zashboard + 套件外观，用无头 Chrome 截图，改面板主题时对着看。
# 用法：panel-shots.sh <panel-branding.ps1 的路径> <图片目录>
# 节点都是 type: direct 的假节点（只是名字像），流量是 runner 自己访问几个公开网站。
set -eu
SRC="$(realpath "$1")"; OUT="$2"
cd "$(dirname "$0")/../.."
KIT=$PWD
mkdir -p "$OUT"; OUT="$(realpath "$OUT")"
T="$(mktemp -d)"
PIDS=''
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null || true; done; sleep 1; rm -rf "$T" 2>/dev/null || true; }
trap cleanup EXIT

curl -fsSL --retry 3 https://github.com/MetaCubeX/mihomo/releases/download/v1.19.32/mihomo-linux-amd64-v1.19.32.gz | gunzip > "$T/mihomo"
chmod +x "$T/mihomo"
curl -fsSL --retry 3 -o "$T/ui.zip" https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip
unzip -q "$T/ui.zip" -d "$T/x"
mkdir -p "$T/c"; mv "$T/x/dist" "$T/c/ui"
awk '/^# >>> kit-preset\.js >>>/{f=1; next} /^# <<< kit-preset\.js <<</{f=0} f' "$SRC" | sed -e '1d' -e '$d' | tr -d '\r' > "$T/c/ui/kit-preset.js"
perl -0pi -e 's{(<meta\s+charset="?utf-8"?\s*/?>)}{$1\n<script src="./kit-preset.js"></script>}i; s{<title>[^<]*</title>}{<title>mihomo 面板</title>}i' "$T/c/ui/index.html"
cp "$KIT/panel-icon.svg" "$T/c/ui/favicon.svg"

names='🇭🇰 香港 01|🇭🇰 香港 02|🇺🇸 美国 01|🇺🇸 美国 02|🇯🇵 日本 01|🇸🇬 新加坡 01|家宽落地|自己的 VPS'
{
    printf 'mixed-port: 17890\nmode: rule\nlog-level: info\nexternal-controller: 127.0.0.1:19097\nsecret: shot\nexternal-ui: ui\ngeodata-mode: false\nproxies:\n'
    echo "$names" | tr '|' '\n' | sed 's/.*/  - { name: "&", type: direct, udp: true }/'
    printf 'proxy-groups:\n'
    printf '  - { name: 默认出口, type: select, proxies: [香港组, 美国组, 自动选择, 全部节点, DIRECT] }\n'
    printf '  - { name: AI, type: select, proxies: [美国组, 香港组] }\n'
    printf '  - { name: 香港组, type: select, proxies: ["🇭🇰 香港 01", "🇭🇰 香港 02"] }\n'
    printf '  - { name: 美国组, type: select, proxies: ["🇺🇸 美国 01", "🇺🇸 美国 02"] }\n'
    printf '  - { name: 自动选择, type: url-test, include-all-proxies: true, url: "https://www.gstatic.com/generate_204", interval: 300 }\n'
    printf '  - { name: 全部节点, type: select, include-all-proxies: true }\n'
    printf 'rules:\n  - DOMAIN-SUFFIX,anthropic.com,AI\n  - DOMAIN-SUFFIX,github.com,美国组\n  - DOMAIN-SUFFIX,example.com,DIRECT\n  - MATCH,默认出口\n'
} > "$T/c/config.yaml"
"$T/mihomo" -d "$T/c" > "$T/core.log" 2>&1 & PIDS="$!"
for _ in $(seq 40); do curl -s -H 'Authorization: Bearer shot' http://127.0.0.1:19097/version && break; sleep 0.5; done
for g in 默认出口 AI 香港组 美国组 全部节点; do
    curl -s -m 12 -H 'Authorization: Bearer shot' "http://127.0.0.1:19097/group/$(jq -rn --arg g "$g" '$g|@uri')/delay?timeout=5000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204" >/dev/null || true
done
# 一直有点流量，概览和连接页才有东西看
( while :; do for u in https://github.com https://www.wikipedia.org https://example.com https://www.gstatic.com/generate_204 https://nodejs.org/dist/index.json; do
    curl -s -m 20 --limit-rate 60k -x http://127.0.0.1:17890 -o /dev/null "$u" & sleep 0.6; done; sleep 1; done ) 2>/dev/null & PIDS="$PIDS $!"
google-chrome --headless=new --no-sandbox --hide-scrollbars --lang=zh-CN --remote-debugging-port=19222 --user-data-dir="$T/chrome" about:blank >/dev/null 2>&1 & PIDS="$PIDS $!"
node "$KIT/.github/ci/panel-shots.js" "$OUT"
