#!/bin/bash
# 更新套件：交给本机助手做（kit update）。上网不会断；新版验过签名才装，装坏了自动退回旧版。
# 你的配置、节点、订阅、内核、面板、日志、备份都不动。--check 只查不更。
# 不手动跑也行：助手会自己查新版，在菜单栏和首页提示，更不更新由你选。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
CHECK=0
for a in "$@"; do case "$a" in --check) CHECK=1 ;; --no-pause) NO_PAUSE=1 ;; esac; done
if is_root; then die '请不要用 sudo 运行'; fi
title "更新套件（现在是 $(head -n 1 "$ROOT/VERSION" | tr -d '\r[:space:]')）"
if [ ! -x "$HELPER_BIN" ]; then
    info '还没有本机助手，先装上…'
    /bin/bash "$SCRIPT_DIR/install-helper.sh" --no-pause || { wait_close; exit 1; }
fi
if [ "$CHECK" = 1 ]; then "$HELPER_BIN" update --check; else "$HELPER_BIN" update; fi
rc=$?
wait_close
exit $rc
