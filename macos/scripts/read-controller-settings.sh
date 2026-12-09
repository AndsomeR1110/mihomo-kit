# shellcheck shell=bash
# shellcheck disable=SC2034  # request_controller and request_auth are caller-owned outputs.
# Read-only helper: no network, service, persistent files or privileged commands.
# Both fields come from one open file. First occurrence, comments, double quotes and
# blank defaults intentionally match config_value; no eval, temp file or credential cache.
read_controller_settings() {
    local pair
    pair=$(awk '
      function val(s) {
        sub(/^[^:]*:/, "", s); sub(/#.*/, "", s)
        sub(/^[[:space:]]*/, "", s); sub(/[[:space:]]*$/, "", s)
        sub(/^"/, "", s); sub(/"$/, "", s); return s
      }
      /^external-controller:/ && !ec { c=val($0); ec=1 }
      /^secret:/ && !es { s=val($0); es=1 }
      ec && es { exit }
      END { printf "%s\n!%s", (c=="" ? "127.0.0.1:9097" : c), s }
    ' "$1" 2>/dev/null) || pair=$'127.0.0.1:9097\n!'
    # The non-empty separator preserves an empty last value under command substitution.
    request_controller=${pair%%$'\n!'*}
    request_auth=${pair#*$'\n!'}
}
