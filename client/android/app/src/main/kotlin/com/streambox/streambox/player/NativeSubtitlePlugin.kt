package com.streambox.streambox.player

import android.graphics.Bitmap
import android.graphics.Typeface
import android.text.Layout
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.UnderlineSpan
import android.util.Log
import android.util.LongSparseArray
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.videoplayer.VideoPlayer
import io.flutter.plugins.videoplayer.VideoPlayerPlugin
import java.io.ByteArrayOutputStream
import java.lang.reflect.Field

/**
 * 内嵌字幕。video_player 只开放了音轨选择：拿不到文本轨，也不输出字幕。
 *
 * 按 Dart 传来的 playerId 找到 video_player 创建的 ExoPlayer，列出文本轨（MKV / MP4 里的
 * SRT、ASS、PGS、VobSub、WebVTT、TX3G 等，Media3 在解封装时就解析好），按选择改轨，
 * 再把 ExoPlayer 解出的字幕发回 Dart（文字带粗斜体、颜色，图片字幕压成 PNG），
 * 由 Flutter 画在画面上，播放控制层仍盖在字幕上面。
 *
 * 通道：`com.streambox/subtitles`（attach / select / detach），
 * 每个播放器一条事件通道 `com.streambox/subtitles/<playerId>`。
 */
