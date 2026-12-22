# shellcheck shell=bash
# shellcheck disable=SC2034  # 本文件是函数库，变量由 source 它的脚本使用
# 公共定义与函数（macOS 版）。所有脚本都先 source 本文件。
# 只用 macOS 自带的 bash 3.2 与系统命令（curl、launchctl、networksetup、osascript），不需要装任何东西。
# 与 Windows 版 scripts/common.ps1 一一对应；本文件及所有 .sh 保存为 UTF-8（无 BOM）。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAC_DIR="$(dirname "$SCRIPT_DIR")"
ROOT="$(dirname "$MAC_DIR")"
BIN_DIR="$ROOT/bin"
CONF_DIR="$ROOT/config"
PRIV_DIR="$CONF_DIR/private"
LOG_DIR="$ROOT/logs"
SCRIPT_LOG_DIR="$LOG_DIR/scripts"
BACKUP_DIR="$ROOT/backup"
APPLIED_DIR="$BACKUP_DIR/applied"
LAST_GOOD_DIR="$BACKUP_DIR/last-good"
HISTORY_DIR="$BACKUP_DIR/history"
MIHOMO_BIN="$BIN_DIR/mihomo"
HELPER_BIN="$BIN_DIR/kit"     # 本机助手
CONFIG_FILE="$CONF_DIR/config.yaml"
CORE_LOG="$LOG_DIR/mihomo.out.log"

# 下载文件的固定 SHA-256（与 Windows 共用 scripts/trusted-assets.sha256）
# shellcheck source=../../scripts/verify-asset.sh
. "$ROOT/scripts/verify-asset.sh"
ASSET_MANIFEST="$ROOT/scripts/trusted-assets.sha256"

# launchd 系统守护进程（相当于 Windows 服务）与日志滚动任务
LABEL='com.mihomo-kit.mihomo'
PLIST="/Library/LaunchDaemons/$LABEL.plist"
ROTATE_LABEL='com.mihomo-kit.logrotate'
ROTATE_PLIST="/Library/LaunchDaemons/$ROTATE_LABEL.plist"
# 菜单栏免密启停授权（menubar/build.sh 写入，uninstall-service 一并删除）
SUDOERS_FILE='/etc/sudoers.d/mihomo-kit'

# 需要一起备份/回滚的文件（相对 config 目录）；导入的链接 / 额外订阅 / Clash 节点配置有就带上
MANAGED_FILES='config.yaml private/nodes.yaml private/infra-direct.yaml'
IMPORTED_BEGIN='  # >>> imported-providers >>>'
imported_files() {
    local f
    for f in "$PRIV_DIR/links.txt" "$PRIV_DIR/subscriptions.txt" "$PRIV_DIR"/import-[0-9a-f]*.yaml \
             "$PRIV_DIR/custom-nodes.json" "$PRIV_DIR/custom.yaml"; do
        [ -f "$f" ] && printf 'private/%s\n' "${f##*/}"
    done
    return 0
}
managed_files() { printf '%s\n' $MANAGED_FILES; imported_files; }

# 出口实测地址
PROBE_DIRECT='https://myip.ipip.net'                     # 国内直连，返回本机直连 IP
PROBE_DEFAULT='https://www.cloudflare.com/cdn-cgi/trace'  # 走“默认出口”
PROBE_AI='https://claude.ai/cdn-cgi/trace'                # 走“美国组”
PROBE_204='https://www.gstatic.com/generate_204'

NO_PAUSE=0
RUN_LOG_ON=0

# ---------- 输出 ----------
if [ -t 1 ]; then
    C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_RESET=$'\033[0m'
else
    C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''; C_RESET=''
fi
title() { printf '\n%s== %s%s\n' "$C_CYAN" "$1" "$C_RESET"; }
ok()    { printf '  %s[OK]%s   %s\n' "$C_GREEN" "$C_RESET" "$1"; }
warn()  { printf '  %s[注意]%s %s\n' "$C_YELLOW" "$C_RESET" "$1"; }
fail()  { printf '  %s[失败]%s %s\n' "$C_RED" "$C_RESET" "$1"; }
info()  { printf '  %s\n' "$1"; }
die()   { fail "$1"; exit 1; }

# ---------- 权限与运行记录 ----------
is_root() { [ "$(id -u)" -eq 0 ]; }

# 非 root 时用 sudo 重新运行当前脚本（终端里输入一次开机密码），相当于 Windows 的 UAC 提权
require_root() {
    is_root && return 0
    printf '%s需要管理员权限：请输入本机登录密码（输入时不显示），然后回车%s\n' "$C_YELLOW" "$C_RESET"
    exec /usr/bin/sudo /bin/bash "$SCRIPT_DIR/$(basename "$0")" "$@"
}

# 实际登录用户（sudo 下取 SUDO_USER；直接以 root 运行时取套件目录的所有者）
real_user() {
    if [ -n "$SUDO_USER" ] && [ "$SUDO_USER" != root ]; then echo "$SUDO_USER"; else stat -f %Su "$ROOT"; fi
}

real_home() {
    dscl . -read "/Users/$(real_user)" NFSHomeDirectory 2>/dev/null | awk '{print $2}'
}

