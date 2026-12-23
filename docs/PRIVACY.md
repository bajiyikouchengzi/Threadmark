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

扫描和预览以只读方式访问来源。扫描不会读取这些目录里的凭证、`auth.json` 或 OpenCode 的 `credential` 表。压缩的 Codex `.jsonl.zst` 需要本机有 `zstd` 才能解析标题和预览；没有 `zstd` 时仍会列出文件。

Antigravity 默认扫描 `~/.gemini` 下的三个客户端目录。可在设置里关闭扫描或指定单个客户端目录，然后点击「重新扫描」。摘要库提供标题、工作区和最近活动时间；消息优先读取 `transcript_full.jsonl`，其次读取 `transcript.jsonl`。没有日志时仅展示可用的会话信息，单会话二进制文件仅用于定位和统计大小。预览、全文索引和导出只包含用户提问与助手回复；ZIP 内为 Markdown 和 JSON，不附带原始日志或数据库。

## 本机存储

为让旧版用户继续使用原来的设置和索引，应用保留 Bundle ID `com.local.ClaudeSessionManager`，应用数据根目录为 `~/Library/Application Support/ClaudeSessionManager/`。

| 文件或目录 | 用途 |
| --- | --- |
| `settings.json` | 数据源路径、索引选项和回收站策略 |
| `index.sqlite` 及 SQLite 辅助文件 | 会话元数据、全文索引、消息边界、文件指纹和用量样本 |
| `overlays.json` | 置顶、收藏、标签、备注、隐藏、标题与归档覆盖、阅读位置 |
| `Trash/` | 回收站清单及暂存的源文件 |
| `audit.log` | 部分操作记录，可能包含路径、标题与会话标识 |
| `LiteLLM-prices.plist` | 手动更新或导入的模型价格快照 |

系统偏好设置还保存主题、快捷键、常用搜索、最近搜索和本机计价规则。全文默认开启；关闭后重新扫描会移除可检索的正文，保留元数据和用量样本。关闭搜索历史会清空最近搜索，不影响主动保存的常用搜索。上述操作不是磁盘安全擦除。索引、覆盖文件和导出物不提供应用层加密。

## 写入、删除与恢复

### 先区分三种操作

- **仅在 Threadmark 隐藏**：保留源文件、本机索引和用量统计。隐藏不会销毁数据，不能用来保护敏感信息。侧栏「已隐藏」可取消隐藏。
- **改名与归档**：Claude 会尝试更新已有 Desktop 元数据。其他来源默认只设置本机覆盖，单独选择「写入…」并确认才会修改来源。恢复来源标题与归档状态只清除本机覆盖，不会撤销之前已写回的更改。
- **移入回收站**：针对真实的本机记录，不向云端发送删除请求。只应在原程序、相关 CLI、同步进程均停止并另外备份之后使用。批量操作逐条执行，成功项不会因其他会话失败而撤销。

### 各平台的支持范围

| 来源 | 显式写回 | 回收与恢复的范围 |
| --- | --- | --- |
| Claude | Desktop 标题、归档状态（有对应元数据时） | 原有元数据、日志及删除标记流程 |
| Codex | 通过本地 [App Server](https://developers.openai.com/codex/app-server/) 改标题；归档与取消归档还须能够核对父子关系 | 通过 UUID 与日志头双重确认的单个 rollout；若存在状态库，同时备份已识别的线程及关联行。不调用永久删除 API，不重写共享的追加式标题索引 |
| Grok | 已识别的 `summary.json` 标题；归档仅本机生效 | 移动会话子目录，包括聊天、用量和隐藏文件，不移动项目目录 |
| OpenCode | 本地数据库中的标题、归档时间 | 在事务中备份和移除目标会话、消息、消息片段、待办和分享行，不替换整个共享数据库 |
| Antigravity | 结构匹配且可唯一定位的摘要标题与归档字段 | 匹配 ID 的 `brain` 目录、会话容器和摘要/全文索引行。多份摘要库同 ID、关联子任务、活动数据库边车文件等情况会停止处理 |

这些工具的本地格式可能随版本变化。写回和恢复不等同于官方云端同步。未适配的结构、缺失的来源、正在写入的文件、可疑路径和部分父子会话会被拒绝；应用不能保证检测所有仍持有文件句柄的进程。Codex 的名称或其他客户端缓存可能在原应用中暂时可见。压缩的 Codex 日志须先安装 zstd。

### 回收站保护

1. 先检查确认时选中的对象、路径归属、活动状态和冲突。最近两分钟活跃的会话会跳过，不提供强制删除入口。
2. 五个平台的新备份统一使用独立清单 `Trash/managed-v1.json`。文件先复制并以 SHA-256 校验，再通过同卷、不覆盖的原子移动保留原件；不支持跨卷移动。数据库只备份指定会话的相关行，不复制整个共享库。文件系统和数据库之间不存在共同的原子事务，程序通过收据、事务和逆向回滚保护中断现场。
3. 恢复时检查文件摘要、原路径、数据库身份与结构、键冲突及恢复结果。数据库已迁移、来源配置已替换、原位置已有内容或备份损坏时，不要删除副本。请先在回收站右键查看备份，恢复正确的数据源配置后再试。
4. 中断项受保护，不自动清理。若出现「操作中断」或回滚冲突，请退出所有相关程序，复制整个回收站目录留存，依据独立收据核对来源。不要直接覆盖共享数据库。
5. Claude 新备份默认保留 14 天，启动时只清理通过收据与内容校验的过期项。其他平台和旧版无收据备份只手动清理。永久清理针对回收站副本，不应作为消除所有客户端缓存或云端数据的手段。备份可能包含未脱敏的原始日志，且会额外占用磁盘空间。

## 哪些内容可能离开本机

- **普通源码构建**默认不联网。点击「从 GitHub 更新」才会请求 LiteLLM 的公开价格表，不上传会话列表或用量。支持本地 JSON 导入。
- **GitHub Releases 的 DMG 版**默认由 Sparkle 通过 HTTPS 请求 GitHub 的更新清单，下载更新前后验证清单和镜像签名。更新请求不包含会话正文或用量。可在「设置 → 通用 → 应用更新」关闭自动检查。开发者配置见[发布说明](RELEASING.md)。
- **导出**：Markdown 和 JSON 包含项目元数据、会话 ID 及可见消息，正文读取设有 50 MiB 上限。ZIP 可能另含原始日志及元数据，内容可能多于预览。Antigravity 的 ZIP 不附原始日志，OpenCode 不复制整个数据库。
- **接续与外部工具**：复制操作会写入系统剪贴板，可能受系统通用剪贴板或剪贴板管理器影响。启动 CLI、编辑器或打开网页后，外部工具遵循自己的网络与数据策略。请先检查目标目录、命令和摘录。
- **反馈问题**：只提交合成样本。不要上传真实日志、索引、原始 ZIP、密钥或带有客户信息的截图。
