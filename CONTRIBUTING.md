# 参与 Threadmark

欢迎提交中文或英文 Issue 和 Pull Request。适配某个客户端的新日志格式时，一小段可复现问题的**合成数据**比完整日志更有帮助。

## 报告问题

在 [Issues](https://github.com/bajiyikouchengzi/Threadmark/issues) 搜索相似报告，然后提供：

1. macOS、芯片架构、Threadmark 版本或提交号，相关客户端名称与版本。
2. 最短复现步骤、期望结果、实际结果。搜索问题请说明「全文」开关和筛选条件。
3. 必要时附上自造的几行 JSONL、模拟数据库结构或打码截图。不要上传真实对话、用户名、绝对路径、索引、凭证或 ZIP。

涉及隐私泄露或安全问题，请先阅读[安全报告说明](SECURITY.md)。

## 本地开发

先从自己的 fork 创建主题分支。完整说明见[开发文档](docs/DEVELOPMENT.md)。

```bash
brew install xcodegen zstd
./scripts/build.sh Debug
./scripts/test.sh
git diff --check
```

- 工程由 XcodeGen 生成。修改目标或构建选项时编辑 `Threadmark/project.yml`，不要提交生成的工程、签名材料或构建产物。
- 保持 Swift 代码易读；为不明显的边界条件添加简短中文注释。不要混入无关格式化。
- 新增日志解析时请覆盖缺少字段、损坏记录和增量刷新。保持外部来源只读，避免把工具输出或不可见推理写入搜索索引。
- 修改删除或恢复逻辑时请同时覆盖源文件变化、恢复冲突和失败回滚。所有测试数据放在临时目录。
- 修改界面时请检查浅色、深色和窄窗口。截图只使用模拟数据。

## 提交 PR

一个 PR 解决一个明确问题。说明变更动机、验证命令和结果、未验证的场景，以及是否需要索引重建或数据迁移。涉及用户操作时同步更新对应文档。
