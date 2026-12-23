#!/usr/bin/env bash
set -euo pipefail

# Intel 运行器使用预装的 zstd，避免 Homebrew 为升级依赖而现场编译整套工具链。
: "${RUNNER_TEMP:?}"
: "${GITHUB_PATH:?}"
zstd --version

# 使用官方双架构二进制，固定版本和摘要，保留 XcodeGen 自带的 SettingPresets。
version=2.49.1
sha=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
tools="$(mktemp -d "$RUNNER_TEMP/threadmark-tools.XXXXXXXX")"
cd "$tools"
curl --fail --silent --show-error --location --retry 3 --proto '=https' \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" \
  -o xcodegen.zip
echo "$sha  xcodegen.zip" | shasum -a 256 -c -
ditto -x -k xcodegen.zip .
./xcodegen/bin/xcodegen --version
echo "$tools/xcodegen/bin" >> "$GITHUB_PATH"
