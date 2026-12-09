#!/bin/bash
set -eu
root=$1; fixture=$2
. "$root/macos/scripts/common.sh"
CONFIG_FILE="$fixture/live/config.yaml"
trace="$fixture/read-trace-$$"
: >"$trace"
trap 'rm -f "$trace"' EXIT
grep() {
  local a saw=0; for a in "$@"; do [ "$a" != "$CONFIG_FILE" ] || saw=1; done
  if [ "$saw" = 1 ]; then
    local kind=other; case " $* " in *external-controller*secret*|*secret*external-controller*) kind=both;; *external-controller*) kind=controller;; *secret*) kind=secret;; esac
    printf 'grep:%s\n' "$kind" >>"$trace"
  fi
  /usr/bin/grep "$@"
}
awk() {
  local a; for a in "$@"; do [ "$a" != "$CONFIG_FILE" ] || printf '%s\n' 'awk:config' >>"$trace"; done
  /usr/bin/awk "$@"
}
[ "$(api_get /version)" = '{"version":"bench"}' ] || exit 2
cat "$trace"
