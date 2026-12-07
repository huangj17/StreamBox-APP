package com.streambox.streambox.player

import android.util.LongSparseArray
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugins.videoplayer.VideoPlayer
import org.junit.Assert.assertEquals
import org.junit.Test

/** 升级 video_player_android 后如果内部结构变了，这里先失败，而不是到电视上字幕入口悄悄消失。 */
class NativeSubtitlePluginTest {
    @Test fun readsPlayersFromVideoPlayerPlugin() {
        assertEquals(LongSparseArray::class.java, NativeSubtitlePlugin.playersField.type)
    }

    @Test fun videoPlayerExposesItsExoPlayer() {
        assertEquals(ExoPlayer::class.java, VideoPlayer::class.java.getMethod("getExoPlayer").returnType)
    }
}
