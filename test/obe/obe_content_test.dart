// 从登录到取回各门课的整条路：真的 provider 与客户端，对着假服务器。
import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/systems/portal/identity.dart';

import '../voice/fake_voice.dart' show MemorySecrets;

const _menu = '<li class="dropdown" id="header-course"><ul class="dropdown-menu">'
    '<li><a href="/index/notice/index/cno/2026aaaa.html">DBMS 2026</a></li>'
    '<li><a href="/index/notice/index/cno/2026bbbb.html">网络与通信</a></li></ul></li>';

/// 会话认 Cookie；请求过哪些地址都记下。
class _Site implements HttpClientAdapter {
  final asked = <String>[];

  /// 这些地址打不开。
  Set<String> broken = {};

  ResponseBody _html(String body, [int status = 200, Map<String, List<String>> headers = const {}]) =>
      ResponseBody.fromBytes(utf8.encode(body), status, headers: {
        'content-type': ['text/html; charset=utf-8'],
        ...headers,
      });

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = options.uri.path;
    asked.add(path);
    if (path == '/index/login/login.html') {
      return _html('{"status":2,"initial":0}', 200, {
        'set-cookie': ['PHPSESSID=abc; path=/; HttpOnly'],
      });
    }
    if (path == '/index/index/index.html') return _html('登录');
    if (!'${options.headers['cookie']}'.contains('PHPSESSID=abc')) {
      return _html('', 302, {
        'location': ['/index/index/index.html'],
      });
    }
    if (broken.any(path.contains)) return _html('出错了', 404);
    if (path.contains('/document/')) {
      final page = RegExp(r'/p/(\d)').firstMatch(path)?[1] ?? '1';
      return _html('$_menu<table><tr><td><form action="/index/common/documentDownload.html">'
          '<input name="fname" value="$page.pdf"><input name="fno" value="$page"></form>'
          '<small>2026-12-01 10:00:00</small></td></tr></table>'
          '${page == '1' ? '<a href="${path.replaceFirst('/index', '').replaceFirst('.html', '')}/p/2.html">下一页</a>' : ''}');
    }
    if (path.contains('/homework/')) {
      return _html('$_menu<div id="panel-1"><a class="homework-title">作业</a>'
          '<span class="deadline">2026-12-30 22:00:00</span></div>');
    }
    return _html(_menu);
  }

  @override
  void close({bool force = false}) {}
}

ProviderContainer _open(_Site site) {
  final container = ProviderContainer.test(retry: (_, _) => null, overrides: [
    secretStoreProvider.overrideWithValue(MemorySecrets()),
    accountProvider.overrideWith((ref) async => const Account(identities: [], currentCode: '2026000000')),
    obeClientProvider.overrideWith((ref) => ObeClient(
          RucHttp(jar: CookieJar(), userAgent: 'test', adapter: site),
          account: () => ref.read(obeAccountProvider.future),
          onExpired: (a) => ref.read(obeAccountProvider.notifier).expire(a),
        )),
  ]);
  container.listen(obeContentProvider, (_, _) {}, onError: (_, _) {});
  return container;
}

void main() {
  test('大纲打不开：作业与课件照样有', () async {
    final site = _Site()..broken = {'/Outline/'};
    final container = _open(site);
    await container.read(obeAccountProvider.notifier).signIn('2026000000', 'x', remember: true);
    final contents = await container.read(obeContentProvider.future);
    expect(contents.map((c) => (c.homeworks.length, c.documents.length, c.outline)), [(1, 2, (course: '', teacher: '')), (1, 2, (course: '', teacher: ''))]);
  });

  test('作业页打不开：报错写明是哪个地址', () async {
    final site = _Site()..broken = {'/homework/'};
    final container = _open(site);
    await container.read(obeAccountProvider.notifier).signIn('2026000000', 'x', remember: true);
    await expectLater(container.read(obeContentProvider.future),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('/index/homework/index/cno/2026aaaa.html'))));
  });

  test('登录后取回各门课', () async {
    final site = _Site();
    final container = _open(site);
    expect(await container.read(obeContentProvider.future), isEmpty);
    expect(site.asked, isEmpty);

    await container.read(obeAccountProvider.notifier).signIn('2026000000', 'x', remember: true);
    final contents = await container.read(obeContentProvider.future);
    expect(contents.map((c) => c.course.name), ['DBMS 2026', '网络与通信']);
    expect(contents.first.homeworks.single.title, '作业');
    expect(contents.first.documents.map((d) => d.name), ['1.pdf', '2.pdf']);

    await container.read(obeAccountProvider.notifier).signOut();
    expect(await container.read(obeContentProvider.future), isEmpty);
  });
}
