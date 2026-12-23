# 开发与发布

[返回首页](../README.md) · [贡献指南](../CONTRIBUTING.md)

## 环境

使用 macOS、完整 Xcode、XcodeGen 和 Python 3。构建目标为 macOS 14 及以上；推荐 Xcode 26 或更高版本以编译 Icon Composer 资源。安装 zstd 以覆盖压缩日志测试。先用 `xcode-select -p` 确认当前工具链指向完整 Xcode。

```bash
brew install xcodegen zstd
./scripts/build.sh Debug
./scripts/test.sh
```

若想在 Xcode 中开发，先在仓库根目录运行：

```bash
(cd Threadmark && xcodegen generate)
open Threadmark/Threadmark.xcodeproj
```

Scheme 为 `Threadmark`，测试目标为 `ThreadmarkTests`。工程文件由 [project.yml](../Threadmark/project.yml) 生成，不提交生成结果。请直接修改 YAML，不要只在 Xcode 图形界面修改构建设置。

## 代码入口

| 位置 | 职责 |
| --- | --- |
| [ThreadmarkApp.swift](../Threadmark/Threadmark/ThreadmarkApp.swift) | 主窗口、独立阅读窗口、命令和应用生命周期 |
| [AppState.swift](../Threadmark/Threadmark/AppState.swift) | 主线程状态、选择与筛选、扫描调度、后台搜索 |
| [Models](../Threadmark/Threadmark/Models) | 会话标识、查询解析、阅读位置、计价规则 |
| [Services](../Threadmark/Threadmark/Services) | 日志解析、SQLite 索引、文件监听、导出与回收站 |
| [Views](../Threadmark/Threadmark/Views) | SwiftUI 界面、AppKit 快速搜索面板和终端设置 |
| [ThreadmarkTests](../Threadmark/ThreadmarkTests) | 合成会话、索引回归、读取安全和界面焦点测试 |

### 从日志到搜索结果

1. `SessionWatcher` 合并文件事件。刷新仍会枚举目录，`ScanCache` 根据文件指纹复用未变的解析结果。
2. `SessionScanner` 合并 Claude Desktop 元数据与 CLI 日志，调用各来源读取器。外部来源的 ID 带平台前缀，避免跨平台冲突。
3. `TranscriptStream` 逐行读取可见正文和用量。OpenCode 从只读 SQLite 连接提取。正文按 UTF-8 字节长度保存角色边界，不为角色检索重复存一份文本。
4. `IndexStore` 在同一事务内应用记录、FTS 和扫描缓存变化。检索优先支持字面子串，角色、正则和区分大小写的检索使用独立只读连接。
5. `OverlayStore` 保存个人整理数据；`UsageStore` 在后台合并用量快照。单价或映射变化不需要重扫日志。

修改缓存结构时检查 `ScanCache.needsBody` 的版本、旧索引迁移和禁用全文后的清理路径。原始日志、索引和个人覆盖信息的边界见[隐私说明](PRIVACY.md)。

## 会话管理

- `ManagedSource` 根据当前配置和平台布局核对 ID、路径及关联文件，`ManagedBackup` 负责独立副本、摘要和同卷转移。不要用原客户端的永久删除调用代替可恢复流程。
- `SessionDatabase` 在写事务里处理已适配表的目标行，不替换整个 SQLite 文件。`TrashService` 对五个平台新建的备份使用独立清单，先登记待完成收据，再执行转移与提交。若发生断电或回滚冲突，保留备份并阻止清理。
- `SourceChange` 只用于用户单独确认的来源写回。默认标题和归档设置使用 `OverlayStore`。隐藏列表与来源索引分离，恢复显示不需要改动原始文件。
- [ManagedTrashTests](../Threadmark/ThreadmarkTests/ManagedTrashTests.swift) 使用临时目录和合成 SQLite，覆盖五平台往返、混合批量、活动跳过、并发锁、恢复冲突、损坏备份和失败回滚。测试环境禁止启动真实 Codex 客户端。

## 验证

运行 [scripts/test.sh](../scripts/test.sh)。它先构建测试宿主，再给测试进程设置临时 HOME 和 CFFIXED_USER_HOME，关闭真实来源扫描与监听。**直接启动 Debug 应用或直接在 Xcode 运行宿主测试，不等同于这套隔离流程。** 需要图形会话的 AppKit 测试请在已登录的 Mac 上运行。

发布前还要在合成数据上检查：首次打开及 Esc 后重开快速搜索、输入法选词与回车、切换会话恢复位置、全文索引开关、恢复文件冲突和深色外观。

## 更新价格快照

随附离线快照从 [LiteLLM 固定版本](https://github.com/BerriAI/litellm/blob/920ab0e7fd924fc1bd1d88362be46276481cdc81/model_prices_and_context_window.json) 提取，保留 4,743 条文本单价。由 Berri AI 提供，见 [许可文件](../Threadmark/Threadmark/LiteLLM-LICENSE.txt)。维护者可在仓库根目录重新生成：

```bash
mkdir -p Threadmark/build
swiftc Threadmark/Threadmark/Models/{PriceCatalog,Usage,Billing,SessionRecord}.swift \
  scripts/PriceSnapshot.swift -o Threadmark/build/price-snapshot
Threadmark/build/price-snapshot model_prices_and_context_window.json \
  2026-12-23T01:19:27Z Threadmark/Threadmark/LiteLLM-prices.plist
```

快照的时间戳应对应实际源文件版本。更新时一起检查上游许可、模型匹配测试、文档中的版本链接和条目数。

## 发布

[发布流程与密钥管理](RELEASING.md) 说明了如何通过版本标签自动构建通用 DMG、验证 Sparkle 更新签名、发布 GitHub Release，以及如何在本机复现。默认源码构建不包含 Sparkle。
