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
CONFIG_FILE="$CONF_DIR/config.yaml"
CORE_LOG="$LOG_DIR/mihomo.out.log"

# shellcheck source=../../scripts/verify-asset.sh
. "$ROOT/scripts/verify-asset.sh"
ASSET_MANIFEST="$ROOT/scripts/trusted-assets.sha256"
kernel_arch() { if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then echo arm64; else echo amd64; fi; }

# launchd 系统守护进程（相当于 Windows 服务）与日志滚动任务
LABEL='com.mihomo-kit.mihomo'
PLIST="/Library/LaunchDaemons/$LABEL.plist"
ROTATE_LABEL='com.mihomo-kit.logrotate'
ROTATE_PLIST="/Library/LaunchDaemons/$ROTATE_LABEL.plist"
# 菜单栏免密启停授权（menubar/build.sh 写入，uninstall-service 一并删除）
SUDOERS_FILE='/etc/sudoers.d/mihomo-kit'

# 需要一起备份/回滚的文件（相对 config 目录）
MANAGED_FILES='config.yaml private/nodes.yaml private/infra-direct.yaml'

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

# A signed/reviewed release provisioned by an administrator is the bootstrap
# trust anchor. Never launch a privileged helper from a writable checkout.
new_private_stage() {
    if is_root; then mktemp -d /private/var/root/mihomo-stage.XXXXXX; else mktemp -d; fi
}

