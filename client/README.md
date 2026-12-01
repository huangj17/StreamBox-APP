# StreamBox

**Netflix 风格的跨平台流媒体播放器** — 对接 TVBox 生态片源，以电视遥控器操作为优先，同时适配桌面键鼠与手机触摸。

> 本目录是 Monorepo 下的 Flutter 客户端子项目。仓库总览见 [../README.md](../README.md)。Android 本机插件宿主见 [android/README.md](android/README.md)。

---

## 特性

- **Netflix 风格 UI** — 深色沉浸设计、Hero Banner 轮播、横向分类滑轨、焦点放大动效
- **TVBox 生态兼容** — 直接导入 TVBox JSON 配置源，复用已有片源生态
- **苹果 CMS 对接** — 支持苹果 CMS V1/V3 接口，自动解析分类、视频列表与播放地址
- **Android 本机 JAR 源** — Android TV / Android 手机按需加载 `csp_` Spider 插件；其他平台隐藏 JAR 站点，全平台保留 CMS。
- **内置插件** — `csp_Jianpian`（荐片）已用 Dart 实现，任何平台的 TVBox 配置中出现都直接可用，不下载 JAR。
- **流畅播放** — 基于 media_kit (libmpv) 引擎，原生支持 m3u8/HLS 视频流
- **TV 优先的跨端交互** — Android TV、Windows 桌面、macOS（开发环境）；搜索、设置和播放页已包含窄屏与触摸布局，手机端持续完善
- **优雅降级** — 每个内容行独立错误处理，单行失败不影响整页浏览（Netflix 降级策略）
- **搜索聚合** — 同一影片合并为一张卡片，保留全部站点身份；详情默认使用设置中选中的首页片源，支持遥控器手动切换和重试
- **遥控播放** — 底部时间轴与操作栏、右侧选集和设置面板；左右键松手自动跳转，关闭面板恢复焦点
- **片源管理** — 默认展示全部去重片源，标注共享配置来源；原始配置可分别同步、移除，首页片源与搜索启用状态分别管理
- **观看历史 + 收藏** — Hive 本地持久化，下次打开自动续播
- **分类智能排序** — 用户观看某分类 ≥3 次后自动提权排到前面

### 片源去重与推荐

设置中的「全部片源」按接口身份合并重复站点，启用状态对共享该站点的配置统一生效。
移除一份配置时，其他配置仍包含的站点会保留；官方停用规则继续生效。

搜索优先请求表现较好的站点，并按片名、年份、类型和可靠作品 ID 聚合同一影片。
检测失败的已启用站点保留为低优先级候选，避免一次抽查排除该站全部影片。
同名重拍、不同季数、冲突类型或作品 ID 分开显示；年份和作品 ID 都缺失时保留独立结果。
CMS 搜索请求详情字段以补充年份等消歧信息。

聚合详情优先加载设置中选中的首页片源，成功后立即显示；该片源没有这部影片或详情加载失败时，
使用其他可用候选。其余片源在后台加载，推荐评分仅用于手动切源时的参考，不决定默认片源。
推荐参考片源检测、本次启动期间的真实播放成功记录与起播耗时、可用集数、画质标签和详情响应时间。
画质标签只提供参考，抽查通过也不保证每集都能播放；不会为了推荐提前消耗播放 URL 的一次性 token。
后台结果不会自动替换已展示的片源，手动切源弹窗会标出最新推荐，并支持失败重试。
收藏和观看记录仍保存实际站点及影片 ID。切源时优先保留切换前的集数和播放进度，
按集数名称匹配目标线路，兼容「第05集」「第五集」「EP5」等常见命名。
目标片源或线路缺少对应集数时保留原选择并提示；切换不同集数仍从新一集开始。

## Android 在线升级

Android TV / Android 手机支持在「设置 → 关于 → 软件更新」检查、下载并安装 APK 更新。
启动检查不会弹窗打断播放；更新说明、取消、重试和授权返回均支持遥控器。
Release 发布时自动生成并上传 `update.json`。部署、版本规则和实机验收见
[Android 在线升级](ANDROID_UPDATES.md)。

## 预览

2026-09-03 的 macOS 实际运行截图，展示当前宽屏布局；不代表已完成 TV 实机验收。

![首页：侧边导航、轮播推荐与继续观看](assets/screenshots/home.jpg)

