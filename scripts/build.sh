#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$ROOT/Threadmark"
DERIVED="$PROJECT_DIR/build"
CONFIG="${1:-Release}"

cd "$PROJECT_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "需要 xcodegen：brew install xcodegen" >&2
  exit 1
fi

# 普通源码构建保持离线；只有显式提供发布配置时才引入签名更新框架。
SPEC="project.yml"
OPTIONS=()
if [[ "$CONFIG" == Release ]]; then
  # Intel 运行器默认可能只编译本机架构，发布构建始终指定通用 macOS 目标。
  OPTIONS+=(-destination "generic/platform=macOS" "ARCHS=arm64 x86_64" "ONLY_ACTIVE_ARCH=NO")
fi
if [[ -n "${THREADMARK_VERSION:-}" || -n "${THREADMARK_BUILD:-}" ]]; then
  if [[ ! "${THREADMARK_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "${THREADMARK_BUILD:-}" =~ ^[1-9][0-9]*$ ]]; then
    echo "发布版本号或构建号无效。" >&2
    exit 1
  fi
  OPTIONS+=("MARKETING_VERSION=$THREADMARK_VERSION" "CURRENT_PROJECT_VERSION=$THREADMARK_BUILD")
fi
if [[ -n "${THREADMARK_FEED_URL:-}" || -n "${THREADMARK_PUBLIC_KEY:-}" ]]; then
  if [[ "${THREADMARK_FEED_URL:-}" != https://* || -z "${THREADMARK_PUBLIC_KEY:-}" ]]; then
    echo "请同时设置 HTTPS 更新地址及 Sparkle 公钥。" >&2
    exit 1
  fi
  mkdir -p build
  SDK="build/sparkle.zip"
  SHA="a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"
  if [[ ! -f "$SDK" ]]; then
    curl --fail --location --retry 2 --proto '=https' \
      "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip" \
      -o "$SDK.tmp"
    mv "$SDK.tmp" "$SDK"
  fi
  echo "$SHA  $SDK" | shasum -a 256 -c -
  ditto -x -k "$SDK" build/SparkleSDK
  SPEC="project-updates.yml"
  DERIVED="$PROJECT_DIR/build/distribution"
  OPTIONS+=("THREADMARK_FEED_URL=$THREADMARK_FEED_URL" "THREADMARK_PUBLIC_KEY=$THREADMARK_PUBLIC_KEY")
  if [[ -n "${THREADMARK_SIGN_IDENTITY:-}" ]]; then
    OPTIONS+=("CODE_SIGN_IDENTITY=$THREADMARK_SIGN_IDENTITY")
  else
    # 本地签名没有 Team ID，启用团队库验证会导致 dyld 拒绝加载 Sparkle。
    # 指定 Developer ID 的分发包仍使用 project.yml 中的 Hardened Runtime。
    OPTIONS+=("ENABLE_HARDENED_RUNTIME=NO")
  fi
fi

echo "→ 生成 Xcode 工程"
xcodegen generate --spec "$SPEC"

echo "→ 编译 ($CONFIG)"
xcodebuild \
  -scheme Threadmark \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" \
  ${OPTIONS[@]+"${OPTIONS[@]}"} \
  build

APP="$DERIVED/Build/Products/$CONFIG/Threadmark.app"
if [[ "$CONFIG" == Release ]]; then
  archs=" $(lipo -archs "$APP/Contents/MacOS/Threadmark") "
  if [[ "$archs" != *" arm64 "* || "$archs" != *" x86_64 "* ]]; then
    echo "Release 必须同时包含 arm64 和 x86_64，实际架构：$archs" >&2
    exit 1
  fi
fi
echo "✓ 完成: $APP"
echo "  运行: open \"$APP\""
