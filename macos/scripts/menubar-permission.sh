#!/bin/bash
# Deploy only a generated, fixed-scope policy from the protected release.
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
require_root "$@"
u="${SUDO_USER:-}"
[[ "$u" =~ ^[a-zA-Z_][a-zA-Z0-9_.-]*$ ]] && [ "$(id -u "$u")" != 0 ] || exit 1
set -eu
umask 077
tmp="$(mktemp /private/var/root/mihomo-sudoers.XXXXXX)"
trap 'rm -f "$tmp"' EXIT
printf '%s ALL = (root) NOPASSWD: /bin/launchctl enable system/%s, /bin/launchctl bootstrap system %s, /bin/launchctl bootout system/%s
' "$u" "$LABEL" "$PLIST" "$LABEL" > "$tmp"
/usr/sbin/visudo -cf "$tmp" >/dev/null
/usr/bin/install -d -m 0755 -o root -g wheel /etc/sudoers.d
/usr/bin/install -m 0440 -o root -g wheel "$tmp" "$SUDOERS_FILE"
