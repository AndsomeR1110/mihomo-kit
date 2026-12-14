#!/bin/bash
# 导出配置摘要：只含端口、开关这类白名单项，不含订阅、节点和密钥，可以放心发给别人排查问题。不需要管理员权限。
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
for a in "$@"; do [ "$a" = --no-pause ] && NO_PAUSE=1; done

title '配置摘要（可以整段复制发给别人）'
echo
shareable_config "$(config_source)"
wait_close