# 以实际登录用户身份运行（root 下降权，避免产生 root 所有的文件）
run_as_user() {
    if is_root; then /usr/bin/sudo -u "$(real_user)" -H "$@"; else "$@"; fi
}

# root 运行后把套件内由脚本写出的文件交还给用户，否则之后不带 sudo 的脚本写不进去
fix_owner() {
    is_root || return 0
    local u rel
    u="$(real_user)"
    [ -n "$u" ] && [ "$u" != root ] || return 0
    [ -d "$LOG_DIR" ] && chown "$u" "$LOG_DIR" 2>/dev/null
    [ -d "$SCRIPT_LOG_DIR" ] && chown -R "$u" "$SCRIPT_LOG_DIR" 2>/dev/null
    [ -d "$BACKUP_DIR" ] && chown -R "$u" "$BACKUP_DIR" 2>/dev/null
    for rel in $(managed_files); do
        [ -f "$CONF_DIR/$rel" ] && chown "$u" "$CONF_DIR/$rel" 2>/dev/null
    done
    return 0
}

# 每次运行写一份记录到 logs/scripts/，方便 agent 或事后查看；退出时自动收尾
start_run_log() {
    trap finish_run EXIT
    mkdir -p "$SCRIPT_LOG_DIR" 2>/dev/null
    RUN_LOG="$SCRIPT_LOG_DIR/$1-$(date +%Y%m%d-%H%M%S).log"
    if touch "$RUN_LOG" 2>/dev/null; then
        exec 3>&1 4>&2
        exec > >(tee -a "$RUN_LOG") 2>&1
        RUN_LOG_ON=1
    fi
}

stop_run_log() {
    if [ "$RUN_LOG_ON" = 1 ]; then
        exec 1>&3 2>&4 3>&- 4>&-
        RUN_LOG_ON=0
        sleep 0.2   # 让 tee 把最后几行写完
    fi
}

wait_close() {
    if [ "$NO_PAUSE" != 1 ] && [ -t 0 ]; then
        echo ''
        read -r -p '按回车键关闭窗口' _
    fi
}

finish_run() {
    local rc=$?
    fix_owner
    stop_run_log
    wait_close
    exit "$rc"
}

