package com.streambox.streambox

import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.TrafficStats
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Process
import android.provider.Settings
import android.speech.RecognizerIntent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.streambox.streambox.player.NativeSubtitlePlugin
import com.streambox.streambox.update.AppUpdateInstaller
import io.flutter.plugins.videoplayer.VideoPlayerPlugin

class MainActivity : FlutterActivity() {
    private var updates: AppUpdateInstaller? = null

    /** 电视上的投屏接收开着时拿着：不然 Wi-Fi 会丢掉 SSDP 组播搜索 */
    private var multicastLock: WifiManager.MulticastLock? = null

    /** 正在等系统语音识别返回的调用（同一时间只有一个） */
    private var voiceResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!flutterEngine.plugins.has(com.streambox.streambox.spider.AndroidSpiderPlugin::class.java)) {
            flutterEngine.plugins.add(com.streambox.streambox.spider.AndroidSpiderPlugin())
        }
        // 内嵌字幕：要用 video_player 插件里的 ExoPlayer，所以在生成的插件注册之后再加
        if (!flutterEngine.plugins.has(NativeSubtitlePlugin::class.java)) {
            flutterEngine.plugins.add(
                NativeSubtitlePlugin { flutterEngine.plugins.get(VideoPlayerPlugin::class.java) as? VideoPlayerPlugin },
            )
        }

        updates?.close()
        val updateChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.streambox/updates")
        updates = AppUpdateInstaller(this, updateChannel)
        updateChannel.setMethodCallHandler { call, result -> updates?.handle(call, result) ?: result.notImplemented() }

        // 语音搜索：调起系统语音识别（RecognizerIntent），返回识别出的第一句话；
        // 用户取消或没听清时返回 null。录音由识别 App 自己负责，本应用不需要录音权限。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.streambox/voice",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(voiceIntent(null).resolveActivity(packageManager) != null)
                "listen" -> {
                    if (voiceResult != null) {
                        result.error("busy", "正在识别", null)
                    } else {
                        try {
                            voiceResult = result
                            @Suppress("DEPRECATION")
                            startActivityForResult(voiceIntent(call.argument<String>("prompt")), REQ_VOICE)
                        } catch (e: ActivityNotFoundException) {
                            voiceResult = null
                            result.error("unavailable", "这台设备没有语音识别", null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.streambox/platform",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // Dart 侧查询当前 Android 设备是否为 TV，用于切换 TV / 手机 UI
                "isTv" -> {
                    val uiModeManager =
                        getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
                    val isTv =
                        uiModeManager.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
                    result.success(isTv)
                }
                // 当前进程累计下载字节数，供 Dart 侧算网速（-1 / UNSUPPORTED 时返回 null）
                "rxBytes" -> {
                    val bytes = TrafficStats.getUidRxBytes(Process.myUid())
                    if (bytes == TrafficStats.UNSUPPORTED.toLong() || bytes < 0) {
                        result.success(null)
                    } else {
                        result.success(bytes)
                    }
                }
                // 仅播放页开启窗口级常亮；离开播放页后必须清除，不能污染整个 App 生命周期。
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(null)
                }
                // 投屏接收：开着时拿组播锁，关掉时放开（不计数，重复调用没关系）
                "multicastLock" -> {
                    setMulticastLock(call.argument<Boolean>("enabled") ?: false)
                    result.success(null)
                }
                // 投屏时显示的名字：系统设置里的设备名，没有时用型号
                "deviceName" -> {
                    val named =
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                            Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                        } else {
                            null
                        }
                    result.success(named?.takeIf { it.isNotBlank() } ?: Build.MODEL)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun setMulticastLock(enabled: Boolean) {
        if (!enabled) {
            multicastLock?.takeIf { it.isHeld }?.release()
            multicastLock = null
            return
        }
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        multicastLock =
            wifi.createMulticastLock("streambox-cast").apply {
                setReferenceCounted(false)
                acquire()
            }
    }

    private fun voiceIntent(prompt: String?) =
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            if (prompt != null) putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
        }

    @Deprecated("FlutterActivity 仍通过 onActivityResult 回传结果")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_VOICE) {
            val pending = voiceResult
            voiceResult = null
            val text =
                if (resultCode == RESULT_OK) {
                    data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
                } else {
                    null
                }
            pending?.success(text)
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        updates?.onResume()
    }

    override fun onPause() {
        updates?.onPause()
        super.onPause()
    }

    override fun onDestroy() {
        voiceResult = null
        setMulticastLock(false)
        updates?.close()
        updates = null
        super.onDestroy()
    }

    private companion object {
        const val REQ_VOICE = 0x5B01
    }
}
