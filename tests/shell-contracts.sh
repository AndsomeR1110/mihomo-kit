#!/bin/bash
# 不装服务、不联网的 shell 侧检查（macOS CI 与 Linux 都能跑）：下载摘要清单与校验函数。
set -u
cd "$(dirname "$0")/.."
# shellcheck source=../scripts/verify-asset.sh
. scripts/verify-asset.sh
M=scripts/trusted-assets.sha256
pass=0; failn=0
check() { if eval "$2"; then pass=$((pass + 1)); echo "  [PASS] $1"; else failn=$((failn + 1)); echo "  [FAIL] $1"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf 'hello\n' > "$T/a"
h="$(sha256_of "$T/a")"; h="${h%% *}"
printf '# comment\n%s  good-name\n%s  dup\n%s  dup\nnot-a-hash  bad-hex\n' "$h" "$h" "$h" > "$T/m"
check 'verify_asset 摘要一致时通过'          'verify_asset "$T/m" good-name "$T/a"'
check 'verify_asset 清单里没有这一项时失败'    '! verify_asset "$T/m" missing "$T/a" 2>/dev/null'
check 'verify_asset 同名多行时失败'           '! verify_asset "$T/m" dup "$T/a" 2>/dev/null'
check 'verify_asset 摘要格式不对时失败'        '! verify_asset "$T/m" bad-hex "$T/a" 2>/dev/null'
printf 'tampered\n' > "$T/b"
check 'verify_asset 内容被改时失败'           '! verify_asset "$T/m" good-name "$T/b" 2>/dev/null'
ln -s "$T/a" "$T/link"
check 'verify_asset 拒绝符号链接'             '! verify_asset "$T/m" good-name "$T/link" 2>/dev/null'
check 'verify_asset 文件不存在时失败'          '! verify_asset "$T/m" good-name "$T/nope" 2>/dev/null'

# 清单每行格式正确且名字不重复
check '清单每行都是 64 位小写十六进制 + 两个空格 + 名字' \
    '! grep -v "^#" "$M" | grep -v "^$" | grep -vqE "^[0-9a-f]{64}  [A-Za-z0-9._-]+$"'
check '清单名字不重复' '[ -z "$(grep -v "^#" "$M" | awk "{print \$2}" | sort | uniq -d)" ]'

# 脚本里的内核版本必须在清单里有对应摘要
wver="$(grep -oE 'mihomo/releases/download/v[0-9.]+' scripts/prepare.ps1 | head -1 | sed 's#.*/v##')"
mver="$(sed -n "s/^KERNEL_VER='v\([0-9.]*\)'.*/\1/p" macos/scripts/prepare.sh)"
check "Windows 内核 v$wver 有压缩包摘要" 'grep -qE "  mihomo-windows-amd64-v$wver\.zip$" "$M"'
for a in amd64 arm64; do
    check "macOS 内核 v$mver $a 有压缩包与解压后摘要" \
        'grep -qE "  mihomo-darwin-$a-v$mver\.gz$" "$M" && grep -qE "  mihomo-darwin-$a$" "$M"'
done

# common.ps1 里写死的 Windows 摘要必须与清单一致
for n in "mihomo-windows-amd64-v$wver.zip" mihomo-windows-amd64.exe WinSW-x64.exe; do
    want="$(awk -v n="$n" '$2 == n { print $1 }' "$M")"
    check "common.ps1 的 $n 摘要与清单一致" \
        '[ -n "$want" ] && grep -qF "'"'"'$n'"'"'" scripts/common.ps1 && grep -F "'"'"'$n'"'"'" scripts/common.ps1 | grep -qF "$want"'
done

# 配置摘要只输出白名单项，密钥、订阅地址、服务器地址和非法取值都不能出现
cat > "$T/cfg.yaml" <<'YAML'
mixed-port: 7890
allow-lan: "false"
ipv6: true
mode: rule # comment
log-level: verbose
secret: "S3CRET-TOKEN"
secret: S3CRETTOKEN
external-controller: 10.9.8.7:9097
proxy-providers:
  sub:
    url: "https://sub.invalid/x?token=SUB-TOKEN"
mixed-port: 1111
tcp-concurrent: yes
YAML
summary="$(bash -c '. macos/scripts/common.sh; shareable_config "$1"' _ "$T/cfg.yaml")"
check '配置摘要包含白名单里的合法项' 'printf "%s\n" "$summary" | grep -qx "mixed-port: 7890" && printf "%s\n" "$summary" | grep -qx "allow-lan: false" && printf "%s\n" "$summary" | grep -qx "ipv6: true" && printf "%s\n" "$summary" | grep -qx "mode: rule"'
check '配置摘要不含密钥、订阅、服务器地址' '! printf "%s\n" "$summary" | grep -qE "S3CRET|SUB-TOKEN|sub\.invalid|10\.9\.8\.7|secret|url"'
check '配置摘要丢掉非法取值和重复键' '! printf "%s\n" "$summary" | grep -qE "verbose|1111|tcp-concurrent"'

# DNS 覆写：出厂模板就是 off 方案；on/off 来回切换后与模板逐字节一致；老配置（没有标记）也能切换
dns() { bash -c '. macos/scripts/common.sh; "$@"' _ "$@"; }
cp config/config.template.yaml "$T/tpl.yaml"
check '出厂模板的 DNS 覆写状态是 off'           '[ "$(dns dns_override_state "$T/tpl.yaml")" = off ]'
dns render_dns_override "$T/tpl.yaml" on > "$T/on.yaml"
check '切到 on 后状态为 on、strict-route 为 true' '[ "$(dns dns_override_state "$T/on.yaml")" = on ] && [ "$(dns strict_route "$T/on.yaml")" = true ]'
check 'on 配置里的 dns 段来自 on.yaml'            'grep -qF "https://1.1.1.1/dns-query#美国组" "$T/on.yaml" && ! grep -qF "https://223.5.5.5/dns-query" "$T/on.yaml"'
dns render_dns_override "$T/on.yaml" off > "$T/off.yaml"
check '切回 off 后与模板逐字节一致'               'cmp -s "$T/off.yaml" "$T/tpl.yaml"'
grep -vxF '# >>> dns-override >>>' "$T/tpl.yaml" | grep -vxF '# <<< dns-override <<<' > "$T/legacy.yaml"
dns render_dns_override "$T/legacy.yaml" on > "$T/legacy-on.yaml"
check '没有标记的老配置也能切到 on，并补上标记'      '[ "$(dns dns_override_state "$T/legacy-on.yaml")" = on ] && [ "$(grep -cxF "# >>> dns-override >>>" "$T/legacy-on.yaml")" = 1 ]'
check '老配置切换后其余内容不变'                   'diff <(dns render_dns_override "$T/legacy-on.yaml" off) "$T/tpl.yaml" >/dev/null'
sed 's/^  strict-route: false.*$/  strict-route: true/' "$T/tpl.yaml" > "$T/mixed.yaml"
check 'dns 段与 strict-route 不配套时判为 custom' '[ "$(dns dns_override_state "$T/mixed.yaml")" = custom ]'
check '代理模式改写只动 mode: 一行'                '[ "$(diff "$T/tpl.yaml" <(dns render_proxy_mode "$T/tpl.yaml" global) | grep -c "^[<>]")" = 2 ] && dns render_proxy_mode "$T/tpl.yaml" global | grep -qx "mode: global"'

echo "== shell contracts: $pass passed, $failn failed"
[ "$failn" -eq 0 ]
