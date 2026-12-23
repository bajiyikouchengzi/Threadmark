<p align="center">
  <img src="Threadmark-icon-preview.png" alt="Threadmark" width="112">
</p>

<h1 align="center">Threadmark</h1>

<p align="center">
  在 Mac 上找回 AI 编程对话，从上次停下的地方继续。
</p>

<p align="center">
  <a href="https://github.com/bajiyikouchengzi/Threadmark/actions/workflows/macos.yml"><img src="https://github.com/bajiyikouchengzi/Threadmark/actions/workflows/macos.yml/badge.svg" alt="macOS 构建与测试"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-252934" alt="macOS 14 或更高版本">
  <img src="https://img.shields.io/badge/SwiftUI-native-ED653F" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-425BC0" alt="MIT 许可"></a>
</p>

<p align="center">
  <a href="https://github.com/bajiyikouchengzi/Threadmark/releases/latest">下载 DMG</a> ·
  <a href="docs/PRODUCT.md">使用指南</a> ·
  <a href="docs/PRICING.md">计费规则</a> ·
  <a href="docs/PRIVACY.md">隐私与数据</a> ·
  <a href="docs/DEVELOPMENT.md">开发文档</a> ·
  <a href="CHANGELOG.md">更新记录</a>
</p>

Threadmark 是一款原生 macOS 会话管理工具，把 **Claude Code / Desktop、Codex、Grok、OpenCode 和 Antigravity** 的本地记录放在同一个可搜索的会话库里。记得一段报错，却忘了在哪个工具里讨论过？按 **⌘K**，输入原文片段，就能从结果跳回那条消息。

它不提供聊天服务，不要求 API Key。默认构建在本机完成索引、搜索和用量统计。

![会话库：按项目和来源筛选，在右侧阅读 Markdown 对话及代码](docs/images/library.png)

## 下载安装

