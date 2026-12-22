#!/bin/bash
# 安装本机助手 bin/kit：缺了就从本版本的发布包里取，然后让它在后台跑起来（当前用户的登录项，不要管理员）。
# 助手负责热更新、流量统计、首页和给 Agent 用的接口；停掉它也不影响上网。
# 发布包里已经带着它；用 git clone 安装、或从 1.1.1 及更早版本升级上来的才需要下载。
#   --force 重新下载；--no-start 只放好程序
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
FORCE=0; NO_START=0
for a in "$@"; do case "$a" in --force) FORCE=1 ;; --no-start) NO_START=1 ;; --no-pause) NO_PAUSE=1 ;; esac; done
if is_root; then die '请不要用 sudo 运行：助手以你本人的身份运行，不需要管理员'; fi
start_run_log install-helper
TMP="$(mktemp -d)"
trap 'rc=$?; rm -rf "$TMP"; (exit "$rc"); finish_run' EXIT

title '本机助手'
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then ARCH='arm64'; else ARCH='amd64'; fi
if [ "$FORCE" = 0 ] && [ -x "$HELPER_BIN" ]; then
    ok '程序已就位'
elif [ "$FORCE" = 0 ] && [ -f "$BIN_DIR/kit-darwin-$ARCH" ]; then
    cp -f "$BIN_DIR/kit-darwin-$ARCH" "$HELPER_BIN" && chmod 755 "$HELPER_BIN" || die "写不进 $HELPER_BIN"
    xattr -d com.apple.quarantine "$HELPER_BIN" 2>/dev/null
    ok '程序已就位（发布包自带）'
else
    ver="$(head -n 1 "$ROOT/VERSION" | tr -d '\r[:space:]')"
    name="mihomo-kit-$ver-lite.zip"
    rel="https://github.com/AndsomeR1110/mihomo-kit/releases/download/v$ver"
    info "从 $ver 的发布包里取…"
    px=()
    if api_get /version 2 >/dev/null; then px=(-x "http://127.0.0.1:$(mixed_port)"); fi
    # 摘要只从 GitHub 本站拿（镜像给的摘要不能证明镜像给的文件没被换过）；大文件可以走镜像，对得上摘要才用
    curl -sSL --fail --connect-timeout 8 -m 20 ${px[@]+"${px[@]}"} -o "$TMP/sums" "$rel/SHA256SUMS.txt" 2>/dev/null ||
        curl -sSL --fail --connect-timeout 8 -m 20 -o "$TMP/sums" "$rel/SHA256SUMS.txt" 2>/dev/null ||
        die "连不上 GitHub，或 $ver 还没有正式发布。先启动代理再重试；也可以到 Releases 页面下载发布包，里面已经带着助手"
    want="$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' "$TMP/sums")"
    [ -n "$want" ] || die '发布页的校验值里没有这个文件'
    for u in "$rel/$name" "https://gh-proxy.com/$rel/$name"; do
        curl -sSL --fail --connect-timeout 8 -m 300 ${px[@]+"${px[@]}"} -o "$TMP/kit.zip" "$u" 2>/dev/null || continue
        if [ "$(shasum -a 256 "$TMP/kit.zip" | cut -d ' ' -f 1)" = "$want" ]; then got=1; break; fi
        warn '下载到的文件和发布页的 SHA-256 不一致，已丢弃'
    done
    [ "${got:-0}" = 1 ] || die '下载失败（GitHub 与镜像都不通），稍后再试'
    unzip -q -j -o "$TMP/kit.zip" "mihomo-kit/bin/kit-darwin-$ARCH" -d "$TMP" 2>/dev/null || die "$ver 的发布包里没有助手，它从下一个版本开始提供"
    mkdir -p "$BIN_DIR"
    if [ -x "$HELPER_BIN" ]; then "$HELPER_BIN" stop >/dev/null 2>&1; fi
    cp -f "$TMP/kit-darwin-$ARCH" "$HELPER_BIN.new" && chmod 755 "$HELPER_BIN.new" && mv -f "$HELPER_BIN.new" "$HELPER_BIN" || die "写不进 $HELPER_BIN"
    ok '已下载（SHA-256 校验通过）'
fi

if [ "$NO_START" = 0 ]; then
    "$HELPER_BIN" status >/dev/null || die '助手没有启动起来，日志在 logs/helper.log'
    ok '助手已在后台运行，以后随登录启动（kit.command autostart off 可以关掉）'
    info '双击 kit.command 打开首页'
fi
exit 0