# 套件路径检查：路径会写进 launchd plist / Info.plist，不能有空格和特殊字符；
# 桌面、文稿、下载、iCloud 目录受 macOS 隐私保护，root 守护进程读不到
check_kit_path() {
    local home
    case "$ROOT" in
        *[[:space:]]*) die "目录路径里有空格：$ROOT
  请把整个文件夹移到没有空格的路径（例如 ~/mihomo）后重试" ;;
        *[\'\"\\\$\`\&\<\>\|\;\*\?]*) die "目录路径里有特殊字符：${ROOT}（请改成纯英文路径，例如 ~/mihomo）" ;;
    esac
    home="$(real_home)"
    if [ -n "$home" ]; then
        case "$ROOT/" in
            "$home/Desktop/"*|"$home/Documents/"*|"$home/Downloads/"*|"$home/Library/Mobile Documents/"*)
                die "套件放在了受隐私保护的目录：$ROOT
  macOS 不允许后台服务读取「桌面 / 文稿 / 下载 / iCloud」里的文件，内核会起不来。
  请把整个文件夹移到 ~/mihomo（个人文件夹下）后重试" ;;
        esac
    fi
    case "$ROOT" in
        /Volumes/*) warn "套件在外置磁盘上：开机时磁盘没挂载会导致内核起不来，建议放到 ~/mihomo" ;;
    esac
    if printf '%s' "$ROOT" | LC_ALL=C grep -q '[^ -~]'; then
        warn "目录路径里有中文：${ROOT}（一般可用，遇到问题就改成纯英文路径）"
    fi
    return 0
}

# ---------- JSON / URL 编码（用系统自带的 JavaScript for Automation，无需 jq/python） ----------
JXA_SRC='function run(argv) {
  var expr = argv.shift();
  var r = (new Function("argv", "return (" + expr + ");"))(argv);
  return (r === undefined || r === null) ? "" : String(r);
}'
# 用法：jxa '<JS 表达式，参数为 argv[0..]>' 参数...
jxa() { osascript -l JavaScript -e "$JXA_SRC" "$@" 2>/dev/null; }
json_field() { jxa 'JSON.parse(argv[0])[argv[1]]' "$1" "$2"; }
urlencode()  { jxa 'encodeURIComponent(argv[0])' "$1"; }

# ---------- 读配置 ----------
# 运行中的 config.yaml 不进仓库（含面板密钥与订阅地址），第一次用时从 config.template.yaml 复制一份；
# 已有的一律不动。新建了返回 0，原本就有返回 1，模板缺失直接退出。
initialize_runtime_config() {
    [ -f "$CONFIG_FILE" ] && return 1
    [ -f "$CONF_DIR/config.template.yaml" ] || die '缺少 config/config.template.yaml，套件文件不完整，请重新下载'
    cp "$CONF_DIR/config.template.yaml" "$CONFIG_FILE" || die '无法生成 config/config.yaml'
    return 0
}
# config.yaml（面板密钥、订阅地址）、private/（节点与订阅）、backup/（它们的副本）只给所有者读写：
# 目录 700、文件 600，去掉 ACL；不跟随符号链接。守护进程以 root 运行，不受影响。
protect_private_runtime() {
    local d
    [ -f "$CONFIG_FILE" ] && [ ! -L "$CONFIG_FILE" ] && { chmod -N "$CONFIG_FILE" 2>/dev/null; chmod 600 "$CONFIG_FILE" || return 1; }
    for d in "$PRIV_DIR" "$BACKUP_DIR"; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        find "$d" -type d -exec chmod -N {} + 2>/dev/null
        find "$d" -type f -exec chmod -N {} + 2>/dev/null
        find "$d" -type d -exec chmod 700 {} + || return 1
        find "$d" -type f -exec chmod 600 {} + || return 1
    done
    return 0
}

# 还没生成 config.yaml 时只读模板，不写文件
config_source() { if [ -f "$CONFIG_FILE" ]; then echo "$CONFIG_FILE"; else echo "$CONF_DIR/config.template.yaml"; fi; }

# 给别人排查问题用的配置摘要：只输出白名单里、并且取值合法的几项，未知的值一律不回显，
# 所以订阅地址、节点、密钥、服务器地址都不可能出现在结果里。与 Windows 的 Get-ShareableConfig 对应。
shareable_config() {
    local ver=''
    echo '# mihomo-kit 配置摘要（只用于排查，不是可运行的配置，不含订阅、节点和密钥）'
    [ -f "$ROOT/VERSION" ] && ver="$(head -n 1 "$ROOT/VERSION" | tr -d '\r[:space:]')"
    if printf '%s\n' "$ver" | grep -Eq '^[0-9]+(\.[0-9]+){1,3}$'; then echo "kit-version: $ver"; fi
    [ -f "$1" ] || return 0
    awk '
    BEGIN {
        kind["mixed-port"] = "port"; kind["allow-lan"] = "bool"; kind["ipv6"] = "bool"
        kind["unified-delay"] = "bool"; kind["tcp-concurrent"] = "bool"
        kind["mode"] = "|rule|global|direct|"; kind["log-level"] = "|silent|error|warning|info|debug|"
        n = split("mixed-port allow-lan ipv6 unified-delay tcp-concurrent mode log-level", order, " ")
    }
    { sub(/\r$/, ""); sub(/[ \t]+#.*$/, ""); sub(/[ \t]+$/, "") }
    /^[a-z0-9-]+:[ \t]*"?[A-Za-z0-9]+"?$/ {
        i = index($0, ":"); k = substr($0, 1, i - 1); v = substr($0, i + 1)
        sub(/^[ \t]*/, "", v); gsub(/"/, "", v)
        if (!(k in kind) || (k in val)) next
        t = kind[k]
        if (t == "port") { if (v ~ /^[0-9]+$/ && v + 0 >= 1 && v + 0 <= 65535) val[k] = v + 0 }
        else if (t == "bool") { if (v == "true" || v == "false") val[k] = v }
        else if (index(t, "|" v "|") > 0) val[k] = v
    }
    END { for (j = 1; j <= n; j++) if (order[j] in val) print order[j] ": " val[order[j]] }
    ' "$1"
}

