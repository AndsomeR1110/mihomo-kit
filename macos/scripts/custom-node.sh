#!/bin/bash
# 自建节点：把自己的服务器 / 家宽 IP / 落地 IP 加进来，可以选「前置」先连某个分组或节点再从它出去（链式落地）。
# 与 Windows 版 custom-node.cmd 同一套字段和规则（核心在 import-lib.js 的 custom-* 命令）。
# 用法：
#   双击 custom-node.command（或菜单栏「自建节点…」） → 弹窗一步步填：添加、修改、删除、测速、设为当前出口
#   custom-node.command --list                         → 列出现有的自建节点（不显示密码）
#   custom-node.command --json-file <文件>              → 用 {"nodes":[...]} 整体替换（脚本 / 测试用）
#   custom-node.command --remove '<名称>'               → 删掉一台
#   --no-apply 只写配置不让内核加载
# 生效方式：运行中的内核热加载，不重启、不要开机密码；内核没在运行时下次启动自动用上。
# 改动前备份到 backup/history/custom/，校验不过自动退回。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
JS="$(dirname "$0")/import-lib.js"

ACTION=ui; JSON_FILE=''; REMOVE=''; NO_APPLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --list) ACTION=list ;;
        --json-file) ACTION=json; JSON_FILE="$2"; shift ;;
        --remove) ACTION=remove; REMOVE="$2"; shift ;;
        --no-apply) NO_APPLY=1 ;;
        --no-pause) NO_PAUSE=1 ;;
    esac
    shift
done
start_run_log custom-node

TMP="$(mktemp -d)"
trap 'rc=$?; rm -rf "$TMP"; (exit "$rc"); finish_run' EXIT

title '自建节点'
if [ "$ACTION" = list ]; then
    osascript -l JavaScript "$JS" custom-list "$ROOT" | while IFS= read -r l; do info "$l"; done
    exit 0
fi
[ -x "$MIHOMO_BIN" ] || die '找不到 bin/mihomo，无法校验配置。请先运行 install.command 或 prepare.command'
initialize_runtime_config && ok '已从 config/config.template.yaml 生成 config/config.yaml'
mkdir -p "$PRIV_DIR"