| 搜索：加宽卡片与来源信息 | 设置：片源管理 |
| --- | --- |
| ![搜索结果页面](assets/screenshots/search.jpg) | ![片源管理页面](assets/screenshots/sources.jpg) |
| 播放：底部控制栏 | 播放：设置侧栏 |
| ![播放控制页面](assets/screenshots/player.jpg) | ![播放设置侧栏](assets/screenshots/player-settings.jpg) |

[截图说明](assets/screenshots/README.md)。下方视频保留早期版本的操作演示，当前界面以上方截图为准。

<video src="https://github.com/huangj17/StreamBox-APP/raw/main/client/assets/StreamBox.mp4" controls width="720"></video>

> 视频如未在 GitHub 网页内联播放，可点击 [此处下载查看](assets/StreamBox.mp4)。

## 技术栈

| 领域       | 技术方案                              |
| ---------- | ------------------------------------- |
| 框架       | Flutter 3.11+ / Dart 3.11+            |
| 状态管理   | Riverpod (flutter_riverpod)           |
| 网络请求   | Dio（含重试拦截器，8s 超时）          |
| 视频播放   | media_kit + media_kit_video (libmpv)  |
| 本地存储   | Hive（轻量 KV，无原生配置）           |
| 路由       | go_router（统一 SlideTransition 转场）|
| 图片缓存   | cached_network_image                  |

## 项目结构

```
lib/
├── core/                        # 基础设施
│   ├── network/                 # Dio 客户端 + 重试拦截器
│   ├── theme/                   # 设计 Token（颜色/字体/间距/圆角）
│   ├── router/                  # go_router 路由配置
│   └── platform/                # 平台抽象层（TV / Desktop / Mobile）
├── data/
│   ├── models/                  # Site, VideoItem, Category, WatchHistory, FavoriteItem...
│   ├── sources/                 # CmsApi 客户端 + SourceParser（TVBox 配置解析）
│   ├── repositories/            # 数据组装层（HomeRepository）
│   └── local/                   # Hive 存储（History, Favorite, Source, Settings, SearchHistory）
├── features/
│   ├── home/                    # 首页 + 分类详情页
│   ├── detail/                  # 详情页
│   ├── player/                  # 播放页、控制栏、侧栏与播放引擎
│   ├── search/                  # 搜索页、输入/历史弹窗、结果网格
│   ├── source/                  # 配置源管理
│   ├── favorites/               # 收藏
│   ├── history/                 # 历史
│   └── settings/                # 设置（左右分栏）
└── widgets/                     # 全局共享组件（SideNavBar, TvFocusable, TvActionButton 等）
```

架构与设计决策详见 [CLAUDE.md](CLAUDE.md)。

## 快速开始

### 环境要求

- Flutter SDK >= 3.11
- Dart SDK >= 3.11
- macOS 开发需 CocoaPods（若 `pod` 不可用：`/opt/homebrew/opt/ruby/bin/gem install ffi`）

### 安装与运行

```bash
flutter pub get

# macOS 开发
flutter run -d macos

# Windows
flutter run -d windows

# Android TV / Android 真机
flutter run -d <device-id>
```

> **Android Emulator 黑屏非 bug**：libmpv 软件渲染与 Emulator EGL 不兼容（音频和进度正常）。验证 Android 播放请用真机，调播放页 UI 用 macOS 即可。

### 常用命令

```bash
flutter analyze                     # 静态分析 / lint
flutter test                        # 全部测试
flutter test test/widget_test.dart  # 单个测试文件
flutter build apk                   # Android APK
flutter build windows               # Windows 可执行文件
flutter build macos                 # macOS .app
```

## 使用方法

1. **管理配置源** — 设置 → 配置源管理。官方片源后台同步；「添加配置源」支持 CMS 接口、TVBox 单仓/多仓或 OuonnkiTV JSON 列表 URL。选择分组后确认片源行，打开该片源的操作弹窗；相同接口自动去重，异常源可重新检测。
2. **Android 本机 JAR 源** — 在 Android TV / Android 手机上添加原始 TVBox 配置 URL；应用解析 `spider`、站点 `jar` 和 `ext`，选择内容时加载插件。非 Android 设备只显示配置中的 CMS。
3. **选择首页内容** — 在片源操作弹窗选择「设为首页片源」。首页只加载所选片源的分类、Banner 与视频列表，顶部已移除切源栏。
4. **搜索影片** — 确认关键词入口后输入片名，也可直接选择最近搜索。汇总所有已启用且未检测失败的片源，结果随返回随展示，卡片标明来源；切换首页片源不改变搜索范围。「管理」可删除或清空搜索历史。
5. **观看影片** — 视频卡片 → 详情页 → 选集播放。底部显示片名、集数、片源与线路，自动记录进度；从「选集」「线路」「设置」打开对应侧栏。

