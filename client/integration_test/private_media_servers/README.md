# 私人媒体：两台客户端、同一用户的服务端续播

这组测试通过生产 `createPrivateAdapter`、`PrivateAdapter` 和 `PrivateRelay` 访问真实的 Jellyfin（10.8.13 或 10.10.7）与 Emby 4.9.3.0。三份官方镜像均按摘要固定，启动后再核对服务端报告的版本。无需 NAS、现有账号、媒体下载或 Emby Premiere。

从 `client/` 运行（依赖 Flutter/Dart、Python 3、Docker、带 `libx264` 的 FFmpeg）：

```sh
flutter pub get
python3 integration_test/private_media_servers/run.py --jellyfin-version 10.8.13
python3 integration_test/private_media_servers/run.py --jellyfin-version 10.10.7
```

不指定版本时使用 10.10.7。只验证 Jellyfin 编辑连接时的令牌轮换，可在上述任一命令后追加 `--jellyfin-auth`。该用例保持本地连接 ID 和服务端用户不变，分别登录旧版设备、试登录设备和提交后的设备。它检查真实登录响应对应三个不同的 DeviceId 和令牌，并用生产适配器重新打开每份凭证读取片库：取消后只有试登录返回 401，提交并撤销旧令牌后新登录仍可用。此用例验证服务端协议，不写本机应用的连接存储，也不启动 Emby 或 TV。

默认的 A、B 是宿主机上两个独立 Dart 进程。A 用 FFmpeg 解码原片，B 是只验证协议与媒体字节的客户端；这不是 macOS 桌面播放器或电视真机验收。要把 A 换成 Android TV 上的 StreamBox 原生播放引擎和 ExoPlayer：

```sh
# 使用已经启动、可安装测试 APK 的 Android TV 模拟器或测试机。
python3 integration_test/private_media_servers/run.py --tv emulator-5554
```

模拟器通过 `10.0.2.2` 访问宿主机回环地址；实体测试机使用单个 `adb reverse` 端口。两个服务按 `/jellyfin` 和 `/emby` 分流，B 仍在宿主机。脚本只在回环地址发布新建容器；使用临时用户、临时库和只读合成媒体，结束时移除容器、临时媒体和本次端口映射。不读取应用已保存的连接、NAS 密码或现有媒体。第一次运行可能下载镜像。TV 命令会构建并安装项目测试 APK。

若 TV 构建在访问 Maven 时报告本机 Gradle 代理 `Connection refused`，可启动已配置的代理；可直连时，也可只给上述 TV 命令加上 `GRADLE_OPTS='-Dhttp.nonProxyHosts=* -Dhttps.nonProxyHosts=*'`，不改全局配置。

## 通过意味着什么

1. 每个服务各自扫描 `StreamBox Observatory/Season 01` 下的两个 10 分钟 MP4 与本地 NFO；不是用 JSON 虚构目录返回值。两个客户端都必须通过 `browse` 从片库逐层找到剧、季和两集，并能搜到 `First Light`。
2. B 先登录并丢弃登录适配器，仅凭保存字段（含 `userId`、`authDeviceId`、代理子路径和令牌）重新创建适配器，缓存一条进度为零的真实剧集 DTO。A **独立登录**同一个用户，在首次登录的适配器上直接浏览、播放。观察器校验两次登录响应：`User.Id` 相同，令牌不同，服务端确认的 `SessionInfo.DeviceId` 不同。
3. A 调用 `resolve`，通过生产 relay 解码，跳到 180 秒后继续解码，以实际媒体时钟上报 `start → progress → stop`。测试不使用管理 API 写进度。B 再调用 `resume()` 和 `resolve(播放前缓存的 DTO)`，两者必须精确等于 A 上报的位置。
4. B 通过自己的认证读取 MP4 的字节范围（HTTP 206），并比对整个响应与合成原片的 SHA-256。透明观察器只转发到当次固定容器，检查服务确实收到两个 DeviceId 的 PlaybackInfo 与静态流请求；不打印口令、令牌、SessionId 或服务器文件路径。

## 两种实服的差异

- **Jellyfin**：根片库、下级列表与搜索、续播、单条详情分别读取 `/Users/{userId}/Views`、`/Users/{userId}/Items`、`/Users/{userId}/Items/Resume`、`/Users/{userId}/Items/{itemId}`。这些是 [10.8.13 的控制器](https://github.com/jellyfin/jellyfin/tree/v10.8.13/Jellyfin.Api/Controllers)提供的按用户路由；[10.10.7](https://github.com/jellyfin/jellyfin/tree/v10.10.7/Jellyfin.Api/Controllers) 和 [10.11.0](https://github.com/jellyfin/jellyfin/tree/v10.11.0/Jellyfin.Api/Controllers) 的 `UserViewsController`、`ItemsController`、`UserLibraryController` 仍保留对应入口。直接走共同路由，不需要版本缓存或回退；401、403、条目 404 等原始 HTTP 状态会报错，不会换地址再试。两版实测（10.8.13、10.10.7）的 PlaybackInfo 均返回 `Protocol=File`、`Container=mov`、`SupportsDirectPlay=true`、`SupportsDirectStream=true`，媒体源 ID 与条目 ID 相同。
- **Emby**：使用 `/emby/Users/{userId}/Views`、`Items`、`Items/Resume`。同一个 MP4 返回 `Protocol=File`、`Container=mp4`、`SupportsDirectPlay=true`、`SupportsDirectStream=false`，媒体源 ID 与条目 ID 不同。
- 两者都返回 `SupportsTranscoding=false`，都通过本服务的 `/Videos/{itemId}/stream?Static=true&MediaSourceId=…` 取得原片。`SupportsDirectStream` **不是**判定静态原片的必要条件，也不能把 `itemId` 当作通用的 `MediaSourceId`。测试读取和报告的是当前服务返回的源和会话。

这些是固定版本对本地合成 MP4 的观测，不代表所有编码或服务版本；仅转码能力的拒绝仍由 `test/private_adapters_test.dart` 的独立契约样本覆盖。

本次双宿主进程 Docker 实测：Jellyfin 10.8.13、10.10.7 及两次对照的 Emby 4.9.3.0 都完成以上步骤，A 上报、B 续播和 B 刷新详情都是 **183000 ms**；Range 均为 206，完整文件 SHA-256 均匹配。两个 Jellyfin 镜像还分别通过了 `--jellyfin-auth` 的试登录取消、重新认证及撤销后 401 检查。

早前的 TV 路径实测使用 Jellyfin 10.10.7 和 Emby 4.9.3.0，A 为 ARM64 Android TV API 34 **模拟器**上的 ExoPlayer，B 为 macOS 上的独立 Dart 协议客户端（不是桌面播放器 UI）。Jellyfin 的 A 上报、B 的 `resume` 和 B 的 `resolve` 均为 **182133 ms**；Emby 三者均为 **182099 ms**。此记录不代表 10.8.13 的 TV 实测；下一次 TV 的具体毫秒数随播放器时钟变化，不作为固定期望值。