secure_node_mode() {
    [ "$1" = 0 ] && [ $((8#$2 & 022)) -eq 0 ]
}
secure_service_ancestors() {
    [ "$ROOT" = /Library/MihomoKit ] || { fail '系统服务只允许安装在 /Library/MihomoKit；不能从个人目录提权'; return 1; }
    local p perm owner rules
    for p in / /Library "$ROOT" "$MAC_DIR" "$SCRIPT_DIR"; do
        [ -d "$p" ] && [ ! -L "$p" ] || return 1
        perm="$(stat -f '%Lp' "$p")" && owner="$(stat -f '%u' "$p")" || return 1
        secure_node_mode "$owner" "$perm" || { fail "不安全的父目录：$p"; return 1; }
        rules="$(/bin/ls -lde "$p")" || return 1
        ! printf '%s\n' "$rules" | grep -Eq '^[[:space:]]*[0-9]+:.* allow .*(write|add_file|add_subdirectory|append|delete|chown)' || return 1
    done
}
secure_service_tree() {
    secure_service_ancestors || return 1
    local bad rules
    bad="$(find "$ROOT" \( ! -user root -o -perm -0020 -o -perm -0002 -o -type l -o \( -type f ! -links 1 \) -o \( ! -type d ! -type f \) \) -print)" || return 1
    [ -z "$bad" ] || { fail '安装树存在非 root 所有、可写或链接文件；未触碰现有服务'; return 1; }
    rules="$(LC_ALL=C /bin/ls -leAR "$ROOT")" || return 1
    ! printf '%s\n' "$rules" | grep -Eq '^[[:space:]]*[0-9]+:.* allow .*(write|add_file|add_subdirectory|append|delete|chown)' || { fail '安装树含非只读 ACL'; return 1; }
}
initialize_private_runtime() {
    umask 077
    mkdir -p "$PRIV_DIR" "$BACKUP_DIR" || return 1
    if [ "$(uname -s)" = Darwin ]; then chmod -N "$PRIV_DIR" "$BACKUP_DIR" || return 1; fi
    chmod 700 "$PRIV_DIR" "$BACKUP_DIR" || return 1
    if [ ! -f "$CONFIG_FILE" ]; then
        cp "$CONF_DIR/config.template.yaml" "$CONFIG_FILE" || return 1
    fi
    if [ "$(uname -s)" = Darwin ]; then chmod -N "$CONFIG_FILE" || return 1; fi
    chmod 600 "$CONFIG_FILE" || return 1
    # Only the requesting GUI user can read the dashboard configuration; no write ACE.
    if [ "$ROOT" = /Library/MihomoKit ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        chmod -N "$CONFIG_FILE" && chmod +a "$SUDO_USER allow read,readattr,readextattr,readsecurity" "$CONFIG_FILE" || return 1
    fi
}

# 非 root 时用 sudo 重新运行当前脚本（终端里输入一次开机密码），相当于 Windows 的 UAC 提权
require_root() {
    secure_service_ancestors || die '拒绝从可写的安装目录提权'
    if is_root; then secure_service_tree || die '服务安装树未通过权限检查'; return 0; fi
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

# A privileged command may never transfer the protected run-time files to a standard account.
fix_owner() { :; }

# 每次运行写一份记录到 logs/scripts/，方便 agent 或事后查看；退出时自动收尾
start_run_log() {
    if ! is_root && [ "$ROOT" = /Library/MihomoKit ]; then SCRIPT_LOG_DIR="$HOME/Library/Logs/MihomoKit"; fi
    umask 077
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
    local rc="${1:-$?}"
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
  请把整个文件夹移到没有空格的路径（系统服务需 /Library/MihomoKit）后重试" ;;
        *[\'\"\\\$\`\&\<\>\|\;\*\?]*) die "目录路径里有特殊字符：${ROOT}（请改成纯英文路径，系统服务需 /Library/MihomoKit）" ;;
    esac
    home="$(real_home)"
    if [ -n "$home" ]; then
        case "$ROOT/" in
            "$home/Desktop/"*|"$home/Documents/"*|"$home/Downloads/"*|"$home/Library/Mobile Documents/"*)
                die "套件放在了受隐私保护的目录：$ROOT
  macOS 不允许后台服务读取「桌面 / 文稿 / 下载 / iCloud」里的文件，内核会起不来。
  请把整个文件夹移到 /Library/MihomoKit（由管理员部署）后重试" ;;
        esac
    fi
    case "$ROOT" in
        /Volumes/*) warn "套件在外置磁盘上：开机时磁盘没挂载会导致内核起不来，系统服务需 /Library/MihomoKit" ;;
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
config_value() {
    local line v
    line="$(grep -m 1 "^$1:" "$CONFIG_FILE" 2>/dev/null)"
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
    for rel in $MANAGED_FILES; do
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
    verify_asset "$ASSET_MANIFEST" "mihomo-darwin-$(kernel_arch)" "$MIHOMO_BIN" || { TEST_OUTPUT='内核 SHA-256 校验失败'; return 1; }
    TEST_OUTPUT="$("$MIHOMO_BIN" -t -d "$CONF_DIR" 2>&1)"
    local rc=$?
    [ "$rc" -eq 0 ] && printf '%s' "$TEST_OUTPUT" | grep -q 'test is successful'
}

print_test_output() {
    printf '%s\n' "$TEST_OUTPUT" | tail -n "${1:-8}" | while IFS= read -r l; do info "$l"; done
}

# ---------- 快照 ----------
save_snapshot() {
    local rel
    for rel in $MANAGED_FILES; do
        if [ -f "$CONF_DIR/$rel" ]; then
            mkdir -p "$(dirname "$1/$rel")"
            cp -f "$CONF_DIR/$rel" "$1/$rel"
        fi
    done
}

restore_snapshot() {
    local rel
    for rel in $MANAGED_FILES; do
        if [ -f "$1/$rel" ]; then
            mkdir -p "$(dirname "$CONF_DIR/$rel")"
            cp -f "$1/$rel" "$CONF_DIR/$rel"
        fi
    done
}

# ---------- 日志 ----------
show_recent_log() {
    if [ ! -f "$CORE_LOG" ]; then info '（还没有内核日志）'; return; fi
    info "日志文件：$CORE_LOG"
    tail -n "${1:-30}" "$CORE_LOG" | sed 's/^/    /'
}