config_value() {
    local line v
    line="$(grep -m 1 "^$1:" "$(config_source)" 2>/dev/null)"
    if [ -z "$line" ]; then echo "$2"; return; fi
    v="${line#*:}"
    v="${v%%#*}"
    v="$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    v="${v#\"}"; v="${v%\"}"
    if [ -z "$v" ]; then echo "$2"; else echo "$v"; fi
}

api_base()   { echo "http://$(config_value external-controller 127.0.0.1:9097)"; }
api_port()   { local b; b="$(api_base)"; echo "${b##*:}"; }
api_secret() { config_value secret ''; }
mixed_port() { config_value mixed-port 7897; }
panel_url()  { echo "$(api_base)/ui/?hostname=127.0.0.1&port=$(api_port)&secret=$(api_secret)"; }

# ---------- API ----------
api_get() {
    curl -s --fail --noproxy '*' -m "${2:-3}" -H "Authorization: Bearer $(api_secret)" "$(api_base)$1"
}

api_version() {
    local j
    j="$(api_get /version)" || return 1
    json_field "$j" version
}

wait_api() {
    local deadline v
    deadline=$(( $(date +%s) + ${1:-25} ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        v="$(api_version)"
        if [ -n "$v" ]; then echo "$v"; return 0; fi
        sleep 0.8
    done
    return 1
}

group_now() {
    local j
    j="$(api_get "/proxies/$(urlencode "$1")")" || { echo '?'; return; }
    json_field "$j" now
}

# 沿 now 一路展开到具体节点；组里没有可用节点（empty-fallback）时结果是 REJECT
group_leaf() {
    local name="$1" now i=0
    while [ "$i" -lt 8 ]; do
        now="$(group_now "$name")"
        if [ -z "$now" ] || [ "$now" = '?' ] || [ "$now" = "$name" ]; then break; fi
        name="$now"
        i=$((i + 1))
    done
    echo "$name"
}

api_select() {
    curl -s --fail --noproxy '*' -m 3 -X PUT -H "Authorization: Bearer $(api_secret)" \
        -H 'Content-Type: application/json' -d "{\"name\":\"$2\"}" \
        "$(api_base)/proxies/$(urlencode "$1")" >/dev/null
}

# 「默认出口」当前指向的组如果没有可用节点（例如订阅里只有美国节点，香港组为空 → REJECT，
# 所有非 AI 的境外流量都会被拒绝），自动切到第一个能解析到真实节点的候选组。
# 切换经 API 完成，store-selected 会记住，和在面板里手动切一样。
ensure_default_exit() {
    local i=0 j all cand
    # 内核 API 就绪时节点文件可能还没加载完，这时各组都是空的，不能据此判断
    while [ "$i" -lt 20 ]; do
        j="$(api_get /providers/proxies/nodes)" &&
            [ "$(jxa '(JSON.parse(argv[0]).proxies || []).length' "$j")" -gt 0 ] 2>/dev/null && break
        sleep 0.5
        i=$((i + 1))
    done
    [ "$i" -lt 20 ] || return 0
    [ "$(group_leaf '默认出口')" = REJECT ] || return 0

    all="$(jxa '(JSON.parse(argv[0]).all || []).join("\n")' "$(api_get "/proxies/$(urlencode '默认出口')")")"
    while IFS= read -r cand; do
        case "$cand" in ''|DIRECT|REJECT) continue ;; esac
        [ "$(group_leaf "$cand")" = REJECT ] && continue
        if api_select '默认出口' "$cand"; then
            warn "「默认出口」原来指向的组里没有可用节点（境外流量会被全部拒绝），已自动切到「${cand}」"
            info '（节点名以 HK- 开头的进香港组、US- 开头的进美国组；以后补上节点可在面板里切回）'
            return 0
        fi
    done <<EOF
$all
EOF
    fail '「默认出口」下没有任何可用节点：请检查 config/private/nodes.yaml（节点名需以 HK- 或 US- 开头）'
    return 1
}

# ---------- 出口实测 ----------
# 第二个参数为 mixed 时经 mixed-port 代理；否则走系统路由（即 TUN），和真实应用看到的一致
probe() {
    local out args
    args=(-s --max-time "${3:-10}" -w $'\n__HTTP__%{http_code}')
    if [ "$2" = mixed ]; then args+=(-x "http://127.0.0.1:$(mixed_port)"); else args+=(--noproxy '*'); fi
    out="$(curl "${args[@]}" "$1" 2>/dev/null)"
    case "$out" in
        *__HTTP__*) PROBE_CODE="${out##*__HTTP__}"; PROBE_BODY="${out%__HTTP__*}" ;;
        *) PROBE_CODE='000'; PROBE_BODY="$out" ;;
    esac
    PROBE_BODY="$(printf '%s' "$PROBE_BODY" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
}

trace() {
    probe "$1" "$2"
    TRACE_CODE="$PROBE_CODE"
    TRACE_IP="$(printf '%s\n' "$PROBE_BODY" | sed -n 's/^ip=//p' | head -n 1)"
    TRACE_LOC="$(printf '%s\n' "$PROBE_BODY" | sed -n 's/^loc=//p' | head -n 1)"
}

test_egress() {
    probe "$PROBE_204" mixed
    [ "$PROBE_CODE" = 204 ]
}

# ---------- 服务（launchd） ----------
service_registered() { [ -f "$PLIST" ]; }
service_loaded()     { launchctl print "system/$LABEL" >/dev/null 2>&1; }

service_pid() {
    launchctl print "system/$LABEL" 2>/dev/null | awk -F' = ' '/^\tpid = /{print $2; exit}'
}

# missing / stopped / starting / running
service_state() {
    local s
    service_registered || { echo missing; return; }
    s="$(launchctl print "system/$LABEL" 2>/dev/null | awk -F' = ' '/^\tstate = /{print $2; exit}')"
    case "$s" in
        running) echo running ;;
        'spawn scheduled') echo starting ;;
        *) echo stopped ;;
    esac
}

# 开机自启是否开着（rescue 会关掉，start 会恢复）
service_autostart() {
    if launchctl print-disabled system 2>/dev/null | grep -Eq "\"$LABEL\" => (true|disabled)"; then
        echo '已关闭（rescue 后的状态，start 会恢复）'
    else
        echo '开机自启'
    fi
}

# 本套件 bin/mihomo 的进程（不会误伤 Clash Verge 自带的内核）
core_pids() {
    local pid
    for pid in $(pgrep -x mihomo 2>/dev/null); do
        [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = "$MIHOMO_BIN" ] && echo "$pid"
    done
}

start_service() {
    launchctl enable "system/$LABEL"
    if service_loaded; then
        [ "$(service_state)" = running ] && return 0
        launchctl kickstart "system/$LABEL" >/dev/null 2>&1 && return 0
        launchctl bootout "system/$LABEL" >/dev/null 2>&1
        wait_unloaded 20
    fi
    launchctl bootstrap system "$PLIST"
}

