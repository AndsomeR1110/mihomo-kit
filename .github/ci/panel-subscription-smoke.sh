#!/bin/bash
# CI：模拟 node-console 面板发的订阅（Clash YAML，响应头带 subscription-userinfo / profile-update-interval /
# profile-web-page-url / profile-title），验证 macOS 导入把面板设的更新间隔写进 provider、存下成员页；
# 真实内核读到流量和到期（subscriptionInfo），PUT /providers/proxies/<名字> 会马上重新拉订阅；链式线路（dialer-proxy）能加载。
set -eu
cd "$(dirname "$0")/../.."
KIT=$PWD
T="$(mktemp -d)"
SRV=''; PID=''
cp config/config.yaml "$T/cfg.bak"
cp -R config/private "$T/priv.bak"
cleanup() {
    if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; fi
    if [ -n "$SRV" ]; then kill "$SRV" 2>/dev/null || true; fi
    cp "$T/cfg.bak" "$KIT/config/config.yaml"
    rm -rf "$KIT/config/private" && cp -R "$T/priv.bak" "$KIT/config/private"
    rm -rf "$T"
}
trap cleanup EXIT

PORT=18089
EXPIRE=$(( $(date +%s) + 24 * 86400 ))
cat > "$T/panel.py" <<'PY'
import base64, http.server, sys
port, expire, hits = int(sys.argv[1]), sys.argv[2], sys.argv[3]
BODY = """proxies:
  - {name: "🇺🇸 洛杉矶 Reality", type: vless, server: 192.0.2.21, port: 443, uuid: 00000000-0000-4000-8000-000000000021, network: tcp, tls: true, udp: true, flow: xtls-rprx-vision, servername: www.example.com, client-fingerprint: chrome, reality-opts: {public-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA, short-id: 0123abcd}}
  - {name: "🇺🇸 洛杉矶 Hysteria2", type: hysteria2, server: 192.0.2.22, port: 443, password: pw, sni: h.example.com}
  - {name: "🇺🇸 洛杉矶 AnyTLS", type: anytls, server: 192.0.2.23, port: 443, password: pw, sni: a.example.com}
  - {name: "🇭🇰 香港 家宽落地", type: socks5, server: 192.0.2.24, port: 1080, dialer-proxy: "🇺🇸 洛杉矶 Reality"}
proxy-groups:
  - {name: 节点选择, type: select, proxies: ["🇺🇸 洛杉矶 Reality", "🇺🇸 洛杉矶 Hysteria2", "🇺🇸 洛杉矶 AnyTLS", "🇭🇰 香港 家宽落地"]}
rules:
  - MATCH,节点选择
""".encode()
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if not self.path.startswith('/sub/tok-abcdefabcdef'):
            self.send_response(404); self.end_headers(); return
        with open(hits, 'a') as f: f.write('x')
        self.send_response(200)
        self.send_header('Content-Type', 'text/yaml; charset=utf-8')
        self.send_header('Subscription-Userinfo', 'upload=12300000000; download=0; total=100000000000; expire=' + expire)
        self.send_header('profile-update-interval', '12')
        self.send_header('profile-title', 'base64:' + base64.b64encode('安然的节点'.encode()).decode())
        self.send_header('profile-web-page-url', 'https://panel.example.com/#/u/tok-abcdefabcdef')
        self.send_header('Content-Length', str(len(BODY)))
        self.end_headers()
        self.wfile.write(BODY)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
PY
: > "$T/hits"
python3 "$T/panel.py" "$PORT" "$EXPIRE" "$T/hits" &
SRV=$!
for _ in $(seq 1 20); do curl -s -o /dev/null "http://127.0.0.1:$PORT/sub/tok-abcdefabcdef.yaml" && break; sleep 0.3; done
URL="http://127.0.0.1:$PORT/sub/tok-abcdefabcdef.yaml"

