import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var networkPromptObserver: NSObjectProtocol?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    networkPromptObserver = NotificationCenter.default.addObserver(
      forName: UIScene.didActivateNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.promptForNetworkAccess()
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// 国行 iPhone 第一次联网时系统会问「允许使用无线数据」。Dart 的启动同步在界面
  /// 激活前就发出，弹窗出不来、请求直接失败，要等点「重试更新」才弹。界面第一次
  /// 激活时用系统网络栈发一个不带任何数据的 HEAD 请求（苹果自己的联网检测地址），
  /// 让弹窗在打开 app 时就出现；点「允许」回到前台后，Dart 侧会重试从没成功过的
  /// 同步。其他地区不弹窗，这个请求没有别的作用。
  private func promptForNetworkAccess() {
    guard let observer = networkPromptObserver else { return }
    NotificationCenter.default.removeObserver(observer)
    networkPromptObserver = nil
    guard let url = URL(string: "https://www.apple.com/library/test/success.html") else {
      return
    }
    var request = URLRequest(
      url: url,
      cachePolicy: .reloadIgnoringLocalCacheData,
      timeoutInterval: 10
    )
    request.httpMethod = "HEAD"
    URLSession.shared.dataTask(with: request).resume()
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    GeneratedPluginRegistrant.register(with: registry)
    // 内嵌字幕：要用 video_player 插件里的 AVPlayer，所以在生成的插件注册之后再加
    if let registrar = registry.registrar(forPlugin: "NativeSubtitlePlugin") {
      NativeSubtitlePlugin.register(with: registrar) { [weak registry] in
        registry?.valuePublished(byPlugin: "FVPVideoPlayerPlugin") as? NSObject
      }
    }
  }

  // NOTE: iOS 暂不注册 `com.streambox/platform` MethodChannel（rxBytes 用于网速）。
  // Dart 侧 NetworkSpeedMonitor 只在 Platform.isAndroid 时轮询，iOS 不会触发
  // MissingPluginException。UI 上 iOS 显示加载秒数、不显示网速数字；Android 完整。
  // 需要补 iOS 网速时可在此注册 channel + 用 getifaddrs 读 en*/pdp_ip* 的 ifi_ibytes。
}