wait_unloaded() {
    local i=0
    while service_loaded && [ "$i" -lt $(( ${1:-20} * 2 )) ]; do sleep 0.5; i=$((i + 1)); done
    ! service_loaded
}

stop_service() {
    local pids i
    if service_loaded; then
        launchctl bootout "system/$LABEL" >/dev/null 2>&1
        wait_unloaded 20
    fi
    # 兜底：守护进程卸了但内核进程残留时强制结束（只针对本目录下的 bin/mihomo）
    pids="$(core_pids)"
    if [ -n "$pids" ]; then
        # shellcheck disable=SC2086
        kill $pids 2>/dev/null
        i=0
        while [ -n "$(core_pids)" ] && [ "$i" -lt 10 ]; do sleep 0.5; i=$((i + 1)); done
        pids="$(core_pids)"
        # shellcheck disable=SC2086
        [ -n "$pids" ] && kill -9 $pids 2>/dev/null
    fi
    return 0
}

disable_service() { launchctl disable "system/$LABEL"; }

core_memory_mb() {
    local pid kb
    pid="$(service_pid)"
    [ -n "$pid" ] || pid="$(core_pids | head -n 1)"
    [ -n "$pid" ] || return 1
    kb="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')"
    [ -n "$kb" ] || return 1
    awk -v k="$kb" 'BEGIN { printf "%.1f", k / 1024 }'
}

# 其他代理软件（与本套件端口相同、TUN 互相抢路由，不能同时开）
conflict_app_running() {
    local n
    for n in clash-verge verge-mihomo verge-mihomo-alpha 'Clash Verge' ClashX 'ClashX Pro' 'ClashX Meta' \
             'Mihomo Party' mihomo-party FlClash 'Clash Nyanpasu' clash-nyanpasu; do
        if pgrep -x "$n" >/dev/null 2>&1; then echo "$n"; return 0; fi
    done
    return 1
}

port_listening() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }

# 其他程序自带的代理内核（如某些 App 内置的 mihomo、Mihomo Party 的 helper）。
# 它们不一定冲突（没占端口、没开 TUN 就没事），所以只提示不拦截；不含本套件的内核和菜单栏程序
other_proxy_cores() {
    local pid comm b
    ps -axo pid=,comm= 2>/dev/null | while read -r pid comm; do
        [ "$comm" = "$MIHOMO_BIN" ] && continue
        b="${comm##*/}"
        [ "$b" = MihomoBar ] && continue
        case "$(printf '%s' "$b" | tr '[:upper:]' '[:lower:]')" in
            *mihomo*|*clash*|*sing-box*) echo "${b}（PID ${pid}）" ;;
        esac
    done
}

warn_other_proxy_cores() {
    local found l
    found="$(other_proxy_cores)"
    [ -n "$found" ] || return 0
    warn '发现其他代理内核在运行（端口没冲突，先继续）：'
    printf '%s\n' "$found" | while IFS= read -r l; do info "  - $l"; done
    info '  如果它们开着 TUN / 系统代理，会和本套件抢路由；遇到网络异常先把它们关掉'
}

# ---------- 系统代理 / DNS ----------
list_network_services() {
    networksetup -listallnetworkservices 2>/dev/null | sed '1d' | grep -v '^\*'
}

# 只取物理网卡（Wi-Fi、有线、USB 网卡等，设备名 enN）上的网络服务，
# 不碰 VPN 类服务（Shadowrocket 等，设备名为空）和雷雳网桥，对应 Windows 版的 Get-NetAdapter -Physical
list_hardware_network_services() {
    networksetup -listnetworkserviceorder 2>/dev/null | awk '
        /^\([0-9]+\) / { sub(/^\([0-9]+\) /, ""); name = $0; next }
        /^\(\*\) /    { name = ""; next }
        /^\(Hardware Port: / { if (name != "" && $0 ~ /Device: en[0-9]+\)$/) print name; name = "" }'
}

# 关闭指向本机的系统代理（Clash Verge 等残留）。关掉了至少一个返回 0
disable_local_system_proxy() {
    local changed=1 svc kind out
    while IFS= read -r svc; do
        [ -n "$svc" ] || continue
        for kind in webproxy securewebproxy socksfirewallproxy; do
            out="$(networksetup -get$kind "$svc" 2>/dev/null)"
            if printf '%s\n' "$out" | grep -q '^Enabled: Yes' &&
               printf '%s\n' "$out" | grep -Eq '^Server: (127\.0\.0\.1|localhost|::1)$'; then
                networksetup -set${kind}state "$svc" off && changed=0
            fi
        done
        out="$(networksetup -getautoproxyurl "$svc" 2>/dev/null)"
        if printf '%s\n' "$out" | grep -q '^Enabled: Yes' &&
           printf '%s\n' "$out" | grep -Eq '^URL: .*(127\.0\.0\.1|localhost)'; then
            networksetup -setautoproxystate "$svc" off && changed=0
        fi
    done <<EOF
$(list_network_services)
EOF
    return $changed
}

flush_dns() {
    dscacheutil -flushcache 2>/dev/null
    killall -HUP mDNSResponder 2>/dev/null
    return 0
}

