# 更新日志

本文件记录 StreamBox 各版本的主要变更。版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)，
完整发布产物见 [Releases](https://github.com/huangj17/StreamBox-APP/releases)。

## [v0.8.0] — 2026-12-01

### 内置荐片插件

- TVBox 配置中的 `csp_Jianpian`（荐片）改由应用内置的 Dart 插件运行，macOS、Windows、iOS 和 Android 均可使用，不再下载 JAR；Android 上也不经过本机插件宿主。
- 按 DNS TXT 记录自动发现荐片接口域名，并行探测镜像；当前镜像失效时自动重新发现一次再重试。
- 只保留可直接播放的 HTTP(S) 线路，过滤需要专用 P2P 引擎的 FTP 线路；播放时附带荐片所需的请求头，不可用线路会自动切换。
- 搜索结果带上年份，可与其他片源的同名作品合并为同一部。
- 片源管理中荐片显示「内置插件」标签。

### 官方片源

- 官方目录新增「荐片」配置源，通过 jsDelivr 读取仓库中的 `deploy/streambox/jianpian.json`；旧版客户端会把它显示为暂不兼容，不影响其他分组。
- 默认片源新增量子、如意、极速、电影天堂、非凡、360 共 6 个 CMS（合计 17 个），移除已停用的 JAR Bridge 条目。

### 已知问题

- 荐片封面及部分 1080P 线路使用国内 CDN 域名，部分网络环境下无法解析，封面显示为文字占位，播放会自动切换到其他线路。

### 验证

- 静态分析和 334 项 Flutter 测试通过，新增荐片适配器测试（镜像发现与失效重试、分类、搜索、详情、播放请求头和年份合并）。
- macOS 客户端实测荐片分类、详情、播放与续播；Android 构建号递增为 9，尚未完成 Android 与 TV 实机验收。

## [v0.7.1] — 2026-11-12

### 搜索修复

- 搜索结果改为逐个片源增量聚合，标题只归一化一次，首批结果立即显示，后续更新最多每 250ms 刷新一次，片源多时不再卡住界面（[#7](https://github.com/huangj17/StreamBox-APP/issues/7)）。
- 离开搜索页时取消进行中的搜索请求。
- 修复 4K 等按 960×540 逻辑分辨率渲染的电视上，搜索结果只排 2 列、卡片超出屏幕导致看不到标题；现在会按可视区高度增加列数，确保整张卡片完整显示（[#8](https://github.com/huangj17/StreamBox-APP/issues/8)）。

### 验证

- 静态分析和 322 项 Flutter 测试通过，新增 960×540 与 1280×720 下搜索卡片完整可见的回归测试。
- Android 构建号递增为 8；TV 布局已通过组件测试验证，尚未完成 TV 实机验收。

## [v0.7.0] — 2026-10-15

### 配置源独立管理

- 官方配置支持 `title/data` 分组，顶层每一项都是独立配置源，可使用内嵌 CMS 列表或远程订阅地址。
- 片源管理只展示实际配置源，移除「全部片源」分组；默认片源与第三方片源分别同步、管理，搜索继续合并重复站点。
- 配置重新排序后保留首页片源、启用偏好、当前选择和遥控器焦点；兼容迁移旧版缓存。
- 配置目录与第三方订阅独立刷新和重试；目录加载失败时显示单独错误，不再生成多余的「官方片源」分组。
- 非 Android 平台对仅包含 JAR 站点的订阅显示兼容性说明；Android TV 和手机继续使用本机插件宿主。

### 验证

- 静态分析、316 项 Flutter 测试和官方配置校验通过，新增分组身份、异步刷新及遥控器焦点回归测试。
- Android 构建号递增为 7；TV 交互已通过键盘与组件测试，尚未完成 TV 实机验收。

## [v0.6.0] — 2026-10-14

### 基础直播

- 新增直播入口、M3U 订阅、频道分组和遥控器切台；进入直播直接全屏播放，重启后恢复上次成功观看的订阅、频道及线路。
- 确认键或左键打开分组频道面板，上下键直接切台；正常播放时控制栏自动收起，订阅管理与刷新收进独立直播设置。
- 同名频道的多个地址合并为备用线路；播放失败或连接、缓冲超过 25 秒时自动依次尝试，全部失败后才提示，支持手动选择线路和重试。
- 预置订阅从独立的 `http://1.14.171.39/streambox/live_sources.json` 加载，包含 Guovin IPv4 与 ngo5 IPv4／IPv6。支持后台同步、手动更新和频道缓存，保留用户订阅、移除偏好及观看记录。
- 直播 JSON 的 HTTP 访问限定指定入口，逐跳校验重定向；M3U 和下载镜像仍要求公开 HTTPS。EPG 节目单后续实现。

### 修复与验证

- 修复启动同步在根组件构建期间修改状态导致的红屏，首次同步安排在首帧之后。
- 静态分析及 292 项 Flutter 测试通过，macOS 和 Android debug 构建通过。
- macOS 实际验证远程配置加载、清单刷新、CCTV-2／3／6 播放、频道恢复和自动备用切线；TV 实机仍待验收。ngo5 视频抽检在当前网络连接失败，清单可加载不代表全部频道可播。

## [v0.5.0] — 2026-10-14

### 聚合搜索与播放

- 同一作品的搜索结果合并展示，按年份、类型及可靠作品 ID 区分重拍和不同季数，保留各站点身份。
- 聚合详情优先加载用户选中的首页片源，其他候选后台加载；支持遥控器手动切源、失败重试与推荐参考，后台结果不抢焦点。
- 跨片源和线路切换时按集数名称匹配，保留当前播放进度；目标缺少对应集数时保留原选择并提示。
- 片源列表按接口身份去重，统一管理共享站点的启用状态，移除一份配置仍保留其他配置引用的站点。

### Android 在线升级

- 设置新增软件更新入口，支持版本检查、更新说明、下载进度、取消重试、安装授权和系统安装。
- 检查和安装前校验包名、版本、大小、SHA-256、签名及设备架构；更新窗口支持遥控器操作和焦点恢复。
- Release 自动生成 `update.json`，沿用原正式签名，Android 构建号递增为 5。

### 发布与架构

- GitHub CI 成功后同步代码到 Gitee，Android 发布成功后同步 APK 与版本说明；附件改为流式上传并增加超时诊断。
- 全平台直接访问 CMS，Android 在本机运行 JAR/DEX Spider；移除独立 JVM 后端，其他平台隐藏 JAR 站点。
- 本次 TV 验证以自动化遥控器与焦点测试为主，尚未完成 TV 实机及各品牌系统安装界面验收。

## [v0.4.0] — 2026-09-03

### 界面与交互

- 首页移除顶部片源切换栏，首页片源统一在设置中管理。
- 设置与片源管理采用 TV 优先的分区布局，区分白色焦点和红色选中态；片源操作集中在确认后打开的弹窗中。
- 搜索页采用左侧搜索与历史、右侧结果网格；卡片加宽，网格最多 6 列，手机竖屏保留双列。确认后打开输入弹窗，历史记录通过「管理」删除。
- 播放页改为底部时间轴与操作栏，选集、线路和设置使用侧栏；暂停、缓冲和操作面板期间保持控件可见。
- 快进与快退在左右方向键松开时自动跳转，长按逐级加速，无需额外按确认；取消预览后松键不会误跳转。

### 片源与检测

- 官方片源支持远程同步：启动时后台更新，前台每 30 分钟检查，也可手动立即更新；网络失败继续使用缓存，保留首页、启停偏好及自定义源。
- 片源健康检测改为最多 6 路持续并发，完成即补位；每个片源 12 秒总超时并取消底层请求，防止慢源拖住后续检测。区分等待与检测状态，合并重复请求，移除片源时取消任务并忽略迟到结果。
- 官方配置合并原生产「荐片视频、爱看机器人、异世界动漫」，与现有源共用列表；保留历史身份、首页及启用偏好。为指定生产端点恢复 HTTP 和 Bridge 解析支持，隔离个人 Gateway Token。
- 影片详情保留字符串 ID，Bridge 相对剧集地址进入解析流程，避免异世界动漫收藏、播放和续播使用错误的影片 ID。

### 修复与文档

- 修复回车确认「退出播放」后立即重新进入的问题：控件只响应自身完整的按下与松开，忽略焦点切换后遗留的松键事件。
- 保留搜索结果跨屏移动、异步追加、详情返回和播放侧栏关闭后的焦点。
- 更新根目录与客户端 README 的操作说明，并补充 2026-09-03 的首页、搜索、片源管理、播放控制和播放设置侧栏截图；旧视频标记为早期演示。

### 升级与验证

- 本次片源兼容修复需要安装新版客户端；更新后在「设置 → 配置源管理 → 官方片源」选择「立即更新」，加载合并后的 19 个官方片源。
- Android 沿用原正式签名配置，支持覆盖升级；同时提供 macOS 和 Windows 安装包。
- 175 项 Flutter 测试及静态分析通过，CI 的 Flutter 检查与 JAR Bridge 构建通过；已验证 macOS 键盘操作及荐片视频样片播放，尚未完成 TV 实机验收。
- 需要网页解析的剧集仍可能无法直接播放，例如本次抽查的异世界动漫样片；片源恢复不代表所有剧集均可直连播放。

## [v0.3.0] — 2026-08-14

### 新增

- **片源健康检测**：片源管理页显示「可用 / 不可用 / 检测中 / 待验证」，支持一键重新检测；
  检测会从最新条目抽取少量直链，继续验证 HLS 清单与首个分片/密钥，真正测通播放链路
  （二进制资源只读第一个网络分块，不产生大流量）
- **苹果 CMS XML 方言解码**：此前只支持 JSON 的站点现在也能接入
- Gateway Token 支持通过 `--dart-define=STREAMBOX_GATEWAY_TOKEN=...` 注入，无需写进片源 URL
- **Android 正式签名安装包**：Release 产物新增 `StreamBox-v0.3.0-android.apk`（arm64-v8a / armeabi-v7a），
  证书 SHA-256 指纹 `7620C762…A9B32F`，后续版本沿用同一证书，可直接覆盖升级

### 安全

- 新增统一 URL 策略 `UrlPolicy`：配置源 / Gateway 强制 HTTPS（仅本机允许 HTTP），
  CMS 与播放地址禁止指向本机及私网地址；重定向逐跳校验
- 响应体大小与解码边界收紧（`BoundedResponse`），避免超大响应打爆内存
- Android `network_security_config` 收敛明文流量白名单，iOS / macOS ATS 例外同步收紧
- Bridge 新增 `GatewayRequestGuard`：常量时间 Token 校验、按客户端 IP 令牌桶限流、
  全局并发上限；显式不信任 `X-Forwarded-For`
- Bridge 容器改用 distroless + `nonroot` 运行，健康检查用纯 Java 实现（镜像内无需 shell / curl）
- Gradle 依赖锁定（`gradle.lockfile` + `verification-metadata.xml`）与基础镜像 digest 固定，构建可复现
- 发布流水线接入 Android 正式签名与 `apksigner` 证书指纹校验，签名不符即构建失败

### 修复与优化

- 播放缓冲重写：仅合并包含当前播放位置的连续区间，进度条不再把空洞画成已缓存；
  新增缓冲健康度分级与播放时钟推进检测，卡死可被准确识别并触发恢复；自适应预加载
- 修复多处异步竞态：页面销毁后的 setState、过期请求覆盖新结果、无谓的 UI 重建
- 片源解析与模型层补齐字段容错，脏数据不再直接抛异常

### 变更

- Bridge 移除聚合器、artifact store、catalog 同步等历史模块，回归
  「加载 JAR → 暴露 CMS 兼容 API」的单一职责
- 播放器、设置页、片源管理页按 widget / panel 拆分
  （`player_widgets`、`settings_panels`、`source_manage_widgets`）
- 新增回归测试：健康检测、缓冲计算、CMS 兼容性、搜索 provider、异步 widget、Bridge 路由契约

## [v0.2.0] — 2026-05-09

### 新增

- **首页导航重做**：`SideNav` 替代 `TopNav`，悬浮 80→240dp 展开，左红条 + 红环焦点态
- 全站统一焦点视觉：详情 / 搜索 / 设置 / 收藏 / 历史 / 错误页统一走 `TvFocusable` 规范
- 详情页强化：autofocus「播放 / 继续第 N 集」、长按 OK 弹出「从头播放 / 复制链接」、
  长简介可展开模态阅读
- 搜索页改造：进页 autofocus 输入框、历史 chip 长按 OK 删除、结果 grid 顶行 ↑ 锚回搜索栏
- 抽出共享 `TvActionButton` 与 `TvBackButton`，移除散落的内联焦点样式

### 修复与优化

- 失效片源跳转：由「点不动」改为 SnackBar 提示 +「去搜索」一键跨源回查；历史 tile 失效降级展示
- 播放器 30 秒首帧超时兜底，卡 buffering 不报错时弹出可重试 / 切线路的错误遮罩
- 用 DNS 预解析替代 HEAD 预热，修复部分 CDN 单次 token 被消耗导致永远 loading 的问题
- libmpv 调优（64 MiB 缓冲 / `cache-secs 30` / `demuxer-readahead-secs 20` / 4 线程解码）
- 搜索与详情错误文案分类化，不再向大屏 dump 异常堆栈

### 变更

- 默认片源调整：移除失效的「金鹰资源」，「暴风资源」升至首位并默认选中；Hive 自动迁移旧数据
- 本地 Bridge 自动探测：`localhost:9978` 在线时自动使用本地，否则回退远程
- Bridge 响应缓存 60 秒、双 https URL sanitize、`/docs` 别名与根路径跳转 Swagger UI；
  客户端首页 rail 限制并发 4

## [v0.1.2] — 2026-05-07

### 新增

- 搜索页遥控交互重做：取消输入框 autofocus 避免输入法抢焦点、历史 chip 长按删除、
  提交后焦点转移到首个结果、Esc / 浏览器返回 / 手柄 B 统一「返回或清空」、
  错误与空态下的操作按钮可聚焦
- 新增 `CONTRIBUTING.md` 与 Bug / Feature Issue 模板，并禁用空白 Issue
- README 补充首页截图、演示视频、安装说明与 Roadmap

### 修复与优化

- 播放器抽出 `_isConfirmKey` / `_isPlayPauseKey`，重构按键处理逻辑
- 首页 Banner 复用首批动态分类数据，减少冷启动网络请求并预热 rail 缓存
- chip 保留 2px 透明边框，焦点切换不再引起布局抖动

### 变更

- CI 移除 Linux 构建（客户端暂无 `linux/` 工程）

## [v0.1.1] — 2026-04-29

### 新增

- 新增 GitHub Actions 发布工作流：推送 `v*` tag 时自动构建客户端并挂载到 Release
  （Android / macOS / Windows / Linux）；Android APK 使用调试签名兜底，仅供侧载

## [v0.1.0] — 2026-04-29

首个开源版本。

- `client/` — Flutter 跨平台客户端（macOS / Windows / Linux / Android / iOS）
- `jar-bridge/` — Kotlin/Ktor 服务，运行 TVBox JAR 插件并暴露苹果 CMS 兼容 API
- 技术栈：Flutter + Riverpod + media_kit / Kotlin + Ktor + Gradle
- 许可：MIT，仅供技术研究学习，使用者自行确保片源合法合规

[v0.8.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.8.0
[v0.7.1]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.7.1
[v0.7.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.7.0
[v0.6.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.6.0
[v0.5.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.5.0
[v0.4.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.4.0
[v0.3.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.3.0
[v0.2.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.2.0
[v0.1.2]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.1.2
[v0.1.1]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.1.1
[v0.1.0]: https://github.com/huangj17/StreamBox-APP/releases/tag/v0.1.0
