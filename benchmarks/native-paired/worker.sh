#!/bin/bash
# Real native Bash functions. For lifecycle only, translate the benchmark's
# *unique fixture label* from the system domain to an available per-user domain.
code="$1"; fixture="$2"; label="$3"; domain="$4"
. "$code/macos/scripts/common.sh" || exit 2
case "$label" in DotBench[0-9]*) ;; *) exit 3;; esac
CONF_DIR="$fixture/live"; PRIV_DIR="$CONF_DIR/private"; CONFIG_FILE="$CONF_DIR/config.yaml"
BACKUP_DIR="$fixture/backup"; LAST_GOOD_DIR="$BACKUP_DIR/last-good"
MIHOMO_BIN="$fixture/no-core-installed"; LABEL="$label"; PLIST="$fixture/dummy.plist"
launchctl() {
  local a v; local args=()
  for a in "$@"; do
    case "$a" in system) v="$domain";; "system/$LABEL") v="$domain/$LABEL";; *) v="$a";; esac
    args+=("$v")
  done
  /bin/launchctl "${args[@]}"
}
probe() (
  : >"$fixture/cfg-hits.$$.txt" || exit 1
  grep() {
    local f
    for f in "$@"; do
      if [ "$f" = "$CONFIG_FILE" ]; then
        /usr/bin/grep "$@" && { printf . >>"$fixture/cfg-hits.$$.txt"; return 0; }
        return 1
      fi
    done
    /usr/bin/grep "$@"
  }
  [ "$(api_get /version)" = '{"version":"bench"}' ] || exit 1
  printf 'COUNT %s\n' "$(( $(wc -c <"$fixture/cfg-hits.$$.txt") + 0 ))"
)
printf '%s\n' READY
while IFS= read -r line; do
  case "$line" in
    api) [ "$(api_get /version)" = '{"version":"bench"}' ] && echo OK || echo 'ERR api';;
    probe) probe || echo 'ERR config probe';;
    restore) restore_snapshot "$LAST_GOOD_DIR" >&2 && echo OK || echo 'ERR restore';;
    start)
      if ! start_service >&2; then echo 'ERR start failed'; continue; fi
      ready=0
      for ((i=0;i<100;i++)); do
        if [ -n "$(service_pid)" ]; then ready=1; break; fi
        sleep 0.02
      done
      [ "$ready" = 1 ] && echo OK || echo 'ERR launchd pid not ready';;
    stop)
      stop_service >&2
      if service_loaded; then echo 'ERR still loaded'; else echo OK; fi;;
    cpu) times >"$fixture/cpu-$$"
      { read -r u s; read -r cu cs; } <"$fixture/cpu-$$"
      printf 'CPU %s %s %s %s\n' "$u" "$s" "$cu" "$cs";;
    quit) echo BYE; exit 0;;
    *) echo 'ERR bad command';;
  esac
done