# ---------- 配置检查 ----------
list_placeholders() {
    local rel p m
    for rel in $(managed_files); do
        p="$CONF_DIR/$rel"
        if [ ! -f "$p" ]; then echo "缺少文件 config/$rel"; continue; fi
        for m in $(grep -oE '__[A-Z0-9_]+__' "$p" | sort -u); do
            echo "config/$rel 中仍有占位符 $m"
        done
    done
}

# mihomo -t 不检查 Hy2 证书指纹格式，这里补一道
list_fingerprint_problems() {
    local p="$PRIV_DIR/nodes.yaml" v hex
    [ -f "$p" ] || return 0
    grep -E '^[[:space:]]*fingerprint:' "$p" | while IFS= read -r v; do
        v="${v#*fingerprint:}"
        v="${v%%#*}"
        v="$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        v="${v#\"}"; v="${v%\"}"
        hex="$(printf '%s' "$v" | tr -d ':')"
        printf '%s' "$hex" | grep -Eq '^[0-9A-Fa-f]{64}$' || echo "证书指纹格式不对：$v"
    done
}

# 结果：返回码 0 = 通过；检查输出存入 TEST_OUTPUT
test_mihomo_config() {
    local problems
    problems="$(list_placeholders; list_fingerprint_problems)"
    if [ -n "$problems" ]; then TEST_OUTPUT="$problems"; return 1; fi
    if [ ! -x "$MIHOMO_BIN" ]; then TEST_OUTPUT='找不到 bin/mihomo，请先运行 prepare.command'; return 1; fi
    TEST_OUTPUT="$("$MIHOMO_BIN" -t -d "$CONF_DIR" 2>&1)"
    local rc=$?
    [ "$rc" -eq 0 ] && printf '%s' "$TEST_OUTPUT" | grep -q 'test is successful'
}

print_test_output() {
    printf '%s\n' "$TEST_OUTPUT" | tail -n "${1:-8}" | while IFS= read -r l; do info "$l"; done
}

# ---------- DNS 覆写 / 代理模式 ----------
# config.yaml 里整段 dns: 放在两个标记之间，由 dns-override 在 config/dns/off.yaml（出厂默认）与
# on.yaml（防 DNS 泄露）之间整段替换；同一个开关还管 tun.strict-route（on = true，off = false）。
# 老版本生成的 config.yaml 没有标记：第一次切换时找到顶层 dns: 段，连同标记一起换掉。与 common.ps1 对应。
DNS_SCHEME_DIR="$CONF_DIR/dns"
DNS_MARK_BEGIN='# >>> dns-override >>>'
DNS_MARK_END='# <<< dns-override <<<'

# 打印文件里顶层 dns: 段（到下一个顶格的行为止，去掉末尾空行）
dns_block() {
    awk '
    { sub(/\r$/, "") }
    !inb && /^dns:[ \t]*(#.*)?$/ { inb = 1; n = 1; buf[1] = $0; next }
    inb { if ($0 ~ /^[ \t]/ || $0 == "") { buf[++n] = $0; next } exit }
    END { while (n > 1 && buf[n] ~ /^[ \t]*$/) n--; for (i = 1; i <= n; i++) print buf[i] }
    ' "$1"
}

# 去掉注释（引号里的 # 不算）、行尾空白和空行后的 dns: 段，用来比较两段是否实质相同
dns_signature() {
    dns_block "$1" | awk '
    function strip(s,   i, c, q) {
        q = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (q != "") { if (c == q) q = "" }
            else if (c == "\"" || c == "\047") q = c
            else if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) return substr(s, 1, i - 1)
        }
        return s
    }
    { s = strip($0); sub(/[ \t]+$/, "", s); if (s != "") print s }'
}

# tun 段里的 strict-route：true / false；没写按内核默认算 false；没有 tun 段什么都不打印
strict_route() {
    awk '
    { sub(/\r$/, "") }
    /^tun:[ \t]*(#.*)?$/ { tun = 1; seen = 1; next }
    tun && /^[^ \t#]/ { tun = 0 }
    tun && /^[ \t]+strict-route:[ \t]*(true|false)/ { v = $0; sub(/^[ \t]+strict-route:[ \t]*/, "", v); sub(/[^a-z].*$/, "", v); print v; found = 1; exit }
    END { if (!found && seen) print "false" }
    ' "$1"
}

# on / off / custom / missing
dns_override_state() {
    local f="${1:-$CONFIG_FILE}" sig sr
    sig="$(dns_signature "$f")"
    [ -n "$sig" ] || { echo missing; return; }
    sr="$(strict_route "$f")"
    if [ "$sig" = "$(dns_signature "$DNS_SCHEME_DIR/on.yaml")" ] && [ "$sr" = true ]; then echo on
    elif [ "$sig" = "$(dns_signature "$DNS_SCHEME_DIR/off.yaml")" ] && [ "$sr" != true ]; then echo off
    else echo custom; fi
}

dns_state_name() {
    case "$1" in
        on) echo '开启（防 DNS 泄露）' ;; off) echo '关闭（出厂默认）' ;;
        custom) echo '自定义（与两份方案都不一致）' ;; *) echo '找不到 dns: 段' ;;
    esac
}

