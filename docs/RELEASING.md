# 发布 Threadmark

[开发文档](DEVELOPMENT.md) · [发布工作流](../.github/workflows/release.yml) · [Releases](https://github.com/bajiyikouchengzi/Threadmark/releases)

## 维护者：发布正式版

仓库已配置 Sparkle 公钥与 Actions Secret。后续发布不需要在本机打包、上传文件或修改更新清单。

1. 先将改动合并到 `main`，更新 [CHANGELOG](../CHANGELOG.md)，确认测试通过。源码版的版本号在 [project.yml](../Threadmark/project.yml)；发布包会自动覆盖。
2. 在已同步的 `main` 创建并推送一个新的稳定版标签。例如：

   ```bash
   git switch main
   git pull --ff-only
   git tag -a v0.4.3 -m "Threadmark v0.4.3"
   git push origin v0.4.3
   ```

3. 在 [Actions → Release](https://github.com/bajiyikouchengzi/Threadmark/actions/workflows/release.yml) 查看进度。仅接受 `v主版本.次版本.修订号`，不接受前导零、预发布后缀或不高于当前 Latest 的版本。标签必须指向 `main` 上已有的提交。
4. 检查最新 Release 有且只有本次生成的三个发布附件（GitHub 自带的源码归档另计）：
   - `Threadmark-X.Y.Z.dmg`：macOS 14+ 通用应用和 Applications 快捷方式。
   - `Threadmark-X.Y.Z.dmg.sha256`：在下载目录运行 `shasum -a 256 -c Threadmark-X.Y.Z.dmg.sha256` 校验。
   - `appcast.xml`：Sparkle 签名清单，指向该标签的固定 DMG 地址。

流水线会在 macOS 上执行隔离测试、构建、检查架构与本地签名、挂载 DMG、在隔离目录启动应用，并校验更新清单和镜像签名。全部通过后才创建 Release。普通 `main` 推送和 PR 不会发布，也不使用更新私钥。

## 版本与更新通道

- `CFBundleShortVersionString` 取标签去掉 `v` 的值。Sparkle 比较的 `CFBundleVersion` 取 Release 工作流运行编号加 5（早期本机构建占用 1–5）。重跑同一工作流的构建号保持不变。重建或迁移工作流前，应先确认下一个构建号大于已发布版本。
- 稳定更新入口是 [latest/download/appcast.xml](https://github.com/bajiyikouchengzi/Threadmark/releases/latest/download/appcast.xml)。每个正式版提供独立、完整的升级包，无需逐个安装中间版本。不要把缺少清单的发行版设为 Latest，也不要手动编辑已签名文件。
- 首个 DMG 版需手动安装。首次发布后，使用下一版验证从旧版「检查更新…」到重新启动的完整过程。不要为测试移动已发布标签。
- Sparkle 的 EdDSA 签名用于验证更新清单及镜像，不替代 Apple 代码签名或公证。本仓库当前采用 ad-hoc 本地签名；由于没有 Apple 团队标识，带 Sparkle 的 ad-hoc 构建不启用 Hardened Runtime。若使用 Developer ID 分发，应配置签名身份、保留 Hardened Runtime，并在签署更新前完成公证和装订。

## 密钥管理

`Threadmark/sparkle.pub` 只包含公钥。专用私钥存放在维护者的 macOS 钥匙串以及 Actions 的 `SPARKLE_PRIVATE_KEY` Secret 中，签名工具从标准输入读取。仅授予可信维护者工作流和标签写入权限，建议对 `main` 和 `v*` 设置仓库规则。不要将私钥写入代码、日志、Issue、构建参数或附件。

首次为 **新的独立 fork** 配置时，使用 [Sparkle 官方工具](https://sparkle-project.org/documentation/) 生成自己的专用密钥。将公钥写入 `Threadmark/sparkle.pub`，将私钥导出到受限临时目录，再通过 `gh secret set SPARKLE_PRIVATE_KEY --repo OWNER/REPO < 临时文件` 写入自己的仓库，随后清理临时文件并妥善备份密钥。不要覆盖已分发应用的密钥，否则旧客户端将无法验证更新。

## 本机复现

从仓库根目录运行下列命令，只生成本机测试版本，不创建 Git 标签或 Release：

```bash
export THREADMARK_VERSION=0.4.2 THREADMARK_BUILD=9
export THREADMARK_FEED_URL=https://github.com/bajiyikouchengzi/Threadmark/releases/latest/download/appcast.xml
export THREADMARK_PUBLIC_KEY="$(cat Threadmark/sparkle.pub)"
./scripts/build.sh Release
./scripts/package-dmg.sh
```

首次构建下载固定版本的 Sparkle SDK，校验 SHA-256 后解压到忽略的构建目录。产物位于 `Threadmark/build/releases/<版本号>/`，正式更新签名由 Actions 完成。普通离线开发继续使用未设置上述环境变量的 `./scripts/build.sh Debug`。

## 出错时

- **运行器排队超时**：在 Actions → Release → Run workflow 选择 main，输入已推送且尚未发布的标签。工作流只构建该标签对应的提交，仍检查 main 历史、版本递增、双架构及签名。新任务会分配新的构建号，无需移动标签。
- **密钥缺失或签名失败**：确认 Secret 名称、对应公钥及工作流权限，禁止跳过校验。若只是临时网络或仓库配置问题，修复后重跑原工作流即可。
- **已存在同名 Release**：先检查公开状态和草稿。不要强推标签或替换已发布的安装包；若需更改代码，发布更高版本。
- **应用检查不到更新**：确认使用 DMG 版而非普通源码版，应用已拖入「应用程序」，Latest 包含签名清单，且清单构建号高于当前版本。
