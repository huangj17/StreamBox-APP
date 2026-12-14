# 贡献指南

感谢关注 StreamBox。本项目接受 Issue、PR 和讨论，请阅读以下流程后参与。

## 提交 Bug / 功能建议

请通过 [Issues](https://github.com/huangj17/StreamBox-APP/issues) 提交，并选择对应模板填写。空白 Issue 已禁用，模板能帮助维护者快速理解和定位问题。

## 提交 Pull Request

### 流程

1. **较大改动先开 Issue 讨论** — 避免重复劳动或方向偏差。Bug 修复或小改动可直接 PR
2. Fork 仓库，从 `main` 创建分支：`git checkout -b feat/your-feature` 或 `fix/your-bug`
3. 完成开发并自测（至少在你目标平台上能跑通）
4. 提交 PR 到 `main`，描述清楚改动内容和动机

### 分支保护

`main` 已开启保护：禁止直接 push、禁止 force push、PR 需至少 1 个 approval、未解决的评论需先回复才能合并。

### Commit 规范

使用 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/)：

| 前缀     | 用途                              |
| -------- | --------------------------------- |
| `feat:`  | 新功能                            |
| `fix:`   | Bug 修复                          |
| `docs:`  | 文档改动                          |
| `refactor:` | 不改变行为的重构              |
| `perf:`  | 性能优化                          |
| `test:`  | 测试相关                          |
| `chore:` | 构建配置、依赖升级等杂项          |
| `ci:`    | CI / Workflow 改动                |

例：`feat(player): support external subtitle loading`

### 代码风格

- **Dart** — 遵循 `analysis_options.yaml` 中的 lint 规则，PR 前跑 `dart format .` 和 `flutter analyze`
- **Kotlin** — 遵循 [Kotlin Coding Conventions](https://kotlinlang.org/docs/coding-conventions.html)
- 不引入未经讨论的新依赖（影响包体积或维护成本）

### PR 描述

至少说清楚：

- **改了什么** — 涉及的功能或文件范围
- **为什么改** — 关联的 Issue 编号或场景
- **怎么测的** — 用了什么平台、复现步骤

### 发布说明

推送 `v*` 标签后，Release 工作流先创建 GitHub Release 草稿，说明取自 `CHANGELOG.md`
中与标签同名的段落（`## [v0.9.0] — 日期` 到下一个版本标题），再并行构建各平台并上传产物。
因此打 tag 前先写好 CHANGELOG；找不到对应段落时退回 GitHub 自动生成的说明，并在运行日志里给出警告。
Android 的 `update.json` 使用同一份说明。工作流确认各平台产物上传完成后才发布草稿。
构建失败时保留草稿，请在原标签工作流中重跑失败的任务。

### Android 发布签名

标签发布不会回退到 Debug 证书。仓库维护者需要在 GitHub Actions 中配置以下
Repository secrets。标签推送时若配置缺失，会跳过 Android，仅发布桌面包且不标记为
`latest`，避免默认更新地址失效。手动补包缺少配置或签名验证失败时，任务会报错。

| Secret | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | Release keystore 的 Base64 内容 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | Release key alias |
| `ANDROID_KEY_PASSWORD` | Release key 密码 |
| `ANDROID_CERT_SHA256` | 签名证书 SHA-256 指纹（可带或不带冒号） |

证书指纹可通过 `keytool -list -v -keystore release.jks -alias <alias>` 获取。
务必备份 keystore；丢失后将无法为已安装版本提供可直接升级的 APK。

配好后，除了打 tag 会自动出包，也可以在 Actions → Release → Run workflow 里
手动指定一个已有 tag 单独补构建 Android 包并上传到对应 Release（不会动已有的
发布说明和桌面端产物；说明为空时会用 CHANGELOG 补上）。手动补包不会自动公开草稿，
也不会把历史版本提升为 `latest`。命令行等价写法：

```bash
gh workflow run release.yml -f tag=v0.3.0
```

### Android 在线升级

Android Release 会同时生成 `update.json`，用于应用内在线升级。发布前递增
`client/pubspec.yaml` 中的 `versionCode`，标签须与 APK 版本名匹配；操作及镜像部署见
[Android 在线升级](client/ANDROID_UPDATES.md)。

### Gitee 代码与 APK 镜像

GitHub CI 成功后同步代码，Android Release 发布后复制 APK 到 Gitee。
维护者需配置 `GITEE_TOKEN` Repository secret；首次设置、手动补传与同步范围见
[Gitee 同步配置](docs/gitee-sync.md)。

## 行为准则

保持友善与尊重。技术讨论对事不对人，不接受人身攻击或歧视性言论。

## 许可

提交贡献即视为同意以本项目 [MIT License](LICENSE) 授权你的代码。