**[下载最新版本 · GitHub Releases](https://github.com/bajiyikouchengzi/Threadmark/releases/latest)** ｜ macOS 14+，同一份 DMG 支持 Apple Silicon 和 Intel。

1. 从最新 Release 下载 `Threadmark-版本号.dmg`，打开后将 **Threadmark** 拖入「应用程序」。不要直接在磁盘镜像里长期运行。
2. 从「应用程序」启动。当前版本采用本地签名，**未经过 Apple Developer ID 签名和公证**。若提示无法验证开发者，确认下载来源及校验值后，前往「系统设置 → 隐私与安全性 → 安全性」，为 Threadmark 选择「仍要打开」。该选项在首次尝试打开后约一小时内可用。[Apple 官方说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)
3. 发布版默认自动检查更新，发现新版本时提示。也可从「Threadmark → 检查更新…」手动检查，或在「设置 → 通用 → 应用更新」开启自动下载安装。**旧源码构建需要先手动安装一版 DMG。**

<details>
<summary>如何核对下载文件？</summary>

下载同一 Release 中的 DMG 和同名 `.dmg.sha256`，在下载目录运行以下命令（以 v0.4.1 为例）：

```bash
shasum -a 256 -c Threadmark-0.4.1.dmg.sha256
```

应显示 `OK`。若校验失败或系统报告恶意软件，请停止安装。`appcast.xml` 供 Sparkle 读取，不需要手动安装。

</details>

## 从源码运行

仅开发者需要完整 Xcode（推荐 26 或更新版本）、[Homebrew](https://brew.sh/) 和 Git。

```bash
git clone https://github.com/bajiyikouchengzi/Threadmark.git
cd Threadmark
brew install xcodegen zstd
./scripts/build.sh Release
open "Threadmark/build/Build/Products/Release/Threadmark.app"
```

XcodeGen 用来生成工程。读取压缩的 Codex 会话需要额外安装 zstd（包括 DMG 版），其他来源不依赖它。首次启动会自动扫描默认路径。在「设置 → 数据源」核对目录、关闭不需要的来源，然后点击「重新扫描」。

## 找到、读懂、继续

| 想做什么 | 如何操作 |
| --- | --- |
| 跨工具找一段代码或报错 | 应用内按 **⌘K**，其他应用中按 **⌥⇧Space**。输入后用 ↑ ↓ 选择，回车打开 |
| 只看自己的提问 | 按 **⌘⇧F** 选择「我的消息」，或在搜索框输入 `in:user` 加关键词 |
| 阅读长对话 | 用对话大纲跳转，按 **⌘F** 在当前会话查找。阅读位置自动保存，支持标签页和独立窗口 |
| 整理重要记录 | 为会话置顶、收藏、加标签或备注，也可以把常用查询保存在侧栏 |
| 继续同一个任务 | 在原项目目录恢复 CLI 会话；换工具时，先审阅并编辑上下文摘录，再手动粘贴到新对话 |
| 查看成本 | 按 **⌘3** 查看平台、模型、项目和时间分布，或在单条会话的「用量」页查看明细 |

### 可以直接试的查询

```text
in:assistant request_id
provider:codex project:"Nova Studio" is:pinned
in:user case:yes SwiftUI
in:assistant regex:yes -- HTTP\s+5[0-9]{2}
```

列表搜索会叠加侧栏筛选，快速搜索则查找整个会话库。[全部搜索条件与快捷键 →](docs/PRODUCT.md)

### 总览与费用

点击热力图中的活跃日查看当天的模型明细。费用优先采用日志金额，缺失时按本地价格库估算；未知价格单独列为「未计价」，不当作免费。支持请求数、缓存命中率、长上下文阶梯计价、模型映射、渠道倍率和 Magpie 请求 CSV 对账。[如何核对费用 →](docs/PRICING.md)

| 近期活动与用量热力图 | 用量与费用 · 深色外观 |
| :---: | :---: |
| [![总览](docs/images/overview.png)](docs/images/overview.png) | [![用量趋势与计费明细](docs/images/usage.png)](docs/images/usage.png) |

以上截图均由模拟数据生成。

## 数据边界

- **整理与隐藏**：五个平台都可在本机整理及隐藏会话。Codex、Grok、OpenCode 和 Antigravity 的改名、归档默认不写回，单独选择「写入…」才会尝试同步支持的字段。
- **移入回收站**：在已适配的存储结构上，会移动真实会话文件或移除对应数据库行。请先退出原客户端并备份。Claude 新备份默认保留 14 天；旧版备份和其他平台的备份仅手动清理。遇到冲突或未支持的格式时请改用隐藏。[管理能力与限制](docs/PRIVACY.md#写入删除与恢复)
- **全文索引和导出**：可见正文默认写入本机 SQLite；ZIP 可能包含原始日志。分享前请检查项目路径、代码及敏感信息。
- **网络**：手动更新单价时下载公开的 LiteLLM 价格表。DMG 版默认向 GitHub Releases 检查应用更新，可在设置中关闭。普通源码构建不启用更新组件。

Threadmark 是独立项目，不隶属于上述平台。它只能展示本机存在且可解析的记录，不能恢复仅保存在云端的对话。详见[读取路径、写入范围与恢复说明](docs/PRIVACY.md)。

## 参与开发

运行 `./scripts/test.sh` 执行隔离测试。提交问题前请参阅[贡献指南](CONTRIBUTING.md)，使用合成样本替代私人会话。工程结构、价格快照生成与可选更新构建见[开发文档](docs/DEVELOPMENT.md)。

## 许可与致谢

项目代码采用 [MIT 许可证](LICENSE)。品牌图标来自 [Lobe Icons](https://github.com/lobehub/lobe-icons)（[许可](Threadmark/Threadmark/LobeIcons-LICENSE.txt)），离线价格来自 [LiteLLM](https://github.com/BerriAI/litellm)（[许可](Threadmark/Threadmark/LiteLLM-LICENSE.txt)）。可选更新框架为 [Sparkle](https://sparkle-project.org/)。各品牌商标归各自权利人所有。另见[图标与资源来源](docs/ICON.md)。
