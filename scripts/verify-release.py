#!/usr/bin/env python3
"""核对应用内的更新配置和发布清单；输出 DMG 签名，供 sign_update 复核。"""
import os
import plistlib
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def verify(directory, app):
    version = os.environ["THREADMARK_VERSION"]
    build = os.environ["THREADMARK_BUILD"]
    base = f"https://github.com/{os.environ['GITHUB_REPOSITORY']}/releases"
    dmg = directory / f"Threadmark-{version}.dmg"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    public_key = Path("Threadmark/sparkle.pub").read_text().strip()
    require(info["CFBundleVersion"] == build, "应用构建号错误")
    require(info["CFBundleShortVersionString"] == version, "应用版本错误")
    require(info["SUPublicEDKey"] == public_key, "应用内更新公钥不匹配")
    require(info["SUFeedURL"] == f"{base}/latest/download/appcast.xml", "应用更新地址不匹配")
    for key in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"):
        require(info.get(key) is True, f"缺少签名校验选项：{key}")
    require((app / "Contents/Frameworks/Sparkle.framework/Sparkle").is_file(), "缺少 Sparkle 框架")

    channel = ET.parse(directory / "appcast.xml").find("channel")
    ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    require(channel is not None and len(channel.findall("item")) == 1, "更新源应只包含一个发行版")
    require(channel.findtext(ns + "bundleIdentifier") == info["CFBundleIdentifier"], "Bundle ID 不一致")
    item = channel.find("item")
    require(item.findtext(ns + "version") == build, "更新源构建号错误")
    require(item.findtext(ns + "shortVersionString") == version, "更新源版本错误")
    enclosure = item.find("enclosure")
    require(enclosure is not None, "缺少更新附件")
    require(enclosure.get("url") == f"{base}/download/v{version}/{dmg.name}", "下载地址错误")
    require(enclosure.get("length") == str(dmg.stat().st_size), "镜像长度不一致")
    signature = enclosure.get(ns + "edSignature")
    require(signature, "缺少更新签名")
    return signature


if __name__ == "__main__":
    default_app = Path("Threadmark/build/distribution/Build/Products/Release/Threadmark.app")
    print(verify(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) > 2 else default_app))
