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

## 签名更新版（可选）

默认构建不下载更新框架，也不绑定任何 GitHub 仓库。发布时按 [Sparkle 官方说明](https://sparkle-project.org/documentation/) 准备 EdDSA 密钥及 HTTPS appcast。仅在构建环境中提供以下变量，不要提交私钥：

- `THREADMARK_FEED_URL`：正式 appcast.xml 地址。
- `THREADMARK_PUBLIC_KEY`：Sparkle 的 Base64 **公钥**。
- `THREADMARK_SIGN_IDENTITY`：用于分发的 Developer ID Application 签名身份。

运行 `./scripts/build.sh Release`。脚本按固定校验值引入 Sparkle 2.11.1，输出在 `Threadmark/build/distribution/Build/Products/Release/`。每次发布递增 CFBundleVersion，完成签名、公证和打包，再用 `Threadmark/build/SparkleSDK/bin/generate_appcast` 生成签名更新描述并发布。更新版在「设置 → 通用」提供手动检查及可选自动检查和下载。真实发布前请用两个不同构建号验证升级。

## 发布检查

- 更新 [Info.plist](../Threadmark/Threadmark/Info.plist)、[project.yml](../Threadmark/project.yml) 的版本和构建号，以及 [CHANGELOG](../CHANGELOG.md)。
- 从干净工作树运行测试和 Release 构建。普通构建采用本地签名，不代表已公证。
- 分发前复核嵌入框架和第三方许可。仅上传经过确认的发布产物，不上传构建目录、私钥、调试日志或用户数据。
