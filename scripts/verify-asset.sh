# shellcheck shell=bash
# 按 scripts/trusted-assets.sha256 校验下载文件（macOS 脚本与发布打包共用）。
# verify_asset <清单> <逻辑名> <文件>：摘要一致返回 0；清单没有这一项、文件不存在或是链接都算失败。
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi
}
verify_asset() {
    local expected actual
    [ -f "$3" ] && [ ! -L "$3" ] || return 1
    expected="$(awk -v n="$2" '$2 == n { print $1 }' "$1")" || return 1
    [[ "$expected" =~ ^[a-f0-9]{64}$ ]] || return 1
    actual="$(sha256_of "$3")" || return 1
    [ "${actual%% *}" = "$expected" ] || { printf 'SHA-256 不一致：%s\n' "$2" >&2; return 1; }
}
