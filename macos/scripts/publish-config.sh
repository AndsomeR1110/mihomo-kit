#!/bin/bash
# Publish only a draft already reviewed and staged by the administrator.
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
require_root "$@"
set -eu
draft="$PRIV_DIR/pending.yaml"
[ -f "$draft" ] && [ -f "$CONFIG_FILE" ] || die '请先 prepare，并将已审阅的草稿存为 config/private/pending.yaml'
verify_asset "$ASSET_MANIFEST" "mihomo-darwin-$(kernel_arch)" "$MIHOMO_BIN" || die '拒绝运行未知内核'
if ! "$MIHOMO_BIN" -t -d "$CONF_DIR" -f "$draft" >/dev/null 2>&1; then die '草稿未通过校验，现有配置未动'; fi
# Both paths are in the same protected tree. Copy the live private ACL, never the draft owner's ACL.
tmp="$(mktemp "$CONF_DIR/.publish.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
cp -p "$CONFIG_FILE" "$tmp"
cat "$draft" > "$tmp"
mv -f "$tmp" "$CONFIG_FILE"
rm -f "$draft"
ok '已发布受限草稿；运行 apply-config 使配置生效'
