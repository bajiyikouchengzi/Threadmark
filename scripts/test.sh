#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Threadmark"
mkdir -p build
xcodegen generate
xcodebuild \
  -scheme Threadmark \
  -configuration Debug \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  build-for-testing

# 测试宿主也会启动扫描和清理过期回收站，使用独立用户目录，避免触碰真实数据。
TEST_HOME="$(mktemp -d "$PWD/build/ThreadmarkTests.XXXXXXXX")"
trap 'rm -rf "$TEST_HOME"' EXIT
export TEST_HOME
python3 - <<'PY'
import json
import os
import plistlib
from pathlib import Path

home = Path(os.environ["TEST_HOME"])
support = home / "Library/Application Support/ClaudeSessionManager"
support.mkdir(parents=True)
settings = {
    "claudeConfigDir": str(home),
    "claudeDesktopSupportDir": str(home),
    "scanBothDesktopVariants": False,
    "scanCodex": False,
    "scanAntigravity": False,
    "scanGrok": False,
    "scanOpenCode": False,
    "watchForChanges": False,
}
(support / "settings.json").write_text(json.dumps(settings))
products = Path("build/Build/Products")
source = max(products.glob("Threadmark_*.xctestrun"), key=lambda item: item.stat().st_mtime)
run = plistlib.loads(source.read_bytes())
run["ThreadmarkTests"]["EnvironmentVariables"].update({
    "HOME": str(home),
    "CFFIXED_USER_HOME": str(home),
})
(products / "isolated.xctestrun").write_bytes(plistlib.dumps(run))
PY

xcodebuild test-without-building \
  -xctestrun build/Build/Products/isolated.xctestrun \
  -destination "platform=macOS,arch=$(uname -m)"
