#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP="${1:-Threadmark/build/distribution/Build/Products/Release/Threadmark.app}"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || "$VERSION" != "${THREADMARK_VERSION:-$VERSION}" ]]; then
  echo "应用版本与标签不符：$VERSION" >&2
  exit 1
fi

codesign --verify --deep --strict "$APP"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Threadmark")"
for arch in arm64 x86_64; do
  if [[ " $ARCHS " != *" $arch "* ]]; then
    echo "缺少目标架构：$arch" >&2
    exit 1
  fi
done

# 每个版本独立目录，签名时只处理本次生成的镜像。
OUT="$ROOT/Threadmark/build/releases/$VERSION"
mkdir -p "$OUT"
STAGE="$(mktemp -d "$ROOT/Threadmark/build/dmg.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Threadmark.app"
ln -s /Applications "$STAGE/Applications"
IMAGE="Threadmark-$VERSION.dmg"

hdiutil create -ov -volname Threadmark -fs HFS+ -format UDZO \
  -srcfolder "$STAGE" "$OUT/$IMAGE"
hdiutil verify "$OUT/$IMAGE"

# 挂载验证最终产物，不只验证打包前的中间目录。
MOUNT="$(mktemp -d)"
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$OUT/$IMAGE"
trap 'hdiutil detach "$MOUNT"; rmdir "$MOUNT"; rm -rf "$STAGE"' EXIT
test "$(readlink "$MOUNT/Applications")" = "/Applications"
codesign --verify --deep --strict "$MOUNT/Threadmark.app"
python3 scripts/smoke-release.py "$MOUNT/Threadmark.app"

cd "$OUT"
shasum -a 256 "$IMAGE" > "$IMAGE.sha256"
shasum -a 256 -c "$IMAGE.sha256"
