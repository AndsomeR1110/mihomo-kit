#!/bin/bash
# CI：验证「导入源」这条路在真实内核上走得通——分享链接、base64 订阅内容原样放进 file provider，由内核自己解析；
# Clash 节点配置单独一个 provider；nodes.yaml / infra-direct.yaml 换成空文件也能启动；地区组按名字归类。
# 在临时目录里跑一份内核（另一组端口、关 TUN），不碰 runner 的网络，也不影响后面的守护进程测试。
set -eu
cd "$(dirname "$0")/../.."
KIT=$PWD
T="$(mktemp -d)"
PID=''
cleanup() { if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; fi; rm -rf "$T"; }
trap cleanup EXIT
cp -R config/. "$T/"
P="$T/private"

b64() { printf '%s' "$1" | base64 | tr -d '\n'; }

vmess="vmess://$(b64 '{"v":"2","ps":"🇺🇸 美国 02","add":"192.0.2.3","port":"443","id":"00000000-0000-4000-8000-000000000002","aid":"0","scy":"auto","net":"ws","type":"none","host":"a.example.com","path":"/ws","tls":"tls","sni":"a.example.com"}')"
{
    echo '# 导入的分享链接'
    echo 'vless://00000000-0000-4000-8000-000000000001@192.0.2.1:443?encryption=none&security=reality&sni=www.example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0123abcd&type=tcp&flow=xtls-rprx-vision#%F0%9F%87%AD%F0%9F%87%B0%20%E9%A6%99%E6%B8%AF%2001'
    echo 'trojan://pw@192.0.2.2:443?sni=b.example.com#US-01'
    echo "$vmess"
    echo 'ss://YWVzLTI1Ni1nY206cGFzcw@192.0.2.4:8388#SS%2001'
    echo 'hysteria2://pw@192.0.2.5:443?sni=c.example.com#HY2%2001'
    echo 'tuic://00000000-0000-4000-8000-000000000003:pw@192.0.2.6:443?congestion_control=bbr&alpn=h3&sni=d.example.com#TUIC%2001'
    echo 'anytls://pw@192.0.2.7:443?sni=e.example.com#ANYTLS%2001'
    echo 'socks5://user:pass@192.0.2.8:1080#SOCKS%2001'
} > "$P/links.txt"
b64 "$(printf '%s\n' 'trojan://pw@192.0.2.9:443?sni=f.example.com#Hong%20Kong%20B64' 'ss://YWVzLTI1Ni1nY206cGFzcw@192.0.2.10:8388#JP%20B64')" > "$P/sub-0a1b2c3d.cache"
printf 'proxies:\n  - {name: WG 01, type: wireguard, server: 192.0.2.11, port: 51820, ip: 172.16.0.2, private-key: %s, public-key: %s, udp: true}\n' \
    "$(printf 'A%.0s' $(seq 43))=" "$(printf 'A%.0s' $(seq 43))=" > "$P/import-0a1b2c3d.yaml"
printf '# 没有自建 VPS\npayload: []\n' > "$P/infra-direct.yaml"
printf '# 节点来自导入\nproxies: []\n' > "$P/nodes.yaml"

hc='    health-check: { enable: true, url: https://www.gstatic.com/generate_204, interval: 600, timeout: 5000, lazy: true }'
printf '  links:\n    type: file\n    path: ./private/links.txt\n%s\n  sub-0a1b2c3d:\n    type: file\n    path: ./private/sub-0a1b2c3d.cache\n%s\n  import-0a1b2c3d:\n    type: file\n    path: ./private/import-0a1b2c3d.yaml\n%s\n' \
    "$hc" "$hc" "$hc" > "$T/block.txt"
# BSD awk 的 -v 不能带换行，用 sed 的 r 命令把整段插到开始标记后面
sed -e "/^  # >>> imported-providers >>>\$/r $T/block.txt" "$T/config.yaml" > "$T/c.yaml"
grep -q '^  links:$' "$T/c.yaml"
sed -e 's/^mixed-port: .*/mixed-port: 17897/' -e 's/^external-controller: .*/external-controller: 127.0.0.1:19097/' \
    -e '/^tun:/,/^[^ ]/ s/^  enable: true/  enable: false/' "$T/c.yaml" > "$T/config.yaml"
SECRET="$(sed -n 's/^secret: *"\{0,1\}\([0-9a-f]*\).*/\1/p' "$T/config.yaml")"

"$KIT/bin/mihomo" -d "$T" -f "$T/config.yaml" > "$T/core.log" 2>&1 &
PID=$!
api() { curl -s -m 3 --noproxy '*' -H "Authorization: Bearer $SECRET" "http://127.0.0.1:19097$1"; }
for _ in $(seq 1 40); do api /version >/dev/null && break; sleep 0.5; done
api /version | jq -e .version
# provider 在内核启动后加载，等它们出现
for _ in $(seq 1 20); do [ "$(api /providers/proxies/links | jq '.proxies | length' 2>/dev/null || echo 0)" -gt 0 ] && break; sleep 0.5; done

names() { api "/providers/proxies/$1" | jq -r '.proxies[].name' | LC_ALL=C sort | tr '\n' '|'; }
types() { api "/providers/proxies/$1" | jq -r '.proxies[].type' | LC_ALL=C sort -u | tr '\n' ' '; }
echo "links: $(names links)"; echo "types: $(types links)"
test "$(api /providers/proxies/links | jq '.proxies | length')" -eq 8 || { cat "$T/core.log"; exit 1; }
for t in Vless Trojan Vmess Shadowsocks Hysteria2 Tuic AnyTLS Socks5; do types links | grep -qw "$t" || { echo "缺少 $t"; exit 1; }; done
test "$(names sub-0a1b2c3d)" = 'Hong Kong B64|JP B64|'
test "$(names import-0a1b2c3d)" = 'WG 01|'

group() { api "/proxies/$(printf '%s' "$1" | jq -sRr @uri)" | jq -r '.all[]' | LC_ALL=C sort | tr '\n' '|'; }
echo "香港组: $(group 香港组)"; echo "美国组: $(group 美国组)"
test "$(group 香港组)" = 'Hong Kong B64|🇭🇰 香港 01|'
test "$(group 美国组)" = 'US-01|🇺🇸 美国 02|'
test "$(api "/proxies/$(printf '全部节点' | jq -sRr @uri)" | jq '.all | length')" -eq 11
api "/proxies/$(printf '默认出口' | jq -sRr @uri)" | jq -e '.all == ["香港组","美国组","全部节点","自动选择","DIRECT"]'
echo '导入源：内核加载通过'
