#!/bin/bash
# 导入节点：订阅链接、clash://install-config?url=… 等一键导入链接、各种分享链接
# （vless:// vmess:// trojan:// ss:// ssr:// hysteria2:// tuic:// anytls:// socks5:// …）、base64 订阅内容、
# Clash 格式的节点配置，可以多条混在一起。与 Windows 版 import-subscription.cmd 同一套规则（核心在 import-lib.js）。
# 用法：
#   双击 import.command              → 读剪贴板，确认后导入；剪贴板里没有就让你粘贴（空行结束）
#   import.command --text '<内容>'   → 直接导入；--file <文本文件> 从文件读
#   import.command --list            → 看看现在导入了哪些
#   import.command --refresh         → 手动改过 config/private/links.txt / subscriptions.txt 后重新生成
#   import.command --clear           → 删掉所有导入的链接、订阅和 Clash 节点配置（nodes.yaml 不动）
#   --yes 不确认；--no-apply 只写配置不重启（之后运行 apply-config.command 生效）
# 改动前整套备份到 backup/history/import/，校验不过自动退回。不需要管理员权限（让内核生效时才要）。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
JS="$(dirname "$0")/import-lib.js"

ACTION=import; TEXT=''; FILE=''; YES=0; NO_APPLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --text) TEXT="$2"; shift ;;
        --file) FILE="$2"; shift ;;
        --list) ACTION=list ;;
        --refresh) ACTION=refresh ;;
        --clear) ACTION=clear ;;
        --yes) YES=1 ;;
        --no-apply) NO_APPLY=1 ;;
        --no-pause) NO_PAUSE=1 ;;
    esac
    shift
done
start_run_log import

TMP="$(mktemp -d)"
trap 'rc=$?; rm -rf "$TMP"; (exit "$rc"); finish_run' EXIT

title '导入订阅 / 节点'
if [ "$ACTION" = list ]; then
    osascript -l JavaScript "$JS" list "$ROOT" | while IFS= read -r l; do info "$l"; done
    exit 0
fi
[ -x "$MIHOMO_BIN" ] || die '找不到 bin/mihomo，无法校验配置。请先运行 install.command 或 prepare.command'
initialize_runtime_config && ok '已从 config/config.template.yaml 生成 config/config.yaml'
mkdir -p "$PRIV_DIR"

# ---------- 1. 要导入的内容 ----------
IN="$TMP/input.txt"
if [ "$ACTION" = import ]; then
    if [ -n "$TEXT" ]; then printf '%s\n' "$TEXT" > "$IN"
    elif [ -n "$FILE" ]; then [ -f "$FILE" ] || die "找不到文件：$FILE"; cat "$FILE" > "$IN"
    else
        pbpaste 2>/dev/null > "$IN" || : > "$IN"
        if grep -qE '://|^proxies[[:space:]]*:' "$IN"; then
            info "剪贴板里有 $(grep -cE '://' "$IN") 行像是链接的内容"
            if [ "$YES" != 1 ]; then
                printf '  导入剪贴板里的内容？[Y/n] '
                read -r ans
                case "$ans" in [nN]*) : > "$IN" ;; esac
            fi
        else
            : > "$IN"
        fi
        if [ ! -s "$IN" ]; then
            info '把订阅链接或节点粘贴到这里（可以多行），粘贴完按一次回车留出空行结束：'
            while IFS= read -r line; do [ -z "$line" ] && break; printf '%s\n' "$line" >> "$IN"; done
            [ -s "$IN" ] || { info '已取消，套件未做任何改动'; exit 0; }
        fi
    fi
fi

# ---------- 2. 备份 → 改写 → 校验，失败整套退回 ----------
BAK="$HISTORY_DIR/import/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BAK/private"
cp -p "$CONFIG_FILE" "$BAK/config.yaml"
for f in "$PRIV_DIR/nodes.yaml" "$PRIV_DIR/infra-direct.yaml" "$PRIV_DIR/links.txt" "$PRIV_DIR/subscriptions.txt" "$PRIV_DIR"/import-[0-9a-f]*.yaml; do
    [ -f "$f" ] && cp -p "$f" "$BAK/private/"
done
ok "已备份当前配置 → backup/history/import/${BAK##*/}"

