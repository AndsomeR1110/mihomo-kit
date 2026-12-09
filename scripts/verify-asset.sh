# shellcheck shell=bash
# $1 reviewed manifest, $2 logical name, $3 candidate file; fail closed.
verify_asset() {
    local expected actual
    [ -f "$3" ] && [ ! -L "$3" ] || return 1
    expected="$(awk -v n="$2" '$2 == n { print $1 }' "$1")" || return 1
    [[ "$expected" =~ ^[a-f0-9]{64}$ ]] || return 1
    actual="$(shasum -a 256 < "$3")" || return 1
    [ "${actual%% *}" = "$expected" ] || { printf 'SHA-256 mismatch: %s\n' "$2" >&2; return 1; }
}
