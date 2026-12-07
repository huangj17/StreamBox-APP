import AVFoundation
import CoreMedia
import Flutter

/// 内嵌字幕（iOS）。video_player 不能选字幕轨，也不输出字幕。
///
/// 按 Dart 传来的 playerId 找到 video_player 的 AVPlayer，列出可读字幕
/// （`AVMediaCharacteristic.legible`：MP4 / MOV 里的 TX3G、WebVTT、CEA-608 等；
/// AVPlayer 本身不能播 MKV），按选择改轨，再用 `AVPlayerItemLegibleOutput`
/// 把要显示的字幕发回 Dart，由 Flutter 画在画面上（和 Android 同一套事件格式）。
///
/// 通道：`com.streambox/subtitles`（attach / select / detach），
/// 每个播放器一条事件通道 `com.streambox/subtitles/<playerId>`。
final class NativeSubtitlePlugin: NSObject {
  static let channelName = "com.streambox/subtitles"

  private let messenger: FlutterBinaryMessenger
  private let videoPlayerPlugin: () -> NSObject?
  private var sessions: [Int64: SubtitleSession] = [:]

  private init(messenger: FlutterBinaryMessenger, videoPlayerPlugin: @escaping () -> NSObject?) {
    self.messenger = messenger
    self.videoPlayerPlugin = videoPlayerPlugin
  }

