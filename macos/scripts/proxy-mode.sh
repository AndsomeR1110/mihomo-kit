#!/bin/bash
# 代理模式：rule（规则分流，日常用这个）/ global（全部走「默认出口」）/ direct（全部直连，内核仍在运行）
# 热切换：内核在运行就调 API 立即生效，不用重启、不需要管理员；同时写回 config.yaml 的 mode:，重启后保持。
# 用法：proxy-mode.command rule|global|direct|get
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
MODE='get'
for a in "$@"; do
    case "$a" in
        rule|global|direct|get) MODE="$a" ;;
        --no-pause) NO_PAUSE=1 ;;
        *) die '用法：proxy-mode.command rule|global|direct|get' ;;
    esac
done

if [ "$MODE" = get ]; then
    if runtime_dns_state; then echo "$RT_MODE"; else proxy_mode_from_file "$(config_source)"; fi
    exit 0
fi

start_run_log "proxy-mode-$MODE"
[ -f "$CONFIG_FILE" ] || die '还没有 config/config.yaml，请先运行 prepare.command'
before="$(proxy_mode_from_file "$CONFIG_FILE")"

live=0
if runtime_dns_state; then
    api_patch /configs "{\"mode\":\"$MODE\"}" >/dev/null || warn '调用内核接口失败'
    if runtime_dns_state && [ "$RT_MODE" = "$MODE" ]; then live=1
    else die '内核没有接受切换，配置文件未改动'; fi
fi

# 写回 config.yaml，重启内核或电脑后保持这个模式
tmp="$(mktemp)" || die '无法创建临时文件'
render_proxy_mode "$CONFIG_FILE" "$MODE" > "$tmp"
if ! cmp -s "$tmp" "$CONFIG_FILE"; then
    replace_config_file "$tmp" || warn '没能写回 config.yaml，重启内核后会回到原来的模式'
fi
rm -f "$tmp"

if [ "$live" = 1 ]; then ok "已切换为$(proxy_mode_name "$MODE")，立即生效"
else warn "内核没在运行：已写入$(proxy_mode_name "$MODE")，下次启动生效"; fi
[ "$before" = "$MODE" ] || info "原来是$(proxy_mode_name "$before")"
[ "$MODE" = global ] && info '全局模式下所有流量走「默认出口」，AI 域名不再单独走美国组'
[ "$MODE" = direct ] && info '直连模式下所有流量不走代理；切回规则模式即可恢复分流'
exit 0
