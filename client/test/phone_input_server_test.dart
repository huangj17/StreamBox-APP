import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/lan/phone_input_server.dart';

void main() {
  Future<(int, String)> request(
    Uri url, {
    String method = 'GET',
    String? text,
  }) async {
    final client = HttpClient();
    try {
      final local = url.replace(host: '127.0.0.1');
      final req = await client.openUrl(method, local);
      if (text != null) {
        req.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
          charset: 'utf-8',
        );
        req.write('text=${Uri.encodeQueryComponent(text)}');
      }
      final res = await req.close();
      return (res.statusCode, await res.transform(utf8.decoder).join());
    } finally {
      client.close(force: true);
    }
  }

  test('手机网页：口令不对 404，GET 出表单，POST 片名送到电视', () async {
    final server = await PhoneInputServer.start(
      PhoneInputKind.search,
      host: '127.0.0.1',
      port: 0,
    );
    addTearDown(server.close);
    expect(server.url.path, matches(RegExp(r'^/[a-z0-9]{6}$')));

    final (missing, _) = await request(server.url.replace(path: '/nope'));
    expect(missing, HttpStatus.notFound);

    final (ok, page) = await request(server.url);
    expect(ok, HttpStatus.ok);
    expect(page, contains('搜索片名'));
    expect(page, contains('<form method="post"'));

    final got = server.submissions.first;
    final (empty, emptyPage) = await request(
      server.url,
      method: 'POST',
      text: '  ',
    );
    expect(empty, HttpStatus.badRequest);
    expect(emptyPage, contains('先输入片名'));
    final (posted, done) = await request(
      server.url,
      method: 'POST',
      text: ' 庆余年 ',
    );
    expect(posted, HttpStatus.ok);
    expect(done, contains('已经发给电视'));
    expect(await got, '庆余年');
  });

  test('配置源只收 http(s) 地址，网页里的内容会转义', () async {
    final server = await PhoneInputServer.start(
      PhoneInputKind.source,
      host: '127.0.0.1',
      port: 0,
    );
    addTearDown(server.close);
    final (bad, page) = await request(
      server.url,
      method: 'POST',
      text: '<b>ftp://x</b>',
    );
    expect(bad, HttpStatus.badRequest);
    expect(page, contains('请粘贴以 http:// 或 https:// 开头的地址'));
    expect(page, isNot(contains('<b>ftp')));
    final got = server.submissions.first;
    await request(
      server.url,
      method: 'POST',
      text: 'https://a.example/tv.json',
    );
    expect(await got, 'https://a.example/tv.json');
  });

  test('局域网地址判断', () {
    expect(PhoneInputServer.isPrivateIPv4('192.168.1.20'), isTrue);
    expect(PhoneInputServer.isPrivateIPv4('10.0.0.8'), isTrue);
    expect(PhoneInputServer.isPrivateIPv4('172.20.1.1'), isTrue);
    expect(PhoneInputServer.isPrivateIPv4('172.40.1.1'), isFalse);
    expect(PhoneInputServer.isPrivateIPv4('8.8.8.8'), isFalse);
    expect(PhoneInputServer.isPrivateIPv4('x'), isFalse);
  });
}
