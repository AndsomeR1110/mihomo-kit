#!/bin/bash
# CI 专用（macOS）：编译菜单栏程序 + 预览代码，画出菜单头部、自建节点窗口、导入窗口，并从窗口里真的保存 / 导入一次。
# 用法：menubar-shots.sh <图片目录>。需要先跑过 prepare.sh（要用内核校验配置）
set -eu
cd "$(dirname "$0")/../.."
KIT=$PWD
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
sed '/^let app = NSApplication.shared$/,$d' macos/menubar/MihomoBar.swift > "$T/main.swift"
cat .github/ci/MenuPreview.swift >> "$T/main.swift"
A="$T/Preview.app/Contents"
mkdir -p "$A/MacOS"
sed "s|__KIT_ROOT__|$KIT|g" macos/menubar/Info.plist > "$A/Info.plist"
xcrun swiftc -target "$(uname -m)-apple-macos12.0" -o "$A/MacOS/MihomoBar" "$T/main.swift"
"$A/MacOS/MihomoBar" "$OUT"
