#!/usr/bin/env bash
# 生成一把新的更新签名私钥（32 字节随机数，64 位十六进制），只打印一次，不写文件。用法见 docs/RELEASE.md
set -euo pipefail
od -An -tx1 -N32 /dev/urandom | tr -d ' \n'; echo
