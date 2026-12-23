# 隐私与数据边界

[首页](../README.md) · [使用指南](PRODUCT.md) · [报告问题](../CONTRIBUTING.md)

Threadmark 读取本机已有的编程会话，不登录模型服务，不调用推理 API，也不提供云同步。日志本身可能包含代码、路径、终端输出和你在对话中粘贴的敏感信息。不要把本机索引或原始导出包当作已脱敏文件。

## 读取范围

以下是默认路径，实际以「设置 → 数据源」为准。

```text
~/.claude/projects/**/*.jsonl
~/Library/Application Support/Claude-3p/**/local_*.json
~/Library/Application Support/Claude/**/local_*.json
~/.codex/sessions/**/rollout-*.jsonl
~/.codex/archived_sessions/**/rollout-*.jsonl
~/.grok/sessions/<工作目录>/<会话>/{summary.json,chat_history.jsonl,usage.json}
~/.local/share/opencode/opencode.db
~/.gemini/{antigravity,antigravity-ide,antigravity-cli}/conversation_summaries.db
~/.gemini/{antigravity,antigravity-ide,antigravity-cli}/brain/<会话 ID>/.system_generated/logs/transcript{_full,}.jsonl
~/.gemini/{antigravity,antigravity-ide,antigravity-cli}/conversations/<会话 ID>.{db,pb}
```

Codex、Grok、OpenCode、Antigravity 只读。扫描不会读取这些目录里的凭证、`auth.json` 或 OpenCode 的 `credential` 表。压缩的 Codex `.jsonl.zst` 需要本机有 `zstd` 才能解析标题和预览；没有 `zstd` 时仍会列出文件。

Antigravity 默认扫描 `~/.gemini` 下的三个客户端目录。可在设置里关闭扫描或指定单个客户端目录，然后点击「重新扫描」。摘要库提供标题、工作区和最近活动时间；消息优先读取 `transcript_full.jsonl`，其次读取 `transcript.jsonl`。没有日志时仅展示可用的会话信息，单会话二进制文件仅用于定位和统计大小。预览、全文索引和导出只包含用户提问与助手回复；ZIP 内为 Markdown 和 JSON，不附带原始日志或数据库。

## 本机存储

为让旧版用户继续使用原来的设置和索引，应用保留 Bundle ID `com.local.ClaudeSessionManager`，应用数据根目录为 `~/Library/Application Support/ClaudeSessionManager/`。

| 文件或目录 | 用途 |
| --- | --- |
| `settings.json` | 数据源路径、索引选项和回收站策略 |
| `index.sqlite` 及 SQLite 辅助文件 | 会话元数据、全文索引、消息边界、文件指纹和用量样本 |
| `overlays.json` | 置顶、收藏、标签、备注、标题与归档覆盖、阅读位置 |
| `Trash/` | 回收站清单及暂存的源文件 |
| `audit.log` | 部分操作记录，可能包含路径、标题与会话标识 |
| `LiteLLM-prices.plist` | 手动更新或导入的模型价格快照 |

系统偏好设置还保存主题、快捷键、常用搜索、最近搜索和本机计价规则。全文默认开启；关闭后重新扫描会移除可检索的正文，保留元数据和用量样本。关闭搜索历史会清空最近搜索，不影响主动保存的常用搜索。上述操作不是磁盘安全擦除。索引、覆盖文件和导出物不提供应用层加密。

## 写入、删除与恢复

- 仅 Claude 支持改名、归档和移入回收站。改名或归档时，若有对应的 Desktop 元数据，应用会尝试写回，并保存本机覆盖。其他来源的标签、备注和收藏不会改动原始会话。
- 回收站操作会移动真实的 Claude 会话文件，而不是单纯隐藏列表项。应用先复制并校验，再移除原文件；恢复时遇到已有文件会停止，避免覆盖。项目源码不属于删除目标。
- 最近两分钟仍有活动的会话默认跳过，强制处理需要再次确认。批量操作前应先备份，并停止相关客户端的写入。
- 保留期默认 14 天。启动时会清理过期项目。永久删除或清空回收站后无法通过应用恢复。不要把回收站当作备份。

## 哪些内容可能离开本机

- **普通源码构建**默认不联网。点击「从 GitHub 更新」才会请求 LiteLLM 的公开价格表，不上传会话列表或用量。支持本地 JSON 导入。
- **GitHub Releases 的 DMG 版**默认由 Sparkle 通过 HTTPS 请求 GitHub 的更新清单，下载更新前后验证清单和镜像签名。更新请求不包含会话正文或用量。可在「设置 → 通用 → 应用更新」关闭自动检查。开发者配置见[发布说明](RELEASING.md)。
- **导出**：Markdown 和 JSON 包含项目元数据、会话 ID 及可见消息，正文读取设有 50 MiB 上限。ZIP 可能另含原始日志及元数据，内容可能多于预览。Antigravity 的 ZIP 不附原始日志，OpenCode 不复制整个数据库。
- **接续与外部工具**：复制操作会写入系统剪贴板，可能受系统通用剪贴板或剪贴板管理器影响。启动 CLI、编辑器或打开网页后，外部工具遵循自己的网络与数据策略。请先检查目标目录、命令和摘录。
- **反馈问题**：只提交合成样本。不要上传真实日志、索引、原始 ZIP、密钥或带有客户信息的截图。
