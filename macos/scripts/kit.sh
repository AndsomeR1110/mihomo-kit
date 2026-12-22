#!/bin/bash
# 本机助手的命令行：不带参数打开首页；kit.command help 看全部命令。没装助手时先装上。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
if [ ! -x "$HELPER_BIN" ]; then
    /bin/bash "$SCRIPT_DIR/install-helper.sh" --no-pause >&2 || exit 1
fi
if [ $# -gt 0 ]; then exec "$HELPER_BIN" "$@"; fi
"$HELPER_BIN" || { wait_close; exit 1; }
