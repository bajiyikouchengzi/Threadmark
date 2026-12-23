#!/usr/bin/env python3
"""实际启动发布构建，捕获签名校验无法发现的动态库加载错误。"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def smoke_test(app):
    with tempfile.TemporaryDirectory(prefix="ThreadmarkRelease-") as home:
        # 禁用真实数据源、全局快捷键和联网检查，测试不会触碰用户会话。
        support = Path(home) / "Library/Application Support/ClaudeSessionManager"
        support.mkdir(parents=True)
        settings = {
            "claudeConfigDir": home,
            "claudeDesktopSupportDir": home,
            "scanBothDesktopVariants": False,
            "scanCodex": False,
            "scanAntigravity": False,
            "scanGrok": False,
            "scanOpenCode": False,
            "watchForChanges": False,
        }
        (support / "settings.json").write_text(json.dumps(settings))
        process = subprocess.Popen(
            [
                str(app / "Contents/MacOS/Threadmark"),
                "-ApplePersistenceIgnoreState", "YES",
                "-SUEnableAutomaticChecks", "NO",
                "-quickSearchShortcut", "关闭",
            ],
            env=dict(os.environ, HOME=home, CFFIXED_USER_HOME=home),
        )
        try:
            for _ in range(60):
                if process.poll() is not None or (support / "index.sqlite").exists():
                    break
                time.sleep(0.25)
            time.sleep(3)
            if process.poll() is not None or not (support / "index.sqlite").exists():
                raise SystemExit("发布包启动失败或未创建隔离索引。")
            print("发布包启动正常。")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == "__main__":
    smoke_test(Path(sys.argv[1]))
