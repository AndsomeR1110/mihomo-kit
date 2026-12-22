#!/bin/bash
# CI 专用（macOS）：解开发布包，像用户那样装助手、看状态、杀掉后自动拉起、取消登录自启
set -euo pipefail
pkg="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
dir="$HOME/kit-smoke"
rm -rf "$dir" && mkdir -p "$dir" && unzip -q "$pkg" -d "$dir"
cd "$dir/mihomo-kit"
trap 'tail -n 50 logs/helper.log 2>/dev/null || true' EXIT
bash macos/scripts/install-helper.sh --no-pause
bin/kit ping
plist="$HOME/Library/LaunchAgents/com.mihomo-kit.helper.plist"
plutil -lint "$plist"
bin/kit status
bin/kit status --json | jq -e '.kernel.running == false and .version != ""'
test "$(stat -f %Lp data/token)" = 600
test "$(stat -f %Lp data)" = 700

# 登录项接管后，异常退出会自动拉起
bin/kit stop
launchctl bootout "gui/$(id -u)/com.mihomo-kit.helper" 2>/dev/null || true
if launchctl bootstrap "gui/$(id -u)" "$plist"; then
    for _ in $(seq 40); do bin/kit ping && break; sleep 0.5; done
    old="$(jq .pid data/endpoint.json)"
    kill -9 "$old"
    for _ in $(seq 60); do
        if bin/kit ping 2>/dev/null && [ "$(jq .pid data/endpoint.json)" != "$old" ]; then again=1; break; fi
        sleep 0.5
    done
    test "${again:-0}" = 1
    # 用户说停就是停，不会又被拉起来
    bin/kit stop; sleep 12
    if bin/kit ping 2>/dev/null; then echo '停掉后又自己起来了'; exit 1; fi
else
    echo '::notice::runner 上没有图形会话，跳过登录项拉起的检查'
fi

bash macos/scripts/kit.sh update --check || test $? = 1   # 临时私钥签的包查不到新版，只要不崩
bin/kit uninstall
test ! -e "$plist"
trap - EXIT
echo '助手安装冒烟通过'
