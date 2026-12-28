// 从登录到取回各门课的整条路：真的 provider 与客户端，对着假服务器。
import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart' show portalSystem;
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/systems/portal/identity.dart';

import '../support/snapshots.dart';
import '../voice/fake_voice.dart' show MemorySecrets;

const _menu = '<li class="dropdown" id="header-course"><ul class="dropdown-menu">'
    '<li><a href="/index/notice/index/cno/2026aaaa.html">DBMS 2026</a></li>'
    '<li><a href="/index/notice/index/cno/2026bbbb.html">网络与通信</a></li></ul></li>';

/// 会话认 Cookie；请求过哪些地址都记下。
class _Site implements HttpClientAdapter {
  final asked = <String>[];

  /// 正在处理的有几个，最多时有几个。
  int _open = 0, most = 0;

  int count(String part) => asked.where((p) => p.contains(part)).length;

  /// 这些地址打不开。
  Set<String> broken = {};

  ResponseBody _html(String body, [int status = 200, Map<String, List<String>> headers = const {}]) =>
      ResponseBody.fromBytes(utf8.encode(body), status, headers: {
        'content-type': ['text/html; charset=utf-8'],
        ...headers,
      });

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    _open++;
    if (_open > most) most = _open;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    try {
      return await _answer(options);
    } finally {
      _open--;
    }
  }

  Future<ResponseBody> _answer(RequestOptions options) async {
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

ProviderContainer _open(_Site site, {SnapshotStore? disk, DateTime Function()? clock}) {
  final container = ProviderContainer.test(retry: (_, _) => null, overrides: [
    secretStoreProvider.overrideWithValue(MemorySecrets()),
    if (disk != null) snapshotStoreProvider.overrideWithValue(disk),
    if (clock != null) sourceClockProvider.overrideWithValue(clock),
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

  test('同时最多发 4 个；大纲存着，7 天以后再取', () async {
    final site = _Site();
    final disk = MemorySnapshots();
    var now = DateTime(2026, 12, 25, 9);
    final container = _open(site, disk: disk, clock: () => now);
    await container.read(obeAccountProvider.notifier).signIn('2026000000', 'x', remember: true);
    await container.read(obeContentProvider.future);
    expect(site.most, 4);
    expect((site.count('/Outline/'), site.count('/homework/')), (2, 2));

    // 大纲没填的隔一天再看。
    now = now.add(const Duration(hours: 20));
    await container.refresh(obeContentProvider.future);
    expect((site.count('/Outline/'), site.count('/homework/')), (2, 4));
    now = now.add(const Duration(hours: 5));
    await container.refresh(obeContentProvider.future);
    expect(site.count('/Outline/'), 4);

    // 填了的隔七天。
    await writeSnapshot(
      disk,
      'obeOutlines',
      SnapshotCodec<Object?>(encode: (v) => v, decode: (v) => v),
      {
        for (final id in ['2026aaaa', '2026bbbb'])
          id: {'course': '数据库系统概论', 'teacher': '某某', 'at': now.toIso8601String()},
      },
      now,
    );
    now = now.add(const Duration(days: 6));
    final contents = await container.refresh(obeContentProvider.future);
    expect(contents.first.outline.course, '数据库系统概论');
    expect(site.count('/Outline/'), 4);
    now = now.add(const Duration(days: 2));
    await container.refresh(obeContentProvider.future);
    expect(site.count('/Outline/'), 6);
  });

  test('作业页打不开：报错写明是哪个地址', () async {
    final site = _Site()..broken = {'/homework/'};
    final container = _open(site);
    await container.read(obeAccountProvider.notifier).signIn('2026000000', 'x', remember: true);
    await expectLater(container.read(obeContentProvider.future),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('/index/homework/index/cno/2026aaaa.html'))));
  });

  test('没登录数智人大：报的就是要登录，不裹成别的错', () async {
    final container = ProviderContainer.test(retry: (_, _) => null, overrides: [
      secretStoreProvider.overrideWithValue(MemorySecrets()),
      accountProvider.overrideWith(
          (ref) async => throw SessionExpired(portalSystem, portalSystem.probe, portalSystem.probe)),
    ]);
    container.listen(obeContentProvider, (_, _) {}, onError: (_, _) {});
    await expectLater(container.read(obeContentProvider.future), throwsA(isA<SessionExpired>()));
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