# ---------- 写入 + 校验 + 生效；失败整套退回。参数：{"nodes":[...]} 文件。结果写进 APPLY_MSG ----------
APPLY_MSG=''
node_delay() {
    local j
    j="$(api_get "/proxies/$(urlencode "$1")/delay?timeout=5000&url=$(urlencode "$PROBE_204")" 8)" || { echo 0; return; }
    json_field "$j" delay
}
apply_nodes() {
    local in="$1" bak out report rc names n ms
    bak="$HISTORY_DIR/custom/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$bak/private"
    cp -p "$CONFIG_FILE" "$bak/config.yaml"
    for f in "$PRIV_DIR/custom-nodes.json" "$PRIV_DIR/custom.yaml" "$PRIV_DIR/nodes.yaml" "$PRIV_DIR/infra-direct.yaml"; do
        [ -f "$f" ] && cp -p "$f" "$bak/private/"
    done
    restore() {
        rm -f "$PRIV_DIR/custom-nodes.json" "$PRIV_DIR/custom.yaml"
        for f in "$bak"/private/*; do [ -f "$f" ] && cp -p "$f" "$PRIV_DIR/"; done
        replace_config_file "$bak/config.yaml"
    }
    out="$TMP/config.yaml"
    if ! report="$(osascript -l JavaScript "$JS" custom-save "$ROOT" "$in" "$out" 2>"$TMP/err")"; then
        restore
        APPLY_MSG="$(sed -E 's/^.*Error: //; s/ \(-[0-9]+\)$//' "$TMP/err")"
        return 1
    fi
    replace_config_file "$out" || { restore; APPLY_MSG='写不进 config/config.yaml，已退回'; return 1; }
    if ! test_mihomo_config; then
        print_test_output
        restore
        APPLY_MSG='配置校验没通过（内核的原话在终端里），已退回'
        return 1
    fi
    protect_private_runtime || true
    APPLY_MSG="$report"
    if [ "$NO_APPLY" = 1 ]; then APPLY_MSG="$APPLY_MSG"$'\n''已保存。稍后运行 apply-config.command 生效'; return 0; fi
    rc=0; reload_config || rc=$?
    case "$rc" in
        0)
            save_snapshot "$APPLIED_DIR" 2>/dev/null || true
            APPLY_MSG="$APPLY_MSG"$'\n''已生效（内核热加载，没有重启）'
            names="$(jxa '(JSON.parse(argv[0]).nodes || []).map(function (n) { return n.name; }).join("\n")' "$(cat "$in")")"
            while IFS= read -r n; do
                [ -n "$n" ] || continue
                ms="$(node_delay "$n")"
                if [ "${ms:-0}" -gt 0 ] 2>/dev/null; then APPLY_MSG="$APPLY_MSG"$'\n'"${n}：${ms} ms"
                else APPLY_MSG="$APPLY_MSG"$'\n'"${n}：连不上（检查地址、端口、密码和防火墙；用了前置先确认前置能用）"; fi
            done <<< "$names"
            ;;
        1) APPLY_MSG="$APPLY_MSG"$'\n''已保存。代理现在没在运行，下次启动自动用上' ;;
        *)
            restore
            reload_config >/dev/null 2>&1 || true
            APPLY_MSG="内核没有接受新配置：${RELOAD_ERROR}。已退回原来的配置"
            return 1 ;;
    esac
    return 0
}

if [ "$ACTION" = json ] || [ "$ACTION" = remove ]; then
    in="$TMP/in.json"
    if [ "$ACTION" = json ]; then
        [ -f "$JSON_FILE" ] || die "找不到文件：$JSON_FILE"
        cat "$JSON_FILE" > "$in"
    else
        cur="$(osascript -l JavaScript "$JS" custom-json "$ROOT")" || die '读不了 config/private/custom-nodes.json'
        jxa '(function (d, name) { var n = (d.nodes || []).filter(function (x) { return x.name !== name; }); if (n.length === (d.nodes || []).length) return ""; return JSON.stringify({ nodes: n }); })(JSON.parse(argv[0]), argv[1])' "$cur" "$REMOVE" > "$in"
        [ -s "$in" ] || die "没有叫「${REMOVE}」的自建节点"
    fi
    if apply_nodes "$in"; then
        printf '%s\n' "$APPLY_MSG" | while IFS= read -r l; do [ -n "$l" ] && ok "$l"; done
        exit 0
    fi
    printf '%s\n' "$APPLY_MSG" | while IFS= read -r l; do [ -n "$l" ] && fail "$l"; done
    exit 1
fi

# ═══════════════════════ 弹窗向导 ═══════════════════════
# 文字框：ask "提示" "默认值" [hidden]；取消返回 1
ask() {
    osascript - "$1" "$2" "${3:-}" <<'AS' 2>/dev/null
on run argv
    set p to item 1 of argv
    set d to item 2 of argv
    if item 3 of argv is "hidden" then
        set r to display dialog p default answer d with hidden answer with title "自建节点" buttons {"取消", "下一步"} default button 2 cancel button 1
    else
        set r to display dialog p default answer d with title "自建节点" buttons {"取消", "下一步"} default button 2 cancel button 1
    end if
    return text returned of r
end run
AS
}
# 列表：choose "提示" 选项...；取消返回 1
choose() {
    local prompt="$1"; shift
    osascript - "$prompt" "$@" <<'AS' 2>/dev/null
on run argv
    set p to item 1 of argv
    set opts to items 2 thru -1 of argv
    set r to choose from list opts with prompt p with title "自建节点" OK button name "好" cancel button name "取消"
    if r is false then error number -128
    return item 1 of r
end run
AS
}
note() {
    osascript - "$1" "${2:-}" <<'AS' >/dev/null 2>&1
on run argv
    if item 2 of argv is "bad" then
        display dialog (item 1 of argv) with title "自建节点" buttons {"好"} default button 1 with icon caution
    else
        display dialog (item 1 of argv) with title "自建节点" buttons {"好"} default button 1
    end if
end run
AS
}
yesno() {
    osascript - "$1" <<'AS' >/dev/null 2>&1
on run argv
    display dialog (item 1 of argv) with title "自建节点" buttons {"否", "是"} default button 2 cancel button 1
end run
AS
}

jset() { jxa '(function (o) { o[argv[1]] = argv[2]; return JSON.stringify(o); })(JSON.parse(argv[0]))' "$1" "$2" "$3"; }
jget() { jxa '(function (o) { var v = o[argv[1]]; return v === undefined || v === null ? "" : String(v); })(JSON.parse(argv[0]))' "$1" "$2"; }

TYPE_KEYS='ss vless trojan hysteria2 tuic anytls vmess socks5 http wireguard'
type_label() {
    case "$1" in
        ss) echo 'Shadowsocks（含 SS-2022）' ;; vless) echo 'VLESS（含 Reality）' ;; trojan) echo 'Trojan' ;;
        hysteria2) echo 'Hysteria2' ;; tuic) echo 'TUIC v5' ;; anytls) echo 'AnyTLS' ;; vmess) echo 'VMess' ;;
        socks5) echo 'SOCKS5（家宽 / 落地常用）' ;; http) echo 'HTTP 代理' ;; wireguard) echo 'WireGuard' ;;
    esac
}
# 每种类型要问的字段：键|提示|hidden 或 bool 或 list:选项,选项
type_fields() {
    case "$1" in
        ss) printf '%s\n' 'password|密码|hidden' 'cipher|加密方式|list:2022-blake3-aes-128-gcm,2022-blake3-aes-256-gcm,2022-blake3-chacha20-poly1305,aes-128-gcm,aes-256-gcm,chacha20-ietf-poly1305' ;;
        vless) printf '%s\n' 'uuid|UUID|hidden' 'realityKey|Reality 公钥（不用 Reality 留空）|' 'realityShortId|Reality Short ID（可空）|' 'sni|SNI（伪装域名，Reality / TLS 用）|' 'tls|启用 TLS？（填了 Reality 公钥会自动开）|bool' 'flow|流控 flow（Reality 一般填 xtls-rprx-vision，可空）|' 'network|传输方式|list:tcp,ws,grpc' 'path|WS 路径 / gRPC 服务名（tcp 留空）|' 'hostHeader|WS Host（可空）|' ;;
        trojan) printf '%s\n' 'password|密码|hidden' 'sni|SNI（可空）|' 'insecure|跳过证书校验？（自签证书才选「是」）|bool' 'network|传输方式|list:tcp,ws,grpc' 'path|WS 路径 / gRPC 服务名（tcp 留空）|' ;;
        hysteria2) printf '%s\n' 'password|密码|hidden' 'sni|SNI（可空）|' 'obfsPassword|混淆密码（可空）|hidden' 'insecure|跳过证书校验？（自签证书才选「是」）|bool' ;;
        tuic) printf '%s\n' 'uuid|UUID|hidden' 'password|密码|hidden' 'sni|SNI（可空）|' 'insecure|跳过证书校验？|bool' ;;
        anytls) printf '%s\n' 'password|密码|hidden' 'sni|SNI（可空）|' 'insecure|跳过证书校验？|bool' ;;
        vmess) printf '%s\n' 'uuid|UUID|hidden' 'tls|启用 TLS？|bool' 'sni|SNI（可空）|' 'network|传输方式|list:tcp,ws,grpc' 'path|WS 路径 / gRPC 服务名（tcp 留空）|' 'hostHeader|WS Host（可空）|' ;;
        socks5) printf '%s\n' 'username|用户名（可空）|' 'password|密码（可空）|hidden' 'tls|启用 TLS？（一般选「否」）|bool' ;;
        http) printf '%s\n' 'username|用户名（可空）|' 'password|密码（可空）|hidden' 'tls|启用 TLS（HTTPS 代理）？|bool' 'sni|SNI（可空）|' ;;
        wireguard) printf '%s\n' 'wgPrivateKey|本机私钥|hidden' 'wgPublicKey|对端公钥|' 'wgIp|本机地址（如 10.0.0.2）|' 'wgPresharedKey|预共享密钥（可空）|hidden' 'mtu|MTU（可空）|' ;;
    esac
}

# 一步步问一台节点；$1 = 现有节点的 JSON（新建传 {}）。结果写进 NODE_JSON，取消返回 1
edit_node() {
    local n="$1" v key prompt kind labels=() k t groups g others o
    for k in $TYPE_KEYS; do labels+=("$(type_label "$k")"); done
    t="$(jget "$n" type)"
    v="$(choose "类型$([ -n "$t" ] && echo "（现在是 $(type_label "$t")）")：" "${labels[@]}")" || return 1
    for k in $TYPE_KEYS; do [ "$(type_label "$k")" = "$v" ] && t="$k"; done
    n="$(jset "$n" type "$t")"
    v="$(ask '名称（会显示在菜单栏和面板里；带「香港」「美国」字样会自动归进对应分组）：' "$(jget "$n" name)")" || return 1; n="$(jset "$n" name "$v")"
    v="$(ask '地址：IP 或域名' "$(jget "$n" server)")" || return 1; n="$(jset "$n" server "$v")"
    v="$(ask '端口：' "$(jget "$n" port)")" || return 1; n="$(jset "$n" port "$v")"
    while IFS='|' read -r key prompt kind; do
        [ -n "$key" ] || continue
        case "$kind" in
            bool)
                if yesno "$prompt"; then n="$(jset "$n" "$key" true)"; else n="$(jset "$n" "$key" '')"; fi ;;
            list:*)
                IFS=',' read -r -a o <<< "${kind#list:}"
                v="$(choose "${prompt}：" "${o[@]}")" || return 1; n="$(jset "$n" "$key" "$v")" ;;
            *)
                v="$(ask "${prompt}：" "$(jget "$n" "$key")" "$kind")" || return 1; n="$(jset "$n" "$key" "$v")" ;;
        esac
    done <<< "$(type_fields "$t")"
    # 前置：不用 / 分组 / 其他没有前置的自建节点
    groups=("（不用前置，直接连这台）")
    while IFS= read -r g; do [ -n "$g" ] && [ "$g" != '默认出口' ] && groups+=("$g"); done <<< "$(osascript -l JavaScript "$JS" groups "$ROOT" 2>/dev/null)"
    others="$(jxa '(function (d, me) { return (d.nodes || []).filter(function (x) { return x.name !== me && !x.dialer; }).map(function (x) { return x.name; }).join("\n"); })(JSON.parse(argv[0]), argv[1])' "$(osascript -l JavaScript "$JS" custom-json "$ROOT")" "$(jget "$n" name)")"
    while IFS= read -r g; do [ -n "$g" ] && groups+=("$g"); done <<< "$others"
    v="$(choose '前置（链式落地）：先连这里，再从这台出去。家宽 / 落地 IP 一般选同地区的分组；普通服务器选「不用前置」。' "${groups[@]}")" || return 1
    case "$v" in '（不用前置'*) v='' ;; esac
    n="$(jset "$n" dialer "$v")"
    NODE_JSON="$n"
    return 0
}

save_list() {   # $1 = 节点数组 JSON
    printf '{"nodes":%s}' "$1" > "$TMP/in.json"
    if apply_nodes "$TMP/in.json"; then note "$APPLY_MSG"; return 0; fi
    note "没有保存：$APPLY_MSG" bad
    return 1
}

while :; do
    cur="$(osascript -l JavaScript "$JS" custom-json "$ROOT")" || { note '读不了 config/private/custom-nodes.json' bad; exit 1; }
    arr="$(jxa 'JSON.stringify(JSON.parse(argv[0]).nodes || [])' "$cur")"
    items=("＋ 添加一台（自己的服务器 / 家宽 IP / 落地 IP）")
    while IFS= read -r l; do [ -n "$l" ] && [ "$l" != '还没有自建节点' ] && items+=("$l"); done <<< "$(osascript -l JavaScript "$JS" custom-list "$ROOT")"
    items+=("已有分享链接或订阅？去「导入订阅 / 节点」" "完成")
    pick="$(choose '自建节点：保存后马上生效，不用重启，也不用输密码。' "${items[@]}")" || break
    case "$pick" in
        完成) break ;;
        已有分享链接*) open -a Terminal "$MAC_DIR/import.command" 2>/dev/null || true; break ;;
        ＋*)
            edit_node '{}' || continue
            next="$(jxa 'JSON.stringify(JSON.parse(argv[0]).concat([JSON.parse(argv[1])]))' "$arr" "$NODE_JSON")"
            save_list "$next" || true ;;
        *)
            idx="$(jxa '(function (a, line) { for (var i = 0; i < a.length; i++) { if (line.indexOf(a[i].name + " · ") === 0) return i; } return -1; })(JSON.parse(argv[0]), argv[1])' "$arr" "$pick")"
            [ "$idx" -ge 0 ] 2>/dev/null || continue
            node="$(jxa 'JSON.stringify(JSON.parse(argv[0])[+argv[1]])' "$arr" "$idx")"
            name="$(jget "$node" name)"
            act="$(choose "「${name}」：" '修改' '测速' '设为当前出口' '删除')" || continue
            case "$act" in
                修改)
                    edit_node "$node" || continue
                    next="$(jxa '(function (a) { a[+argv[1]] = JSON.parse(argv[2]); return JSON.stringify(a); })(JSON.parse(argv[0]))' "$arr" "$idx" "$NODE_JSON")"
                    save_list "$next" || true ;;
                测速)
                    if ! api_get /version 2 >/dev/null; then note '代理没在运行，没法测速。先在菜单栏打开代理。' bad; continue; fi
                    ms="$(node_delay "$name")"
                    if [ "${ms:-0}" -gt 0 ] 2>/dev/null; then note "「${name}」延迟 ${ms} ms。"
                    else note "「${name}」连不上：检查地址、端口、密码，以及服务器防火墙；用了前置的话，先确认前置能用。" bad; fi ;;
                设为当前出口)
                    if api_select '全部节点' "$name"; then
                        api_select '默认出口' '全部节点' || true
                        note "已切到「${name}」：默认出口 → 全部节点 → ${name}。AI 规则仍走美国组。"
                    else note '没切成：代理在运行吗？' bad; fi ;;
                删除)
                    yesno "删掉「${name}」？正在用它的分组会换回别的节点。" || continue
                    next="$(jxa '(function (a) { a.splice(+argv[1], 1); return JSON.stringify(a); })(JSON.parse(argv[0]))' "$arr" "$idx")"
                    save_list "$next" || true ;;
            esac ;;
    esac
done
info '已关闭自建节点窗口'