  /// [videoPlayerPlugin]：video_player_avfoundation 发布的插件实例（`FVPVideoPlayerPlugin`）。
  static func register(
    with registrar: FlutterPluginRegistrar,
    videoPlayerPlugin: @escaping () -> NSObject?
  ) {
    let instance = NativeSubtitlePlugin(
      messenger: registrar.messenger(), videoPlayerPlugin: videoPlayerPlugin)
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in instance.handle(call, result: result) }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
      let id = (args["playerId"] as? NSNumber)?.int64Value
    else {
      result(FlutterError(code: "bad_args", message: "缺少 playerId", details: nil))
      return
    }
    switch call.method {
    case "attach":
      result(attach(id))
    case "select":
      result(sessions[id]?.select(args["track"] as? String) ?? false)
    case "detach":
      sessions.removeValue(forKey: id)?.close()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func attach(_ id: Int64) -> Bool {
    sessions.removeValue(forKey: id)?.close()
    guard let item = avPlayer(id)?.currentItem else { return false }
    let events = FlutterEventChannel(
      name: "\(Self.channelName)/\(id)", binaryMessenger: messenger)
    sessions[id] = SubtitleSession(item: item, events: events)
    return true
  }

  /// video_player 没有按 id 取播放器的公开接口：用 KVC 读它的播放器表。
  /// 先确认有对应的读取方法，插件内部改名时只是没有字幕，不会因 KVC 异常崩溃。
  private func avPlayer(_ id: Int64) -> AVPlayer? {
    guard let plugin = videoPlayerPlugin(),
      plugin.responds(to: NSSelectorFromString("playersByIdentifier")),
      let players = plugin.value(forKey: "playersByIdentifier") as? NSDictionary,
      let player = players[NSNumber(value: id)] as? NSObject,
      player.responds(to: NSSelectorFromString("player"))
    else {
      NSLog("NativeSubtitles: video_player 内部结构变了，读不到内嵌字幕")
      return nil
    }
    return player.value(forKey: "player") as? AVPlayer
  }
}

/// 一个播放器的字幕。都在主线程上。
private final class SubtitleSession: NSObject, FlutterStreamHandler,
  AVPlayerItemLegibleOutputPushDelegate
{
  private let item: AVPlayerItem
  private let events: FlutterEventChannel
  private var output = AVPlayerItemLegibleOutput()
  private let group: AVMediaSelectionGroup?
  private var sink: FlutterEventSink?
  /// "auto"：AVPlayer 按系统设置自动选；"off"：关闭；其余为轨道下标
  private var mode = "auto"
  private var cues: [[String: Any]] = []

  init(item: AVPlayerItem, events: FlutterEventChannel) {
    self.item = item
    self.events = events
    group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
    super.init()
    attachOutput()
    events.setStreamHandler(self)
    NotificationCenter.default.addObserver(
      self, selector: #selector(selectionChanged),
      name: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
  }

  func close() {
    NotificationCenter.default.removeObserver(self)
    detachOutput()
    events.setStreamHandler(nil)
    sink = nil
  }

  private func attachOutput() {
    output = AVPlayerItemLegibleOutput()
    // Flutter 自己画；平台视图模式下也不要再让 AVPlayerLayer 画一遍
    output.suppressesPlayerRendering = true
    output.setDelegate(self, queue: .main)
    item.add(output)
  }

  private func detachOutput() {
    output.setDelegate(nil, queue: nil)
    item.remove(output)
  }

  func onListen(withArguments arguments: Any?, eventSink: @escaping FlutterEventSink)
    -> FlutterError?
  {
    sink = eventSink
    sendTracks()
    eventSink(["type": "cues", "cues": cues])
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  /// track 为 nil 时关闭。找不到这条轨时返回 false，选择不变。
  func select(_ track: String?) -> Bool {
    guard let group else { return false }
    switch track {
    case nil, "off":
      item.select(nil, in: group)
      mode = "off"
    case "auto":
      item.selectMediaOptionAutomatically(in: group)
      mode = "auto"
    case let id?:
      guard let index = Int(id), group.options.indices.contains(index) else { return false }
      item.select(group.options[index], in: group)
      mode = id
    }
    // 换轨后旧的 legible output 有时不再推送，旧字幕就一直挂着：换一个新的，并先清掉画面
    detachOutput()
    attachOutput()
    cues = []
    sink?(["type": "cues", "cues": cues])
    sendTracks()
    return true
  }

  @objc private func selectionChanged() {
    sendTracks()
  }

  private func sendTracks() {
    guard let sink else { return }
    var tracks: [[String: Any]] = []
    if let group {
      let selected = item.currentMediaSelection.selectedMediaOption(in: group)
      for (index, option) in group.options.enumerated() {
        // AVFoundation 给每条字幕轨另外合成一个「仅强制字幕」选项，供自动选择用，
        // Apple 建议不要列给用户；id 仍用它在 options 里的下标
        if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { continue }
        var track: [String: Any] = ["id": "\(index)", "selected": option == selected]
        if let title = AVMetadataItem.metadataItems(
          from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle
        ).first?.stringValue {
          track["label"] = title
        }
        if let language = option.extendedLanguageTag ?? option.locale?.identifier {
          track["language"] = language
        }
        if let subtype = (option.mediaSubTypes.first as? NSNumber)?.uint32Value {
          track["codec"] = fourCharCode(subtype)
        }
        tracks.append(track)
      }
    }
    sink(["type": "tracks", "mode": mode, "tracks": tracks])
  }

  func legibleOutput(
    _ output: AVPlayerItemLegibleOutput,
    didOutputAttributedStrings strings: [NSAttributedString],
    nativeSampleBuffers nativeSamples: [Any],
    forItemTime itemTime: CMTime
  ) {
    cues = strings.compactMap(encode)
    sink?(["type": "cues", "cues": cues])
  }

  private func encode(_ string: NSAttributedString) -> [String: Any]? {
    let text = string.string
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    var cue: [String: Any] = ["text": text]
    var spans: [[String: Any]] = []
    string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attrs, range, _ in
      var style: [String: Any] = [:]
      if (attrs[markup(kCMTextMarkupAttribute_BoldStyle)] as? NSNumber)?.boolValue == true {
        style["bold"] = true
      }
      if (attrs[markup(kCMTextMarkupAttribute_ItalicStyle)] as? NSNumber)?.boolValue == true {
        style["italic"] = true
      }
      if (attrs[markup(kCMTextMarkupAttribute_UnderlineStyle)] as? NSNumber)?.boolValue == true {
        style["underline"] = true
      }
      if let argb = attrs[markup(kCMTextMarkupAttribute_ForegroundColorARGB)] as? [NSNumber],
        argb.count == 4
      {
        let c = argb.map { UInt32(max(0, min(1, $0.doubleValue)) * 255) }
        let value = c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3]
        // 白色是默认色，不必逐段传
        if value != 0xFFFF_FFFF { style["color"] = Int(value) }
      }
      if let alignment = attrs[markup(kCMTextMarkupAttribute_Alignment)] as? String {
        switch alignment as CFString {
        case kCMTextMarkupAlignmentType_Start, kCMTextMarkupAlignmentType_Left:
          cue["align"] = "start"
        case kCMTextMarkupAlignmentType_End, kCMTextMarkupAlignmentType_Right:
          cue["align"] = "end"
        default:
          break
        }
      }
      guard !style.isEmpty else { return }
      style["start"] = range.location
      style["end"] = range.location + range.length
      spans.append(style)
    }
    if !spans.isEmpty { cue["spans"] = spans }
    return cue
  }
}

private func markup(_ key: CFString) -> NSAttributedString.Key {
  NSAttributedString.Key(key as String)
}

private func fourCharCode(_ code: UInt32) -> String {
  let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
  return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
}