健康检测同时运行最多 6 个片源，单个完成后立即检测下一个，无需等待同批慢源。每个片源最多检测 12 秒，超时会取消请求并支持重试；排队显示「等待检测」，实际请求中显示「检测中」，结果逐项更新。重复触发会复用正在进行的检测。

片源集合在启动时后台更新，也可手动点击「更新」。更新失败时保留上次成功加载的列表；首页选择和启用状态会保存在本机。

原生产源地址及发布步骤见 [恢复原生产片源](../README.md#恢复原生产片源)。升级客户端后同步合并配置，保留原首页、启用偏好和历史身份；异世界动漫的字符串影片 ID 不再被转换为 0。该源抽样播放仍需网页解析，播放器会提示，不能据分类或搜索成功认定可播放。

### 基础直播

首页的「直播」入口支持独立 M3U 订阅、频道分组、刷新及本地缓存。预置订阅从独立的
`http://1.14.171.39/streambox/live_sources.json` 加载，与点播 `sources.json` 分开。
可上传文件位于 `deploy/streambox/live_sources.json`，包含 Guovin IPv4 和 ngo5 IPv4／IPv6；
后续在 JSON 中维护名称、M3U 地址、启停状态与备用下载地址即可。新安装无观看记录时
使用 JSON 中首个启用订阅。客户端内不再生成写死的默认列表。
App 启动、进入直播与前台恢复时检查，前台每 30 分钟更新；直播设置的「更新直播配置」
立即同步。每个订阅的「刷新」仅更新对应 M3U 频道。格式错误或网络失败保留成功缓存，
旧版已存的订阅、频道缓存和移除偏好会迁移保留，自定义订阅不被服务器删除。
`id` 保持稳定时更换 M3U 地址会迁移缓存与观看记录；`[]` 明确下架全部预置订阅。
支持公开 HTTP(S) 视频地址，IPv6 频道需要设备网络支持 IPv6；清单可下载不代表各频道均可访问。
JSON 的 `fallbackUrls` 是 M3U 下载镜像，同频道的自动备用播放线路仍来自 M3U。
上传说明见 [`deploy/streambox/LIVE_SOURCES.md`](../deploy/streambox/LIVE_SOURCES.md)。
直播 JSON 的 HTTP 放行仅限该固定服务器与文件路径，允许同地址升级 HTTPS，升级后不允许降级；
M3U 订阅和备用下载地址仍要求公开 HTTPS。

进入直播直接全屏播放上次成功观看的订阅、频道和线路，退出 App 后记录仍保留。
订阅更新导致播放地址、顺序或频道显示名称变化时，按分组和频道名称、频道 ID 找回频道；
原线路不存在时播放该频道当前可用的线路。首次使用、原订阅或频道已移除时才回退。正常播放闲置 5 秒
收起控制栏；上下键和频道键直接切台，首尾循环；确认键或左键呼出分组与频道面板。
面板浏览期间画面继续播放，确认频道后切台并收起面板；返回键先关闭面板，再退出直播。
宽屏面板左侧是分组，右侧是频道；窄屏或低高度横屏使用分组选择弹窗。
同一分组中的同名频道合并显示，多个播放地址保留为「线路」；切台跳过重复线路，
可在控制栏选择线路，订阅中的更新时间条目不进入观看列表。
当前线路报错、连接或等待画面/缓冲超过 25 秒时，自动按顺序尝试该频道的备用线路；
每轮每条线路只尝试一次，全部失败后才显示错误。成功线路会成为当前会话的优先线路，
上次成功播放的频道与线路仍会保存。手动选线路、重试或切台会开始新一轮尝试。
向右方向键呼出控制栏，再左右移动至「直播设置」，可切换、添加、移除订阅和刷新频道。
进入设置会释放播放，返回后自动连接当前频道或所选订阅的上次观看频道。
订阅名称和地址通过系统输入法录入，表单上下键在名称、地址和添加按钮间移动。
播放失败保留重试、下一频道、频道列表、更换订阅入口，多线路频道还可以更换线路。
EPG 节目单后续实现。

直播的遥控器按键、缓存和窄屏布局已有自动化测试；TV 实机验收范围见
[直播验收清单](LIVE.md)。

### 其他遥控器操作

| 页面 / 位置 | 操作 |
| --- | --- |
| 搜索入口 | 按确认打开输入弹窗；关闭后回到原控件，不会进页就弹出输入法 |
| 搜索结果 | 方向键按行列移动并自动滚动；首列按左返回搜索区，首行按上回到关键词入口 |
| 搜索返回 | 搜索结果中按返回先回到最近更新，再按返回退出搜索；从详情返回保留原卡片焦点 |
| 设置 | 分类中按确认或右键进入内容区；返回先回分类导航，再退出设置 |
| 播放控制栏 | 左右选择操作，上键进入时间轴；隐藏时按确认或上下唤起控件 |
| 调整播放进度 | 时间轴上按左右键预览，长按加速，**松开方向键自动跳转**；返回或离开时间轴取消尚未提交的预览 |
| 选集 / 线路 / 设置侧栏 | 上下选择、确认应用；返回关闭当前层并恢复焦点 |
| 退出播放 | 确认左上角「退出播放」直接返回；返回键依次关闭面板或取消预览、收起控制栏、退出播放 |

正常播放时控制栏闲置 5 秒后收起；暂停、缓冲、预览进度和打开侧栏时保持可见。桌面全屏下，收起控制栏后按返回会先退出全屏。手机可拖动时间轴，松手跳转。

### 布局与验证范围

搜索页在宽屏上保留左侧操作区，结果按可用宽度排列为 2–6 列；先为卡片和间距留足空间，再增加列数。手机竖屏保持双列，搜索与历史移至顶部。播放侧栏在窄屏铺满宽度，底部按钮随焦点或触摸横向滚动。

搜索、设置和播放交互已有 Flutter 按键与响应式布局测试，并在 macOS 上复核页面。Android TV 实机仍需验证遥控器长按频率、系统中文输入法、返回键顺序、远距离可读性与屏幕安全留白。

## 路线图

- [x] **Phase 1** — 基础设施：设计 Token、路由、网络层、数据模型
- [x] **Phase 2** — 首页 UI：Hero Banner、分类滑轨、视频卡片
- [x] **Phase 3** — 详情页 + 播放页 + 搜索页
- [x] **Phase 4** — 配置源管理
- [x] **Phase 5** — 收藏、历史、设置面板
- [x] **Phase 6.2** — 性能优化（骨架屏、错误降级、分类智能排序）
- [x] **Phase 6.1 基础直播** — M3U 订阅、频道分组、遥控器切台（EPG 后续实现）
- [ ] **Phase 7** — 搜索、设置与播放页焦点导航已更新，继续完成 TV 实机验收与打磨
- [ ] **v2.0** — Android / iOS 手机端适配

## 配置源格式

兼容 TVBox 生态 JSON 格式：

```json
{
  "sites": [
    {
      "key": "site_key",
      "name": "站点名称",
      "type": 1,
      "api": "https://example.com/api.php/provide/vod/",
      "searchable": 1
    }
  ]
}
```

支持的接口类型：

| Type   | 格式               | 备注                          |
| ------ | ------------------ | ----------------------------- |
| Type 1 | 苹果 CMS V1（XML） |                               |
| Type 3 | 苹果 CMS V3（JSON）| 推荐                          |
| Type 3 + csp_ | Android JAR / DEX Spider | Android 本机运行，其他平台隐藏 |
| Type 3 + csp_Jianpian | 内置 Dart 插件 | 全平台可用，不下载 JAR |
| Type 3 + JS/PY / Type 4 扩展 HTTP | 尚未接入 | 暂不支持 |

苹果 CMS API 速查：

```
GET {api}?ac=class                  → 分类列表
GET {api}?ac=detail&t={id}&pg={n}   → 分类视频列表
GET {api}?ac=detail&ids={id}        → 视频详情（含播放地址）
GET {api}?wd={keyword}              → 搜索
```

播放地址格式：`名称$url#名称$url$$$名称$url#名称$url` — `$$$` 分隔不同播放源，`#` 分隔集数，第一个 `$` 分隔集名和播放地址。

## 设计参考

- [CLAUDE.md](CLAUDE.md) — 架构、关键设计决策、生命周期注意事项（给 Claude Code 用）

## 许可证

本项目仅供个人学习和研究使用。

## 致谢

- [TVBox](https://github.com/CatVod/CatVod) — 片源生态
- [media_kit](https://github.com/media-kit/media-kit) — 跨平台视频播放引擎
- [Netflix](https://www.netflix.com) — UI 设计灵感
