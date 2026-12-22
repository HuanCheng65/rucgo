// OBE 的登录与作业。全部对着本机的假服务器，没有真账号；作业页按 2026-12-02 记下的选择器写，
// 不是平台的原样。
import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/systems/obe/obe.dart';

const _page = '''
<div id="panel-31"><h4 class="homework-title"> 实验 4
  查询分析</h4><span htype="1">普通作业</span>
<span class="deadline">截止时间：2026-12-23 22:00:00</span><span class="hw-check unfinished"></span>
<div class="content"><p>写出执行计划。</p><p>交&nbsp;PDF<br>一人一份</p></div></div>
<div id="panel-30"><h4 class="homework-title">实验 3</h4><span class="hw-check finished"></span></div>
<div id="panel-heading">别的面板</div>''';

/// 假的平台：[online] 是会话还在不在。
class _Obe implements HttpClientAdapter {
  bool online = false;
  Map<String, Object?> answer = {'status': 2, 'initial': 0};
  final sent = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = options.uri.path;
    if (path == '/index/login/login.html') {
      sent.add(utf8.decode([await for (final part in body!) ...part]));
      online = '${answer['status']}' == '2';
      return ResponseBody.fromString(jsonEncode(answer), 200, headers: {
        'content-type': ['text/html; charset=utf-8'],
      });
    }
    if (path == '/index/index/index.html') return ResponseBody.fromString('登录', 200);
    if (!online) {
      return ResponseBody.fromString('', 302, headers: {
        'location': ['/index/index/index.html'],
      });
    }
    return ResponseBody.fromString(_page, 200, headers: {
      'content-type': ['text/html; charset=utf-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Obe server;
  late ObeAccount? stored;
  late ObeClient client;

  setUp(() {
    server = _Obe();
    stored = const ObeAccount(number: '2026000000', password: 'a&b 1');
    client = ObeClient(
      RucHttp(jar: CookieJar(), userAgent: 'test', adapter: server),
      account: () async => stored,
      onRejected: (a) async => stored = a.reject(),
    );
  });

  test('读作业页', () {
    final [a, b] = parseHomeworks(_page);
    expect((a.id, a.title, a.due, a.finished), ('31', '实验 4 查询分析', DateTime(2026, 12, 23, 22), false));
    expect(a.text, '写出执行计划。\n交 PDF\n一人一份');
    expect((b.id, b.text, b.due, b.finished), ('30', '', null, true));
  });

  test('登录的几种结果', () async {
    Future<ObeSignIn> answer(Map<String, Object?> a) {
      server.answer = a;
      return client.signIn('1', '2');
    }

    expect(await answer({'status': 2, 'initial': 0}), ObeSignIn.done);
    expect(await answer({'status': '2', 'initial': '1'}), ObeSignIn.initialPassword);
    expect(await answer({'status': 1}), ObeSignIn.teacher);
    expect(await answer({'status': 0}), ObeSignIn.rejected);
    await expectLater(answer({'status': 9}), throwsStateError);
  });

  test('掉线时几页一起取，只登录一次', () async {
    final all = await Future.wait([client.homeworks('a'), client.homeworks('b'), client.homeworks('c')]);
    expect(all.map((l) => l.length), [2, 2, 2]);
    expect(server.sent, ['usernumber=2026000000&password=a%26b+1']);
  });

  test('密码被拒后不再自动登录', () async {
    server.answer = {'status': 0};
    for (var i = 0; i < 4; i++) {
      await expectLater(client.homeworks('a'), throwsA(isA<ObeSignInRequired>()));
    }
    expect(server.sent, hasLength(1));
    expect(ObeAccount.fromJson(stored!.toJson()).rejected, isTrue);
  });

  test('没登录过就不联系登录接口', () async {
    stored = null;
    await expectLater(client.homeworks('a'), throwsA(isA<ObeSignInRequired>()));
    expect(server.sent, isEmpty);
  });
}
