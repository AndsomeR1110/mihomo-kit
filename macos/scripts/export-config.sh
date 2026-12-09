#!/bin/bash
# Print a strictly allowlisted support summary; never echo unknown YAML values.
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
f="$CONFIG_FILE"; [ -e "$f" ] || f="$CONF_DIR/config.template.yaml"
awk '
BEGIN { print "# Diagnostic summary, not a runnable configuration" }
{ sub(/#.*/, ""); sub(/[[:space:]]+$/, "") }
/^mixed-port:[[:space:]]*[0-9]+$/ { sub(/^mixed-port:[[:space:]]*/, ""); if ($0+0>=1 && $0+0<=65535 && !p++) print "mixed-port: " ($0+0); next }
/^(allow-lan|ipv6):[[:space:]]*(true|false)$/ { i=index($0,":"); k=substr($0,1,i-1); v=substr($0,i+1); sub(/^[[:space:]]*/,"",v); if (!seen[k]++) print k ": " v }
' "$f"