# 1. 导入：面板设的 12 小时写进 provider，成员页 / 名称存进 meta
bash macos/scripts/import.sh --text "$URL" --yes --no-apply --no-pause | tee "$T/import.out"
NAME="$(osascript -l JavaScript macos/scripts/import-lib.js names "$KIT" | grep '^sub-')"
echo "provider: $NAME"
awk -v n="  $NAME:" '$0 == n { f = 1; next } f && /^  [^ ]/ { f = 0 } f' config/config.yaml | tee "$T/block"
grep -qx '    interval: 43200' "$T/block"
grep -q '安然的节点：按服务端设置每 12 小时自动更新' "$T/import.out"
grep -q '已用 12.3 GB / 共 100.0 GB，剩 87.7 GB' "$T/import.out"
grep -q '"web_page_url": "https://panel.example.com/#/u/tok-abcdefabcdef"' "config/private/$NAME.meta.json"
grep -q '"interval_sec": 43200' "config/private/$NAME.meta.json"
! grep -q 'tok-abcdefabcdef' logs/scripts/import-*.log || { echo '日志里不该有订阅令牌'; exit 1; }

# 2. 真实内核：subscriptionInfo、链式线路、立即更新
R="$T/run"; mkdir -p "$R"
cp -R config/. "$R/"
sed -e 's/^mixed-port: .*/mixed-port: 17898/' -e 's/^external-controller: .*/external-controller: 127.0.0.1:19098/' \
    -e '/^tun:/,/^[^ ]/ s/^  enable: true/  enable: false/' config/config.yaml > "$R/config.yaml"
SECRET="$(sed -n 's/^secret: *"\{0,1\}\([0-9a-f]*\).*/\1/p' "$R/config.yaml")"
"$KIT/bin/mihomo" -d "$R" -f "$R/config.yaml" > "$T/core.log" 2>&1 &
PID=$!
api() { curl -s -m 5 --noproxy '*' -H "Authorization: Bearer $SECRET" "$@"; }
for _ in $(seq 1 40); do api http://127.0.0.1:19098/version >/dev/null && break; sleep 0.5; done
for _ in $(seq 1 20); do [ "$(api "http://127.0.0.1:19098/providers/proxies/$NAME" | jq '.proxies | length' 2>/dev/null || echo 0)" -gt 0 ] && break; sleep 0.5; done
api "http://127.0.0.1:19098/providers/proxies/$NAME" > "$T/p.json"
jq '{subscriptionInfo, updatedAt, vehicleType, n: (.proxies | length)}' "$T/p.json"
test "$(jq '.proxies | length' "$T/p.json")" -eq 4 || { cat "$T/core.log"; exit 1; }
# 内核输出的字段名：托盘和菜单栏两种大小写都认，这里记下实际是哪种
jq -e '(.subscriptionInfo.Upload // .subscriptionInfo.upload) == 12300000000' "$T/p.json"
jq -e '(.subscriptionInfo.Total // .subscriptionInfo.total) == 100000000000' "$T/p.json"
jq -e --argjson e "$EXPIRE" '(.subscriptionInfo.Expire // .subscriptionInfo.expire) == $e' "$T/p.json"
jq -e '[.proxies[] | select(.name == "🇭🇰 香港 家宽落地")] | length == 1' "$T/p.json"
api http://127.0.0.1:19098/providers/proxies > "$T/all.json"
osascript -l JavaScript macos/scripts/import-lib.js usage "$KIT" "$T/all.json" | tee "$T/usage.out"
grep -q '^安然的节点	已用 12.3 GB / 共 100.0 GB，剩 87.7 GB，.* 到期（还有 2[34] 天）	https://panel.example.com/#/u/tok-abcdefabcdef$' "$T/usage.out"
before="$(wc -c < "$T/hits" | tr -d ' ')"
code="$(api -o /dev/null -w '%{http_code}' -X PUT "http://127.0.0.1:19098/providers/proxies/$NAME")"
after="$(wc -c < "$T/hits" | tr -d ' ')"
echo "PUT → ${code}，面板被拉取 ${before} → ${after} 次"
test "$code" = 204
test "$after" -gt "$before"
echo '面板订阅：更新间隔、流量 / 到期、成员页、立即更新都通过'
