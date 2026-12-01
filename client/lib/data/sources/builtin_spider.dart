import 'package:dio/dio.dart';

import '../models/site.dart';
import 'jianpian_spider.dart';

/// A spider-protocol site implemented in Dart. It speaks the same method
/// names and JSON shapes as the Android plugin host, so [CmsApi] can treat
/// both alike while this one runs on every platform.
abstract interface class BuiltinSpider {
  Future<Map<String, dynamic>> invoke(
    String method, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  });
}

/// Routes `csp_` entry points listed in [Site.builtinSpiderApis] to Dart.
class BuiltinSpiderClient {
  final Map<String, BuiltinSpider> _spiders;

  BuiltinSpiderClient(Dio dio)
    : _spiders = {JianpianSpider.api: JianpianSpider(dio)};

  BuiltinSpiderClient.withSpiders(this._spiders);

  /// Every API the model advertises as built in must have an implementation.
  Set<String> get apis => _spiders.keys.toSet();

  Future<Map<String, dynamic>> invoke(
    Site site,
    String method, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) {
    final spider = _spiders[site.api];
    if (!site.isBuiltinSpider || spider == null) {
      throw FormatException('${site.name} 不是内置插件片源');
    }
    if (cancelToken?.isCancelled ?? false) throw cancelToken!.cancelError!;
    return spider.invoke(method, params: params, cancelToken: cancelToken);
  }
}