class NativeSubtitlePlugin(
    private val videoPlayerPlugin: () -> VideoPlayerPlugin?,
) : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var messenger: BinaryMessenger? = null
    private var channel: MethodChannel? = null
    private val sessions = HashMap<Long, SubtitleSession>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        messenger = binding.binaryMessenger
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        sessions.values.forEach(SubtitleSession::close)
        sessions.clear()
        channel?.setMethodCallHandler(null)
        channel = null
        messenger = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Number>("playerId")?.toLong()
        if (id == null) {
            result.error("bad_args", "缺少 playerId", null)
            return
        }
        when (call.method) {
            "attach" -> result.success(attach(id))
            "select" -> result.success(sessions[id]?.select(call.argument<String>("track")) ?: false)
            "detach" -> {
                sessions.remove(id)?.close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun attach(id: Long): Boolean {
        sessions.remove(id)?.close()
        // 热重启等场景 video_player 会直接释放全部播放器，顺手清掉已经失效的会话
        sessions.entries.removeAll { (otherId, session) ->
            (exoPlayer(otherId) !== session.player).also { stale -> if (stale) session.close() }
        }
        val messenger = messenger ?: return false
        val player = exoPlayer(id) ?: return false
        sessions[id] = SubtitleSession(player, EventChannel(messenger, "$CHANNEL/$id"))
        return true
    }

    private fun exoPlayer(id: Long): ExoPlayer? =
        try {
            val players = videoPlayerPlugin()?.let { playersField.get(it) } as? LongSparseArray<*>
            (players?.get(id) as? VideoPlayer)?.exoPlayer
        } catch (e: ReflectiveOperationException) {
            Log.w(TAG, "video_player 内部结构变了，读不到内嵌字幕", e)
            null
        }

    companion object {
        const val CHANNEL = "com.streambox/subtitles"
        private const val TAG = "NativeSubtitles"

        /**
         * VideoPlayerPlugin 没有按 id 取播放器的公开方法，只能读这个私有字段。
         * 字段名由 NativeSubtitlePluginTest 守住，release 混淆时由 proguard-rules.pro 保留。
         */
        internal val playersField: Field by lazy {
            VideoPlayerPlugin::class.java.getDeclaredField("videoPlayers").apply { isAccessible = true }
        }
    }
}

/** 一个播放器的字幕：轨道列表、选择和当前要显示的字幕。都在主线程上。 */
@OptIn(UnstableApi::class)
internal class SubtitleSession(
    val player: ExoPlayer,
    private val events: EventChannel,
) : Player.Listener, EventChannel.StreamHandler {
    private var sink: EventChannel.EventSink? = null

    /** [AUTO]：ExoPlayer 自己挑（默认 / 强制轨、语言偏好）；[OFF]：关闭；其余为 [trackId]。 */
    private var mode = AUTO

    // PGS 等图片字幕：同一张图常被连续发几次，只压一次 PNG
    private var lastBitmap: Bitmap? = null
    private var lastPng: ByteArray? = null

    init {
        player.addListener(this)
        events.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        sendTracks(player.currentTracks)
        sendCues(player.currentCues)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onTracksChanged(tracks: Tracks) = sendTracks(tracks)

    override fun onCues(cueGroup: CueGroup) = sendCues(cueGroup)

    /** [track] 为 null 时关闭字幕。找不到这条轨时返回 false，选择不变。 */
    fun select(track: String?): Boolean {
        val wanted = track ?: OFF
        val params = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, wanted == OFF)
        if (wanted != AUTO && wanted != OFF) {
            val (group, index) = find(player.currentTracks, wanted) ?: return false
            params.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, index))
        }
        mode = wanted
        player.trackSelectionParameters = params.build()
        sendTracks(player.currentTracks)
        return true
    }

    fun close() {
        player.removeListener(this)
        events.setStreamHandler(null)
        sink = null
        lastBitmap = null
        lastPng = null
    }

    private fun sendTracks(tracks: Tracks) {
        val sink = sink ?: return
        val list = ArrayList<Map<String, Any?>>()
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_TEXT) continue
            for (i in 0 until group.length) {
                // 解析不了的格式选了也不会显示，不列出来
                if (!group.isTrackSupported(i)) continue
                val format = group.getTrackFormat(i)
                list += mapOf(
                    "id" to trackId(group, i),
                    "label" to format.label,
                    "language" to format.language,
                    "codec" to sourceMime(format),
                    "selected" to group.isTrackSelected(i),
                    "forced" to (format.selectionFlags and C.SELECTION_FLAG_FORCED != 0),
                )
            }
        }
        sink.success(mapOf("type" to "tracks", "mode" to mode, "tracks" to list))
    }

    private fun sendCues(group: CueGroup) {
        val sink = sink ?: return
        sink.success(mapOf("type" to "cues", "cues" to group.cues.mapNotNull(::encode)))
    }

    private fun encode(cue: Cue): Map<String, Any?>? {
        val out = HashMap<String, Any?>()
        val bitmap = cue.bitmap
        val text = cue.text
        if (bitmap != null) {
            out["bitmap"] = png(bitmap) ?: return null
            out["bitmapWidth"] = bitmap.width
            out["bitmapHeight"] = bitmap.height
            if (cue.bitmapHeight != Cue.DIMEN_UNSET) out["height"] = cue.bitmapHeight.toDouble()
        } else if (!text.isNullOrBlank()) {
            out["text"] = text.toString()
            if (text is Spanned) spans(text).takeIf { it.isNotEmpty() }?.let { out["spans"] = it }
            when (cue.textAlignment) {
                Layout.Alignment.ALIGN_NORMAL -> out["align"] = "start"
                Layout.Alignment.ALIGN_OPPOSITE -> out["align"] = "end"
                Layout.Alignment.ALIGN_CENTER -> out["align"] = "center"
                null -> {}
            }
            if (cue.textSizeType != Cue.TYPE_UNSET && cue.textSize != Cue.DIMEN_UNSET) {
                out["textSize"] = cue.textSize.toDouble()
                out["textSizeType"] = cue.textSizeType
            }
        } else {
            return null
        }
        if (cue.line != Cue.DIMEN_UNSET && cue.lineType != Cue.TYPE_UNSET) {
            out["line"] = cue.line.toDouble()
            out["lineType"] = cue.lineType
        }
        if (cue.lineAnchor != Cue.TYPE_UNSET) out["lineAnchor"] = cue.lineAnchor
        if (cue.position != Cue.DIMEN_UNSET) out["position"] = cue.position.toDouble()
        if (cue.positionAnchor != Cue.TYPE_UNSET) out["positionAnchor"] = cue.positionAnchor
        if (cue.size != Cue.DIMEN_UNSET) out["size"] = cue.size.toDouble()
        return out
    }

    private fun spans(text: Spanned): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        for (span in text.getSpans(0, text.length, Any::class.java)) {
            val style = HashMap<String, Any>()
            when (span) {
                is StyleSpan -> {
                    if (span.style and Typeface.BOLD != 0) style["bold"] = true
                    if (span.style and Typeface.ITALIC != 0) style["italic"] = true
                }
                is UnderlineSpan -> style["underline"] = true
                is StrikethroughSpan -> style["strike"] = true
                is ForegroundColorSpan -> style["color"] = span.foregroundColor
            }
            if (style.isEmpty()) continue
            style["start"] = text.getSpanStart(span)
            style["end"] = text.getSpanEnd(span)
            out += style
        }
        return out
    }

    private fun png(bitmap: Bitmap): ByteArray? {
        if (bitmap === lastBitmap) return lastPng
        val bytes = try {
            ByteArrayOutputStream().use { stream ->
                if (bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)) stream.toByteArray() else null
            }
        } catch (e: RuntimeException) {
            Log.w("NativeSubtitles", "图片字幕编码失败", e)
            null
        }
        lastBitmap = bitmap
        lastPng = bytes
        return bytes
    }

    companion object {
        const val AUTO = "auto"
        const val OFF = "off"

        /** 轨道组 id 在一次播放里不变，不随组的先后顺序变化。 */
        fun trackId(group: Tracks.Group, index: Int) = "${group.mediaTrackGroup.id}#$index"

        fun find(tracks: Tracks, id: String): Pair<Tracks.Group, Int>? {
            for (group in tracks.groups) {
                if (group.type != C.TRACK_TYPE_TEXT) continue
                for (i in 0 until group.length) if (trackId(group, i) == id) return group to i
            }
            return null
        }

        /** 解封装时已转成 Media3 内部格式的轨道，原始格式记在 codecs 里。 */
        fun sourceMime(format: Format): String? =
            if (format.sampleMimeType == MimeTypes.APPLICATION_MEDIA3_CUES) format.codecs else format.sampleMimeType
    }
}
