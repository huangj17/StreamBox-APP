# StreamBox

液态玻璃风格的跨平台流媒体播放器，对接 TVBox 生态片源和 WebDAV / Emby / Jellyfin 私人媒体服务器。以电视、电视盒子和投影仪的遥控器操作为优先，同时适配桌面键鼠与手机触摸。全平台直接使用 CMS 接口；Android TV 和 Android 手机还可在本机运行 JAR/DEX Spider 插件，无需独立后端。

## 下载

当前版本 **v0.11.0**（[更新内容](CHANGELOG.md#v0110--2026-12-15)）：

| 平台 | 安装包 | 说明 |
| --- | --- | --- |
| Android TV / Android 手机 | [StreamBox-v0.11.0-android.apk](https://github.com/huangj17/StreamBox-APP/releases/download/v0.11.0/StreamBox-v0.11.0-android.apk) | 安装后可在「设置 → 关于 → 软件更新」在线升级 |
| Windows | [StreamBox-v0.11.0-windows.zip](https://github.com/huangj17/StreamBox-APP/releases/download/v0.11.0/StreamBox-v0.11.0-windows.zip) | 解压后运行 `streambox.exe`；「软件更新」检查到新版本时会打开下载页面 |
| macOS | [StreamBox-v0.11.0-macos.zip](https://github.com/huangj17/StreamBox-APP/releases/download/v0.11.0/StreamBox-v0.11.0-macos.zip) | 未经 Apple 公证，首次打开被拦截时，在「系统设置 → 隐私与安全性」中选择「仍要打开」 |

历史版本见 [Releases](https://github.com/huangj17/StreamBox-APP/releases)。

## 页面与交互

- **液态玻璃界面**：顶部玻璃导航统一首页、片库、直播、我的、搜索、设置六个分区，焦点停在分区上即切换；页面背景跟随焦点换成当前片子的剧照。
- **首页与详情**：主推区、继续观看和分类内容行；详情页按需跨站搜索同名片源，播放出错自动换线路或站点并说明原因。
- **聚合搜索**：拼音首字母键盘、「大家都在搜」和扫码用手机输入；Android 支持遥控器语音键或键盘上的「语音输入」语音搜索。
- **遥控播放**：底部集中显示时间轴和常用操作，选集、线路、音轨、字幕和弹幕在侧栏；左右键调整进度（按住加速），松手自动跳转；电脑上进度条可以拖动。
- **DLNA 投屏**：手机和电脑可向同一网络里的电视投屏，遥控播放、进度、选集和音量；Android TV 版也能接收投屏。详见[投屏指南](docs/streambox/cast.md)。
- **私人媒体服务器**：WebDAV、Emby、Jellyfin 作为配置源接入；使用时首页、片库、搜索和「我的」都换成服务器的内容，播放进度以服务器为准。
- **磁力索引（电脑版）**：macOS 和 Windows 可以把影视索引站作为片源，边下边播其中的磁力资源；资源不行时自动换下一条，进度记在本机。
- **电视直播**：频道列表加右侧预览，确认键全屏播放；有节目单时显示正在播出和后面两档。直播源在「设置 → 直播源」单独管理，点播换成私人服务器时直播照常可看。
- **片源管理**：「设置 → 配置源」按公共片源和每个私人服务器分页；确认片源行即可设置首页、启停片源或重新检测。健康检测最多 6 个片源同时进行，完成即补位，单源 12 秒超时，并显示接口和起播耗时。

具体操作见 [客户端使用方法与遥控器指南](client/README.md#使用方法)。

## 预览

以下为 2026-12-07 在 macOS 运行 v0.9.0 Release 版截取的真实页面，使用公共片源。截图展示宽屏布局；TV 遥控器与系统输入法仍需实机验收。

![首页：顶部玻璃导航、继续观看与剧照背景](client/assets/screenshots/home.jpg)

| 搜索：拼音键盘与跨站结果 | 详情：剧照背景、片源线路与选集 |
| --- | --- |
| ![搜索结果页面](client/assets/screenshots/search.jpg) | ![详情页面](client/assets/screenshots/detail.jpg) |
| 播放：时间轴与常用操作集中在底部 | 播放侧栏：倍速、线路、音量与硬件解码 |
| ![播放控制页面](client/assets/screenshots/player.jpg) | ![播放设置侧栏](client/assets/screenshots/player-settings.jpg) |
| 直播：频道列表与右侧频道信息 | 直播全屏：分组频道面板 |
| ![直播页面](client/assets/screenshots/live.jpg) | ![直播全屏与频道面板](client/assets/screenshots/live-player.jpg) |
| 设置 › 配置源：公共片源与私人服务器分页 | 设置 › 直播源：M3U 订阅单独管理 |
| ![片源管理页面](client/assets/screenshots/sources.jpg) | ![直播源设置页面](client/assets/screenshots/settings-live.jpg) |

点击图片可查看大图。[截图说明](client/assets/screenshots/README.md)。

### 早期版本演示视频

<video src="https://github.com/huangj17/StreamBox-APP/raw/main/client/assets/StreamBox.mp4" controls width="720"></video>

> 视频保留早期版本的操作演示，当前界面以上方截图为准。如未在 GitHub 网页内联播放，可点击 [此处下载查看](client/assets/StreamBox.mp4)。

## 仓库结构

| 目录          | 说明                                  | 技术栈                              | README                                       |
| ------------- | ------------------------------------- | ----------------------------------- | -------------------------------------------- |
| `client/`     | Flutter 客户端（主应用）              | Flutter/Dart + Riverpod + media_kit | [client/README.md](client/README.md)         |
| `client/android/` | Android 本机 Spider 宿主 | Kotlin + Android DEX / JNI | [原生宿主说明](client/android/README.md) |

## 片源架构

```text
全平台 StreamBox ──HTTPS──> CMS 接口 ──> 播放器
Android StreamBox ──原生通道──> 本机 Spider 进程 ──> 播放器
```

CMS 可在所有平台显示和使用。`csp_` JAR 站点只在 Android 上显示，插件按需下载、校验与加载。
例外是已移植为 Dart 的内置插件（目前为 `csp_Jianpian` 荐片）：全平台可用，不下载 JAR。
其他平台导入混合 TVBox 配置后仅显示其中的 CMS 站点。JS/Python 运行时尚未接入。
Android 插件媒体代理只监听本机，目录、搜索和解析不经过外部服务器。

## 快速开始

```bash
./dev.sh                         # 启动 macOS 客户端
DEVICE=<Android设备ID> ./dev.sh   # 启动 Android 客户端
./dev.sh test                    # 静态检查与 Flutter 测试
./dev.sh test-android            # Android 原生单元测试
./dev.sh build apk --debug --target-platform android-arm64
```

也可在 `client/` 中执行 `flutter pub get` 和 `flutter run -d <设备ID>`。
Android JAR 配置、兼容范围及验收步骤见 [原生宿主说明](client/android/README.md)。

### 官方片源远程配置（免重新安装）

安装支持远程配置的客户端后，只需维护服务器上的一个 JSON 文件，即可更新配置源与片源的地址、顺序和上下架状态。启动时后台同步，前台每 30 分钟检查，也可在「设置 → 配置源管理」中更新所选配置源；网络失败时继续使用缓存，用户自定义源不被清理。

客户端不再内置暴风、红牛两个兜底源；首次未同步成功且没有缓存时，官方列表为空，需联网同步或添加自定义源。

片源页只展示简短同步状态；版本、地址、检查频率和完整错误可从「详情」查看。启动时会一次性移除已被官方缓存覆盖的重复 OuonnkiTV Lite 订阅，保留原地址、缓存及片源偏好，仍可手动重新添加恢复；含独有片源的订阅不受影响。

默认地址：[官方片源配置](http://1.14.171.39/streambox/sources.json)。支持 `title/data` 数组，顶层每一项作为独立配置源，`data` 可为内嵌 CMS 列表或远程订阅 URL；无需手动填写版本号，并兼容旧片源数组及对象格式。片源页只显示实际配置源，搜索继续合并重复站点。升级会将先前的 HTTPS 官方订阅迁移回此 IP，保留缓存和自定义源。当前入口使用 HTTP 明文传输，存在被篡改风险；仅固定官方配置入口保留 HTTP 兼容；CMS 和自定义订阅的地址限制保持不变。完整官方列表：[deploy/streambox/sources.json](deploy/streambox/sources.json)。上传路径、字段说明、发布校验、回滚和安全边界见 [远程配置部署指南](deploy/streambox/README.md)。

### 直播订阅远程配置

直播使用独立的 [live_sources.json](http://1.14.171.39/streambox/live_sources.json)，与点播 `sources.json` 分开维护。
预置 Guovin IPv4 与 ngo5 IPv4／IPv6，支持 M3U 分组和同频道多线路；配置更新保留自定义订阅、移除偏好与观看记录。
直播配置与点播片源互不影响：点播用私人服务器时，直播照常同步、照常可看。
客户端启动、进入直播与前台恢复时检查配置，前台每 30 分钟同步；也可在「设置 → 直播源」或直播页的「直播设置」里立即更新。
进入直播焦点落在上次看的频道，确认键全屏播放；配置与频道下载失败时继续使用缓存。IPv6 视频需要相应网络支持。
节目单读取配置里的 `epgUrls`（XMLTV），直播页显示正在播出和后面两档，可以预约提醒。
格式、上传与验证步骤见 [直播配置部署指南](deploy/streambox/LIVE_SOURCES.md)。

### 旧 Bridge 迁移

独立 JVM Bridge 已移除，官方列表不再包含其三个远程接口。客户端升级时过滤旧接口和缓存的
Gateway 元数据，清理已保存的 Bridge 订阅。CMS、自定义 TVBox 配置以及历史/收藏记录保留；
原 Bridge 的历史记录不会自动映射到另一份插件，需要导入相应 Android TVBox 配置后重新选源。
只有 JAR 站点的配置在非 Android 设备上显示为空，混合配置中的 CMS 仍然可用。

## 环境要求

Flutter / Dart 按 `client/pubspec.yaml` 的 SDK 约束安装。Android 构建需要 Android SDK 和 JDK 17+；
macOS 构建需要 Xcode / CocoaPods。Android 本机插件无需安装或启动独立服务器。

## 更新日志

各版本变更见 [CHANGELOG.md](CHANGELOG.md)，发布产物见 [Releases](https://github.com/huangj17/StreamBox-APP/releases)。

## 贡献

欢迎 Issue 和 PR。提交前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)：

- Bug / 功能建议走 [Issues](https://github.com/huangj17/StreamBox-APP/issues)，使用对应模板
- 较大改动先开 Issue 讨论再写代码
- `main` 分支受保护，所有改动须通过 PR + 1 个 approval

## 许可证

[MIT License](LICENSE)。本项目仅作技术研究与学习用途，使用者需自行确保所接入的内容源合法合规，与本项目作者无关。
