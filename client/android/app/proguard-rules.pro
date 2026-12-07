# Downloaded DEX references these names and methods outside R8's call graph.
-keep class com.github.catvod.crawler.** { *; }
-keep class com.whl.quickjs.** { *; }
-keep class okhttp3.** { *; }
-keep class okio.** { *; }
-keep class com.google.gson.** { *; }
-keepattributes Signature,*Annotation*

# 内嵌字幕（player/NativeSubtitlePlugin）按 playerId 反射读取 video_player 的播放器表。
-keepclassmembers class io.flutter.plugins.videoplayer.VideoPlayerPlugin {
    android.util.LongSparseArray videoPlayers;
}
