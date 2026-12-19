#!/bin/bash
# DNS 覆写开关：在 config/dns/off.yaml（出厂默认）和 on.yaml（防 DNS 泄露）之间切换。
#   off = 全部域名用国内公共 DNS 解析，最快；境外域名的查询会被国内 DNS 看到
#   on  = 所有域名一律用境外 DoH 解析，查询经「美国组」隧道发出；同时把 tun.strict-route 设为 true
# 一次切换同时改 dns: 段和 tun.strict-route，再走和 apply-config 一样的流程（校验 → 快照 → 重启 → 失败自动退回）。
# 校验没过就恢复切换前的原文，什么都不动。
# 用法：dns-override.command on|off|toggle|get [--no-restart]
#   get 只查看；--no-restart 只改文件、不重启（都不需要管理员），之后运行 apply-config.command 生效
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
STATE='get'
NO_RESTART=0
for a in "$@"; do
    case "$a" in
        on|off|toggle|get) STATE="$a" ;;
        --no-restart) NO_RESTART=1 ;;
        --no-pause) NO_PAUSE=1 ;;
        *) die "用法：dns-override.command on|off|toggle|get [--no-restart]" ;;
    esac
done

if [ "$STATE" = get ]; then
    [ -f "$CONFIG_FILE" ] || die '还没有 config/config.yaml，请先运行 prepare.command'
    dns_override_state "$CONFIG_FILE"
    exit 0
fi

[ "$NO_RESTART" = 1 ] || require_root "$@"
start_run_log "dns-override-$STATE"

[ -f "$CONFIG_FILE" ] || die '还没有 config/config.yaml，请先运行 prepare.command'
cur="$(dns_override_state "$CONFIG_FILE")"
target="$STATE"
if [ "$STATE" = toggle ]; then
    # 自定义内容按 strict-route 猜起点：开着严格路由多半是开过防泄露
    if [ "$cur" = on ] || { [ "$cur" = custom ] && [ "$(strict_route "$CONFIG_FILE")" = true ]; }; then target=off; else target=on; fi
fi
title "DNS 覆写：$(dns_state_name "$cur") → $(dns_state_name "$target")"
if [ "$target" = on ]; then
    info '开启后校园网门户等只能用内网 DNS 解析的域名会打不开，需要先登录校园网时请先关掉'
    info '国内网站可能被解析到较远的服务器而变慢；美国组两个节点都不可用时所有域名都会解析失败'
fi

work="$(mktemp -d)" || die '无法创建临时目录'
trap 'rm -rf "$work"; finish_run' EXIT
cp "$CONFIG_FILE" "$work/original.yaml"
render_dns_override "$CONFIG_FILE" "$target" > "$work/new.yaml" || die '改写失败，未做任何改动'
[ "$(dns_override_state "$work/new.yaml")" = "$target" ] || die '改写后核对不通过，未做任何改动'

changed=1
cmp -s "$work/new.yaml" "$CONFIG_FILE" && changed=0
if [ "$changed" = 0 ]; then
    ok "config.yaml 已经是「$(dns_state_name "$target")」方案"
else
    replace_config_file "$work/new.yaml" || die '写不进 config.yaml，未做任何改动'
    ok "已写入 config/dns/$target.yaml 的 dns: 段，tun.strict-route = $(strict_route "$CONFIG_FILE")"
    title '检查新配置'
    if ! test_mihomo_config; then
        print_test_output
        replace_config_file "$work/original.yaml"
        die '新方案没有通过检查，已恢复切换前的 config.yaml，内核继续使用原配置'
    fi
    ok '检查通过'
fi

if [ "$NO_RESTART" = 1 ]; then
    warn '按 --no-restart 只改了文件，没有重启内核；运行 apply-config.command 后才生效'
    exit 0
fi
if ! service_registered; then
    warn '守护进程还没注册：方案已写进 config.yaml，安装（install.command）后自动生效'
    exit 0
fi
if [ "$(service_state)" != running ]; then
    warn '内核现在没有运行：方案已写进 config.yaml，下次启动时生效'
    exit 0
fi

want=false; [ "$target" = on ] && want=true
if [ "$changed" = 0 ] && runtime_dns_state && [ "$RT_STRICT" = "$want" ]; then
    ok '内核已按这个方案运行，无需重启'
    exit 0
fi

# dns: 段和 strict-route 都只在内核启动时读取，所以要重启
/bin/bash "$SCRIPT_DIR/apply-config.sh" --no-pause || die '应用没有成功（见上面 apply-config 的输出）'

title '核对运行状态'
if ! runtime_dns_state; then
    warn '读不到内核运行状态（内核没在运行？），配置已保存，启动后生效'
    exit 0
fi
if [ "$RT_TUN" = true ]; then ok 'TUN 已开启'; else warn 'TUN 没有开启，DNS 覆写只对走代理端口的程序有效'; fi
if [ "$RT_STRICT" = "$want" ]; then ok "运行中 tun.strict-route = $RT_STRICT"
else fail "运行中 tun.strict-route = ${RT_STRICT}，应为 ${want}；可能有别的代理软件占用了面板端口"; fi
if [ "$target" = on ]; then
    if j="$(api_get '/dns/query?name=www.cloudflare.com&type=A' 12)" && \
       ans="$(jxa '(JSON.parse(argv[0]).Answer || []).filter(function (a) { return a.type === 1; }).map(function (a) { return a.data; }).join(", ")' "$j")" && \
       [ -n "$ans" ]; then
        ok "经美国组解析 www.cloudflare.com → $ans"
    else
        warn '解析测试没有拿到结果：美国组节点可能不可用，此时所有域名都会解析失败'
    fi
    info '浏览器自带的「安全 DNS」(DoH) 走 443 端口，内核拦不住，想彻底不泄露请在浏览器设置里关掉'
fi
