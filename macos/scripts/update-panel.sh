#!/bin/bash
# 更新面板（zashboard）到上游最新版：下载 → 解压到临时目录 → 确认有 index.html → 整体替换 config/ui。
# 旧版本留在 backup/ui-previous，出问题用 update-panel.command --rollback 换回。不需要管理员，也不用重启内核。
# 内核运行中时默认经本机代理下载；也可用 --proxy http://127.0.0.1:7890 指定。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

UI_URL='https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip'
MIRROR='https://gh-proxy.com/'
PROXY=""; ROLLBACK=0; OLD_UI=""
while [ $# -gt 0 ]; do
    case "$1" in
        --proxy) PROXY="$2"; shift ;;
        --rollback) ROLLBACK=1 ;;
        --no-pause) NO_PAUSE=1 ;;
    esac
    shift
done
start_run_log update-panel

UI_DIR="$CONF_DIR/ui"
PREV_DIR="$BACKUP_DIR/ui-previous"
TMP="$(mktemp -d)"
trap 'rc=$?; rm -rf "$TMP"; (exit "$rc"); finish_run' EXIT

# 先把新目录放到 config 旁边（同一个盘，mv 是原子的），再换进去；换失败把旧的挪回去
swap_in() {
    local new="$1" old=''
    if [ -d "$UI_DIR" ]; then old="$CONF_DIR/.ui.old.$$"; mv "$UI_DIR" "$old" || return 1; fi
    if ! mv "$new" "$UI_DIR"; then [ -n "$old" ] && mv "$old" "$UI_DIR"; return 1; fi
    OLD_UI="$old"
}

if [ "$ROLLBACK" = 1 ]; then
    title '面板退回上一版'
    [ -f "$PREV_DIR/index.html" ] || die '没有可退回的旧版面板（backup/ui-previous 不存在）'
    cp -R "$PREV_DIR" "$CONF_DIR/.ui.rollback.$$" || die '复制旧版面板失败'
    brand_panel "$CONF_DIR/.ui.rollback.$$" || true
    swap_in "$CONF_DIR/.ui.rollback.$$" || die '替换面板目录失败，面板没有改动'
    [ -n "$OLD_UI" ] && rm -rf "$OLD_UI"
    ok '已退回上一版面板，刷新浏览器即可'
    exit 0
fi

title '更新面板（zashboard）'
if [ -z "$PROXY" ] && [ "$(service_state)" = running ]; then PROXY="http://127.0.0.1:$(mixed_port)"; fi
ok_dl=0
for u in "$UI_URL" "$MIRROR$UI_URL"; do
    for px in "$PROXY" ''; do
        a=(-sSL --fail --retry 1 --connect-timeout 8 --max-time 180 -o "$TMP/ui.zip")
        [ -n "$px" ] && a+=(-x "$px")
        if curl "${a[@]}" "$u" 2>/dev/null && [ -s "$TMP/ui.zip" ]; then ok_dl=1; break 2; fi
        [ -n "$PROXY" ] || break
    done
done
[ "$ok_dl" = 1 ] || die '下载失败（GitHub 与镜像都不通），面板没有改动。稍后再试'
mkdir -p "$TMP/x"
unzip -qo "$TMP/ui.zip" -d "$TMP/x" || die '压缩包解不开，面板没有改动'
src="$TMP/x"; [ -f "$TMP/x/dist/index.html" ] && src="$TMP/x/dist"
[ -f "$src/index.html" ] || die '下载的压缩包里没有 index.html，已放弃，面板没有改动'

stage="$CONF_DIR/.ui.new.$$"
rm -rf "$stage"; cp -R "$src" "$stage" || die '复制新面板失败，面板没有改动'
if brand_panel "$stage"; then ok '已套上套件外观（主题、中文界面、页签图标；面板设置里随时可换）'
else warn '套件外观没套上，不影响使用'; fi
OLD_UI=''
swap_in "$stage" || { rm -rf "$stage"; die '替换面板目录失败，面板没有改动'; }
if [ -n "$OLD_UI" ]; then
    mkdir -p "$BACKUP_DIR"; rm -rf "$PREV_DIR"
    mv "$OLD_UI" "$PREV_DIR" 2>/dev/null || rm -rf "$OLD_UI"
fi
fix_owner
ok '面板已更新到 zashboard 最新版'
info '刷新浏览器里的面板即可，不用重启内核；想换回旧版：update-panel.command --rollback'
