#!/bin/bash
# Offline API settings contract. No network calls; synthetic non-credentials only.
set -eu
root=${1:?checkout path}
. "$root/macos/scripts/common.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
CONFIG_FILE="$tmp/config.yaml"
urlencode() { printf '%s' fixture; }
curl() { printf '%s\n' "$@" >"$tmp/captured"; }
expect() {
  local method="$1" host="$2" data="$3" path
  if [ "$method" = get ]; then api_get /version; path=/version; else api_select fixture inert; path=/proxies/fixture; fi
  grep -Fxq "http://$host$path" "$tmp/captured"
  grep -Fxq "Authorization: Bearer $data" "$tmp/captured"
  if [ -f "$root/macos/scripts/read-controller-settings.sh" ]; then
    local request_controller request_auth
    . "$root/macos/scripts/read-controller-settings.sh"
    read_controller_settings "$CONFIG_FILE"
    [ "$request_controller" = "$host" ] && [ "$request_auth" = "$data" ]
  fi
}
for method in get select; do
  printf 'unrelated: true\n' >"$CONFIG_FILE"; expect "$method" 127.0.0.1:9097 ''
  printf 'secret: "fixture one" # note\r\nsecret: second\nexternal-controller: 127.0.0.1:8123\r\n' >"$CONFIG_FILE"
  expect "$method" 127.0.0.1:8123 'fixture one'
  printf 'external-controller: 127.0.0.1:8124\nexternal-controller: ignored\nsecret: fixture two\n' >"$CONFIG_FILE"
  expect "$method" 127.0.0.1:8124 'fixture two'
  printf 'secret: ""\nexternal-controller: \nsecret: ignored\nexternal-controller: ignored\n' >"$CONFIG_FILE"
  expect "$method" 127.0.0.1:9097 ''
  printf "secret: 'single-quoted'\n" >"$CONFIG_FILE"; expect "$method" 127.0.0.1:9097 "'single-quoted'"
done
printf '%s\n' 'PASS 10 isolated GET/PUT argument-parity cases'
