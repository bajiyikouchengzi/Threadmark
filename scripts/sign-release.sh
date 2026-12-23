#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
: "${THREADMARK_VERSION:?缺少版本号}"
: "${THREADMARK_BUILD:?缺少构建号}"
: "${GITHUB_REPOSITORY:?缺少目标仓库}"
: "${SPARKLE_PRIVATE_KEY:?请在 GitHub Actions Secrets 中设置 SPARKLE_PRIVATE_KEY}"

# 私钥只通过标准输入交给 Sparkle，不写入参数、磁盘或构建设置。
signing_key="$SPARKLE_PRIVATE_KEY"
unset SPARKLE_PRIVATE_KEY
sparkle() {
  local tool="$1"
  shift
  printf '%s\n' "$signing_key" | "Threadmark/build/SparkleSDK/bin/$tool" --ed-key-file - "$@"
}

OUT="$ROOT/Threadmark/build/releases/$THREADMARK_VERSION"
IMAGE="Threadmark-$THREADMARK_VERSION.dmg"
PREFIX="https://github.com/$GITHUB_REPOSITORY/releases/download/v$THREADMARK_VERSION/"
STAGE="$(mktemp -d "$ROOT/Threadmark/build/appcast.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# 从空目录生成单版本源，避免重跑时复用旧签名。每个版本的 DMG 始终使用固定标签链接。
ln "$OUT/$IMAGE" "$STAGE/$IMAGE"
sparkle generate_appcast --maximum-deltas 0 --download-url-prefix "$PREFIX" "$STAGE"
sparkle sign_update --verify "$STAGE/appcast.xml"
signature="$(python3 scripts/verify-release.py "$STAGE")"
sparkle sign_update --verify "$OUT/$IMAGE" "$signature"
mv "$STAGE/appcast.xml" "$OUT/appcast.xml"
echo "Sparkle 更新源及镜像签名验证通过。"