# 把 $1 的 dns: 段换成方案 $2（on/off）的内容（带上标记），并设好 tun.strict-route，结果打印到标准输出
render_dns_override() {
    local f="$1" name="$2" sch sr marked=0
    sch="$DNS_SCHEME_DIR/$name.yaml"
    [ -f "$sch" ] || { echo "缺少 config/dns/$name.yaml，套件文件不完整，请重新下载" >&2; return 1; }
    [ -n "$(dns_block "$sch")" ] || { echo "config/dns/$name.yaml 里找不到顶格的 dns: 段" >&2; return 1; }
    [ -n "$(strict_route "$f")" ] || { echo 'config.yaml 里没有 tun: 段，DNS 覆写要配合 TUN 才能覆盖全机' >&2; return 1; }
    if [ "$name" = on ]; then sr=true; else sr=false; fi
    if grep -qxF "$DNS_MARK_BEGIN" "$f" && grep -qxF "$DNS_MARK_END" "$f"; then marked=1; fi
    [ "$marked" = 1 ] || [ -n "$(dns_block "$f")" ] || { echo 'config.yaml 里找不到顶格的 dns: 段' >&2; return 1; }
    dns_block "$sch" | awk -v marked="$marked" -v sr="$sr" -v mb="$DNS_MARK_BEGIN" -v me="$DNS_MARK_END" '
    NR == FNR { sch[++m] = $0; next }
    function emit_scheme(   i) { for (i = 1; i <= m; i++) print sch[i] }
    function tun_line(line,   pre) {
        if (line ~ /^[ \t]+strict-route:[ \t]*(true|false)/) {
            pre = line; sub(/strict-route:.*$/, "", pre)
            rest = line; sub(/^[ \t]+strict-route:[ \t]*(true|false)/, "", rest)
            print pre "strict-route: " sr rest; done_sr = 1; return
        }
        print line
    }
    { sub(/\r$/, "") }
    marked == 1 {
        if ($0 == mb) { print; emit_scheme(); skip = 1; next }
        if (skip && $0 == me) { skip = 0 }
        else if (skip) next
    }
    marked == 0 && state == 0 && /^dns:[ \t]*(#.*)?$/ { state = 1; held = 0; next }
    marked == 0 && state == 1 {
        if ($0 ~ /^[ \t]/ || $0 == "") { if ($0 ~ /^[ \t]*$/) hold[++held] = $0; else held = 0; next }
        print mb; emit_scheme(); print me
        for (i = 1; i <= held; i++) print hold[i]
        state = 2
    }
    /^tun:[ \t]*(#.*)?$/ { intun = 1; print; next }
    intun && /^[^ \t#]/ { if (!done_sr) print "  strict-route: " sr; intun = 0; done_sr = 1 }
    intun { tun_line($0); next }
    { print }
    END {
        if (marked == 0 && state == 1) { print mb; emit_scheme(); print me; for (i = 1; i <= held; i++) print hold[i] }
        if (intun && !done_sr) print "  strict-route: " sr
    }
    ' - "$f"
}

proxy_mode_from_file() {
    local v
    v="$(sed -n 's/^mode:[[:space:]]*"\{0,1\}\([A-Za-z]*\).*/\1/p' "$1" | head -n 1 | tr '[:upper:]' '[:lower:]')"
    echo "${v:-rule}"
}

proxy_mode_name() {
    case "$1" in rule) echo '规则模式' ;; global) echo '全局模式' ;; direct) echo '直连模式' ;; *) echo "$1" ;; esac
}

# 打印把 mode: 改成 $2 之后的 $1
render_proxy_mode() {
    if grep -q '^mode:' "$1"; then
        sed -E "s/^mode:[[:space:]]*\"?[A-Za-z]*\"?/mode: $2/" "$1"
    else
        awk -v m="$2" '!done && /^log-level:/ { print "mode: " m; done = 1 } { print } END { if (!done) print "mode: " m }' "$1"
    fi
}

# 用同目录临时文件整体替换 config.yaml（不留半份文件），保持原来的权限与所有者
replace_config_file() {
    local src="$1" tmp
    tmp="$(mktemp "$CONF_DIR/.config.yaml.XXXXXX")" || return 1
    cat "$src" > "$tmp" || { rm -f "$tmp"; return 1; }
    if [ -f "$CONFIG_FILE" ]; then
        chmod "$(stat -f %Lp "$CONFIG_FILE" 2>/dev/null || echo 600)" "$tmp" 2>/dev/null
        is_root && chown "$(stat -f %u:%g "$CONFIG_FILE")" "$tmp" 2>/dev/null
    fi
    mv -f "$tmp" "$CONFIG_FILE" || { rm -f "$tmp"; return 1; }
}

# 内核运行时的值：mode / tun 是否开启 / strict-route（内核对 false 省略键，没有就按 false）。拿不到返回 1
runtime_dns_state() {
    local j r
    j="$(api_get /configs)" || return 1
    [ -n "$j" ] || return 1
    r="$(jxa '(function (c) { var t = c.tun || {}; return String(c.mode || "").toLowerCase() + " " + (t.enable ? "true" : "false") + " " + (t["strict-route"] ? "true" : "false"); })(JSON.parse(argv[0]))' "$j")"
    # shellcheck disable=SC2034  # 调用方读取 RT_TUN
    read -r RT_MODE RT_TUN RT_STRICT <<< "$r"
    [ -n "$RT_MODE" ]
}

