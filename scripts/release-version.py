#!/usr/bin/env python3
"""校验稳定版标签并产生 Xcode 构建参数。"""
import argparse
import re


def version(tag):
    # 与 Sparkle 的数字版本比较保持一致，不把预发布版推到稳定通道。
    if not re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", tag):
        raise ValueError(f"无效标签 {tag!r}，应为 v1.2.3 格式的正式版本")
    return tuple(int(part) for part in tag[1:].split("."))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("tag")
    parser.add_argument("--previous")
    parser.add_argument("--run-number", type=int, required=True)
    args = parser.parse_args()
    try:
        current = version(args.tag)
        if args.previous and current <= version(args.previous):
            raise ValueError("版本号必须高于当前最新正式版")
        if args.run_number < 1:
            raise ValueError("运行编号必须为正整数")
    except ValueError as error:
        parser.error(str(error))

    # 前五个构建号已用于早期本地版本。重跑同一次发布不会改变构建号。
    print(f"THREADMARK_VERSION={args.tag[1:]}")
    print(f"THREADMARK_BUILD={args.run_number + 5}")


if __name__ == "__main__":
    main()
