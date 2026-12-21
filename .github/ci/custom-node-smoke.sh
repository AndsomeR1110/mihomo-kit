#!/bin/bash
# CI 专用（守护进程运行中、普通用户）：自建节点和导入都靠热加载生效，不重启、不要 sudo。
# 节点地址是文档保留网段（RFC 5737），连不上没关系：只验证内核收下了配置、前置（dialer-proxy）写对了。
set -euxo pipefail
cd "$(dirname "$0")/../.."
SECRET="$(sed -n 's/^secret: *"\{0,1\}\([0-9a-f]*\).*/\1/p' config/config.yaml)"
api() { curl -s --noproxy '*' -H "Authorization: Bearer $SECRET" "http://127.0.0.1:9097$1"; }
pid_before="$(pgrep -x mihomo | head -1)"

cat > "$RUNNER_TEMP/nodes.json" <<'JSON'
{"nodes":[
 {"name":"家宽落地","type":"socks5","server":"192.0.2.50","port":1080,"username":"u","password":"p","dialer":"香港组"},
 {"name":"自己的 VPS","type":"vless","server":"192.0.2.51","port":443,"uuid":"00000000-0000-4000-8000-000000000009",
  "sni":"www.example.com","realityKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","realityShortId":"0123abcd","flow":"xtls-rprx-vision"},
 {"name":"WG","type":"wireguard","server":"192.0.2.52","port":51820,"wgPrivateKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","wgPublicKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","wgIp":"10.0.0.2"}
]}
JSON
bash macos/scripts/custom-node.sh --json-file "$RUNNER_TEMP/nodes.json" --no-pause | tee "$RUNNER_TEMP/custom.out"
grep -q '已生效（内核热加载' "$RUNNER_TEMP/custom.out"
test "$(pgrep -x mihomo | head -1)" = "$pid_before"          # 没有重启
api /providers/proxies/custom | jq -e '[.proxies[].name] == ["家宽落地","自己的 VPS","WG"]'
grep -q '"dialer-proxy":"香港组"' config/private/custom.yaml
grep -F "exclude-filter: '^(?:家宽落地)\$'" config/config.yaml | grep -q '防止绕圈'   # 前置分组里排除带前置的节点，否则内核绕圈崩溃
api "/proxies/$(printf '全部节点' | jq -sRr @uri)" | jq -e '.all | index("家宽落地") != null'
bash macos/scripts/custom-node.sh --list --no-pause | grep -q '家宽落地 · socks5 · 192.0.2.50:1080 · 经「香港组」'
! grep -q '"password":"p"' logs/scripts/custom-node-*.log || exit 1

# 错误的输入：不改任何文件
cp config/config.yaml "$RUNNER_TEMP/before.yaml"
printf '{"nodes":[{"name":"香港组","type":"ss","server":"bad host","port":0}]}' > "$RUNNER_TEMP/bad.json"
if bash macos/scripts/custom-node.sh --json-file "$RUNNER_TEMP/bad.json" --no-pause; then exit 1; fi
cmp config/config.yaml "$RUNNER_TEMP/before.yaml"

# 删一台，再全删：导入源跟着消失
bash macos/scripts/custom-node.sh --remove WG --no-pause
api /providers/proxies/custom | jq -e '.proxies | length == 2'
printf '{"nodes":[]}' > "$RUNNER_TEMP/none.json"
bash macos/scripts/custom-node.sh --json-file "$RUNNER_TEMP/none.json" --no-pause
test ! -e config/private/custom.yaml
! grep -qx '  custom:' config/config.yaml || exit 1

# 导入：内核运行中也不要 sudo，热加载
bash macos/scripts/import.sh --text 'trojan://pw@192.0.2.60:443?sni=t.example.com#US-hot' --yes --no-pause | tee "$RUNNER_TEMP/imp.out"
grep -q '内核已热加载新配置' "$RUNNER_TEMP/imp.out"
test "$(pgrep -x mihomo | head -1)" = "$pid_before"
api /providers/proxies/links | jq -e '[.proxies[].name] | index("US-hot") != null'
bash macos/scripts/import.sh --clear --yes --no-pause
echo "custom-node smoke passed"
