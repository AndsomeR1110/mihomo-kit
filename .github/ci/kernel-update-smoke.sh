#!/bin/bash
# CI 专用（macOS）：装上真的守护进程（假节点、关 TUN），再由助手热更新内核。要先设好 MIHOMO_BIN_NEW
set -euo pipefail
cd "$(dirname "$0")/../.."
bash macos/scripts/prepare.sh --no-pause
bash .github/ci/fill-dummy-private.sh
sed -i '' '/^tun:/,/^[^ ]/ s/^  enable: true/  enable: false/' config/config.yaml
sudo bash macos/scripts/install-service.sh --no-pause
trap 'sudo bash macos/scripts/uninstall-service.sh --no-pause || true' EXIT
mkdir -p data && printf '{"autostart_set":true}\n' > data/settings.json
(cd kit && KIT_TEST_SERVICE="$OLDPWD" go test -count=1 -run InstalledKernelUpdate -v .)
# 换过又退回之后，prepare 不该说内核被人换过
if bash macos/scripts/prepare.sh --no-pause | grep '不一致'; then exit 1; fi