restore_import_backup() {
    local f
    rm -f "$PRIV_DIR/links.txt" "$PRIV_DIR/subscriptions.txt" "$PRIV_DIR"/import-[0-9a-f]*.yaml "$PRIV_DIR"/*.unfilled
    for f in "$BAK"/private/*; do [ -f "$f" ] && cp -p "$f" "$PRIV_DIR/"; done
    replace_config_file "$BAK/config.yaml"
}

OUT="$TMP/config.yaml"
case "$ACTION" in
    import)  set -- import "$ROOT" "$IN" "$OUT" ;;
    refresh) set -- sync "$ROOT" "$OUT" ;;
    clear)
        rm -f "$PRIV_DIR/links.txt" "$PRIV_DIR/subscriptions.txt" "$PRIV_DIR"/import-[0-9a-f]*.yaml "$PRIV_DIR"/sub-*.cache "$PRIV_DIR"/sub-*.meta.json
        ok '已删除导入的链接、订阅和 Clash 节点配置'
        set -- sync "$ROOT" "$OUT" ;;
esac
info '识别内容、读取各来源的节点名（用于自动归类香港 / 美国节点）…'
if ! report="$(osascript -l JavaScript "$JS" "$@" 2>"$TMP/err")"; then
    restore_import_backup
    if grep -q 'NOTHING' "$TMP/err"; then
        die '没有认出可以导入的内容。支持：http(s) 订阅链接、clash://install-config?url=…、vless/vmess/trojan/ss/ssr/hysteria/hysteria2/tuic/anytls/socks5 分享链接、base64 订阅内容、Clash 节点配置'
    fi
    sed 's/^/    /' "$TMP/err" | sed -E 's#(vless|vmess|trojan|ssr?|hysteria2?|hy2|tuic|anytls)://[^[:space:]]+#\1://***#g'
    die '导入没有完成，已退回到导入前的状态'
fi
printf '%s\n' "$report" | while IFS= read -r l; do
    case "$l" in '!'*) warn "${l#!}" ;; '') ;; *) ok "$l" ;; esac
done
replace_config_file "$OUT" || { restore_import_backup; die '写不进 config/config.yaml，已退回'; }

if ! test_mihomo_config; then
    print_test_output
    restore_import_backup
    die '配置校验未通过，已自动退回到导入前的状态，原配置未受影响'
fi
ok '配置校验通过'
protect_private_runtime || warn '没能收紧私有文件的权限，不影响使用'

# ---------- 3. 生效 ----------
report_loaded() {
    local p j n
    for p in $(osascript -l JavaScript "$JS" names "$ROOT" 2>/dev/null); do
        j="$(api_get "/providers/proxies/$p" 2>/dev/null)" || j='{}'
        [ -n "$j" ] || j='{}'
        n="$(jxa '(JSON.parse(argv[0]).proxies || []).length' "$j")"
        if [ "${n:-0}" -gt 0 ] 2>/dev/null; then ok "导入源 ${p}：已加载 $n 个节点"
        else warn "导入源 ${p}：内核没有加载到节点（订阅打不开，或有一条链接格式不对，详见 logs.command）"; fi
    done
}
if [ "$(service_state)" != running ]; then
    info '守护进程当前没在运行：下次启动（start.command 或开机自启）时自动使用新节点'
elif [ "$NO_APPLY" = 1 ]; then
    warn '--no-apply：本次不让内核加载，稍后运行 apply-config.command 生效'
else
    # 先热加载：不重启、不要开机密码，已选的节点也保留；内核不收再走重启
    rc=0; reload_config || rc=$?
    if [ "$rc" = 0 ]; then
        save_snapshot "$APPLIED_DIR" 2>/dev/null || true
        ok '内核已热加载新配置（没有重启，不需要密码）'
        report_loaded
    else
        [ "$rc" = 2 ] && warn "内核没有接受热加载：${RELOAD_ERROR}，改为重启内核"
        go=1
        if [ "$YES" != 1 ]; then printf '  现在重启内核加载新节点？（会要求输入开机密码）[Y/n] '; read -r ans; case "$ans" in [nN]*) go=0 ;; esac; fi
        if [ "$go" = 1 ]; then
            if is_root; then bash "$(dirname "$0")/apply-config.sh" --no-pause
            else sudo /bin/bash "$(dirname "$0")/apply-config.sh" --no-pause; fi
            report_loaded
        else
            info '好的，稍后运行 apply-config.command 生效'
        fi
    fi
fi
echo ''
ok '导入完成。菜单栏或面板里就能切换：香港组 / 美国组 / 全部节点 / 自动选择'
info "想撤销：rollback.command，或从 backup/history/import/${BAK##*/} 手动还原"
