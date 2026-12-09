#!/bin/bash
# No HTTP, service, credential or network setting: parse only the known synthetic config.
set -eu
. "$1/macos/scripts/common.sh"
. "$2"
CONFIG_FILE="$3/live/config.yaml"; arm=$4
case "$arm" in one|two);; *) exit 2;; esac
read_fields() {
    local request_controller request_auth
    if [ "$arm" = one ]; then
        read_controller_settings "$CONFIG_FILE"
    else
        request_controller=$(config_value external-controller 127.0.0.1:9097)
        request_auth=$(config_value secret '')
    fi
    case "$request_controller" in 127.0.0.1:[0-9]*) ;; *) return 1;; esac
    [ "$request_auth" = "''" ]
}
count_opens() (
    dst="$3"; : >"$dst"
    grep() { /usr/bin/grep "$@" && printf . >>"$dst"; }
    awk()  { /usr/bin/awk "$@" && printf . >>"$dst"; }
    read_fields; printf '%s\n' "$(( $(wc -c <"$dst") + 0 ))"
)
printf 'READY\n'
while IFS= read -r cmd; do
 case "$cmd" in
  read) read_fields && echo OK || echo ERR;;
  count) count_opens x y "$3/count-$$";;
  *) exit 2;;
 esac
done
