#!/bin/bash
# Pure, offline boundaries. Test data stays in an anonymous temporary directory.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../macos/scripts/common.sh
. "$root/macos/scripts/common.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/pkg/macos" "$tmp/pkg/scripts" "$tmp/pkg/config"
cp -R "$root/macos/scripts" "$tmp/pkg/macos/"
cp "$root/scripts/verify-asset.sh" "$tmp/pkg/scripts/"
cp "$root/config/config.template.yaml" "$tmp/pkg/config/"
(
    . "$tmp/pkg/macos/scripts/common.sh"
    initialize_private_runtime
    cmp "$CONFIG_FILE" "$CONF_DIR/config.template.yaml"
    printf '\nsecret: fixture-only\nprovider-url: https://fixture.invalid/sample\n# never share test data\n' >>"$CONFIG_FILE"
    bash "$MAC_DIR/scripts/export-config.sh" >"$tmp/export"
    grep -q '^mixed-port: [0-9]' "$tmp/export"
    if grep -Eq 'fixture|https?://|secret:|never share' "$tmp/export"; then exit 1; fi
    cmp "$CONF_DIR/config.template.yaml" "$root/config/config.template.yaml"
    test -z "$(find "$CONFIG_FILE" "$PRIV_DIR" "$BACKUP_DIR" \( -perm -0040 -o -perm -0004 \) -print)"
    git -C "$root" check-ignore -q config/config.yaml
    if git -C "$root" ls-files --error-unmatch config/config.yaml >/dev/null 2>&1; then exit 1; fi
    if secure_service_ancestors >/dev/null; then exit 1; fi
)
secure_node_mode 0 755
if secure_node_mode 501 755 || secure_node_mode 0 775 || secure_node_mode 0 757; then exit 1; fi
printf good > "$tmp/kept"; printf good > "$tmp/part"; digest="$(shasum -a 256 < "$tmp/part")"
printf '%s  sample\n' "${digest%% *}" > "$tmp/manifest"
verify_asset "$tmp/manifest" sample "$tmp/part"
printf fail > "$tmp/part"
if verify_asset "$tmp/manifest" sample "$tmp/part"; then exit 1; fi
[ "$(cat "$tmp/kept")" = good ]
if verify_asset "$tmp/manifest" unknown "$tmp/part"; then exit 1; fi
printf 'PASS: macOS runtime/allowlist, system-root permission fixtures and digest contract.\n'
# Exercise the actual installer and offline packaging scripts against an inert same-length download.
mkdir -p "$tmp/mockbin" "$tmp/pkg/bin" "$tmp/pkg/.github/release"
cat >"$tmp/mockbin/curl" <<'MOCK'
#!/bin/sh
while [ "$#" -gt 1 ]; do if [ "$1" = -o ]; then printf fail > "$2"; exit 0; fi; shift; done
exit 1
MOCK
chmod +x "$tmp/mockbin/curl"
printf good >"$tmp/pkg/bin/mihomo"; chmod 755 "$tmp/pkg/bin/mihomo"
for name in mihomo-darwin-amd64-v1.19.32.gz mihomo-darwin-arm64-v1.19.32.gz mihomo-windows-amd64-v1.19.32.zip; do
    printf '%s  %s\n' "${digest%% *}" "$name"
done > "$tmp/pkg/scripts/trusted-assets.sha256"
if PATH="$tmp/mockbin:$PATH" bash "$tmp/pkg/macos/scripts/prepare.sh" --force --no-pause >"$tmp/prepare.log" 2>&1; then exit 1; fi
grep -q 'SHA-256' "$tmp/prepare.log"
[ "$(cat "$tmp/pkg/bin/mihomo")" = good ]
cp "$root/.github/release/build.sh" "$tmp/pkg/.github/release/"
cp "$root/VERSION" "$tmp/pkg/"; cp "$root/scripts/prepare.ps1" "$tmp/pkg/scripts/"
(
    cd "$tmp/pkg"; git init --quiet; git add VERSION; git -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
    mkdir -p dist; printf prior-release >dist/SHA256SUMS.txt; printf kept > dist/previous-offline.zip
    if PATH="$tmp/mockbin:$PATH" bash .github/release/build.sh >"$tmp/release.log" 2>&1; then exit 1; fi
    grep -q 'SHA-256 mismatch: mihomo-windows-' "$tmp/release.log"
    test "$(cat dist/SHA256SUMS.txt)" = prior-release
    test "$(cat dist/previous-offline.zip)" = kept
    test "$(find dist -type f | wc -l)" -eq 2
)
printf 'PASS: same-length bad asset rejected by actual macOS prepare / release build; prior files kept.\n'
