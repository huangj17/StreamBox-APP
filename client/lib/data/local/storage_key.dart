import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hive 用一个字节记录键的 UTF-8 长度。JSON 数组保留字段边界，
/// 摘要键固定为 67 个 ASCII 字节，且不含旧影片键必有的下划线。
String storageKeyFor(List<String> parts) =>
    'v2:${sha256.convert(utf8.encode(jsonEncode(parts)))}';

String videoStorageKey(String videoId, String siteKey) =>
    storageKeyFor(['video', videoId, siteKey]);