# 热加载：让运行中的内核重新读 config.yaml（PUT /configs，path 留空 = 它启动时用的那份）。
# 节点、订阅、分组的改动这样就能生效，不用重启守护进程，也不用输开机密码；已选的节点内核会记住。
# 返回 0 = 已加载；1 = 内核没在运行；2 = 内核拒绝（原因写进 RELOAD_ERROR）
reload_config() {
    local out code
    RELOAD_ERROR=''
    api_get /version 2 >/dev/null || return 1
    out="$(curl -s --noproxy '*' -m 30 -X PUT -H "Authorization: Bearer $(api_secret)" \
        -H 'Content-Type: application/json' --data '{"path":"","payload":""}' -w '\n%{http_code}' "$(api_base)/configs")" || return 1
    code="${out##*$'\n'}"
    case "$code" in
        2*) return 0 ;;
        *) RELOAD_ERROR="$(jxa '(function () { try { return JSON.parse(argv[0]).message || argv[0]; } catch (e) { return argv[0]; } })()' "${out%$'\n'*}")"; return 2 ;;
    esac
}

api_patch() {
    curl -s --fail --noproxy '*' -m "${3:-5}" -X PATCH -H "Authorization: Bearer $(api_secret)" \
        -H 'Content-Type: application/json' --data "$2" "$(api_base)$1"
}

# ---------- 面板（zashboard）的套件外观 ----------
# 与 Windows 同一段脚本：从 scripts/panel-branding.ps1 的 kit-preset.js 标记之间取出来（只维护一份）。
# 预置 zashboard 官方「自定义主题」两套 + 中文界面（只在浏览器第一次打开时写），页签图标换成套件图标，标题改成「mihomo 面板」。
brand_panel() {
    local ui="$1" src="$ROOT/scripts/panel-branding.ps1"
    [ -f "$ui/index.html" ] && [ -f "$src" ] || return 1
    awk '/^# >>> kit-preset\.js >>>/{f=1; next} /^# <<< kit-preset\.js <<</{f=0} f' "$src" \
        | sed -e '1d' -e '$d' | tr -d '\r' > "$ui/kit-preset.js" || return 1
    [ -s "$ui/kit-preset.js" ] || return 1
    perl -0pi -e 'unless (/kit-preset\.js/) { s{(<meta\s+charset="?utf-8"?\s*/?>)}{$1\n    <script src="./kit-preset.js"></script>}i or s{(<head[^>]*>)}{$1\n    <script src="./kit-preset.js"></script>}i } s{<title>[^<]*</title>}{<title>mihomo 面板</title>}i' "$ui/index.html" || return 1
    if [ -f "$ROOT/panel-icon.svg" ]; then cp -f "$ROOT/panel-icon.svg" "$ui/favicon.svg"; cp -f "$ROOT/panel-icon.svg" "$ui/favicon-dark.svg"; fi
    [ -f "$ROOT/panel-icon.ico" ] && cp -f "$ROOT/panel-icon.ico" "$ui/favicon.ico"
    return 0
}

# ---------- 快照 ----------
save_snapshot() {
    local rel
    # 导入文件每次整套保存，删掉的不留在快照里
    rm -f "$1/private/links.txt" "$1/private/subscriptions.txt" "$1"/private/import-[0-9a-f]*.yaml \
          "$1/private/custom-nodes.json" "$1/private/custom.yaml" 2>/dev/null
    for rel in $(managed_files); do
        if [ -f "$CONF_DIR/$rel" ]; then
            mkdir -p "$(dirname "$1/$rel")"
            cp -f "$CONF_DIR/$rel" "$1/$rel"
        fi
    done
}

restore_snapshot() {
    local rel f
    for rel in $MANAGED_FILES; do
        if [ -f "$1/$rel" ]; then
            mkdir -p "$(dirname "$CONF_DIR/$rel")"
            cp -f "$1/$rel" "$CONF_DIR/$rel"
        fi
    done
    # 快照里的 config.yaml 带导入源标记时，导入文件和快照保持一致（快照里没有的删掉）
    if [ -f "$1/config.yaml" ] && grep -qxF "$IMPORTED_BEGIN" "$1/config.yaml"; then
        for rel in $(imported_files); do [ -f "$1/$rel" ] || rm -f "$CONF_DIR/$rel"; done
        for f in "$1/private/links.txt" "$1/private/subscriptions.txt" "$1"/private/import-[0-9a-f]*.yaml \
                 "$1/private/custom-nodes.json" "$1/private/custom.yaml"; do
            [ -f "$f" ] && cp -f "$f" "$PRIV_DIR/${f##*/}"
        done
    fi
    return 0
}

# ---------- 日志 ----------
show_recent_log() {
    if [ ! -f "$CORE_LOG" ]; then info '（还没有内核日志）'; return; fi
    info "日志文件：$CORE_LOG"
    tail -n "${1:-30}" "$CORE_LOG" | sed 's/^/    /'
}
