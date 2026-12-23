// OBE 的登录、作业与课件。全部对着本机的假服务器，没有真账号。
import 'dart:convert';
import 'dart:io' show Directory, File;
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/systems/obe/obe.dart';

// 结构照 2026-12-22 在平台上看到的，内容是编的。
const _menu = '''
<ul class="nav navbar-nav"><li class="dropdown" id="header-course"><ul class="dropdown-menu">
<li><a href="/index/notice/index/cno/2026aaaa1111bbbb.html">DBMS 2026</a></li>
<li><a href="/index/notice/index/cno/2026cccc2222dddd.html"> 网络与通信 </a></li>
<li class="divider"></li><li><a href="/index/square/index.html">课程广场</a></li></ul></li></ul>''';

const _page = '''$_menu
<div class="panel panel-default" id="panel-31"><div class="panel-heading">
<span class="hide">3</span><span class="hide" htype="3">3</span>
<a class="accordion-toggle title homework-title" id="hno-31"> 实验 4
  查询分析</a><span><small>大作业</small></span>
<span id="hw-check-31" class="hw-check unfinished pull-right"></span>
<span class="hide deadline">2026-12-23 22:00:00</span></div>
<div class="panel-body out collapse" id="collapse-31">
<div><small class="time pull-right">2026-12-10 18:04:55</small><span class="content"><p>写出执行计划。</p><p>交&nbsp;PDF<br>一人一份</p></span></div>
<div><label class="label label-default">截止日期：</label><span id="deadline-31">2026-12-23 22:00:00</span></div>
<div><span class="fujian">附件:</span><table class="table"><tbody><tr><td>
<form action="/index/common/homeworkDownload.html" method="POST" class="inline">
<input type="hidden" name="fname" value="实验 4 说明.pdf"><input type="hidden" name="fno" value="77">
<input type="submit" name="submit" value="实验 4 说明.pdf" class="btn btn-link"></form>
<span class="hide">2026-12-10 18:04:55</span></td></tr></tbody></table></div></div></div>
<div class="panel panel-default" id="panel-30"><a class="homework-title">实验 3</a>
<span class="hw-check finished pull-right">已提交</span>
<div class="row"><form action="/index/common/homeworkDownload.html"><input name="fname" value="我交的.pdf"><input name="fno" value="9"></form></div></div>
<div id="panel-heading">别的面板</div>''';

String _documents(int page) => '''$_menu<table class="table table-striped"><tbody>
<tr><td><form action="/index/common/documentDownload.html" method="POST" class="inline">
<input type="hidden" name="fname" value="$page.讲义.pdf"><input type="hidden" name="fno" value="10$page">
<input type="submit" name="submit" value="$page.讲义.pdf"></form><small class="pull-right">2026-12-0$page 21:58:56</small></td></tr>
</tbody></table><form action="/index/feed_back/Add.html"></form>
${page < 3 ? '<a href="/index/document/index/cno/x/p/${page + 1}.html">下一页</a>' : '<a href="/index/document/index/cno/x/p/1.html">1</a>'}''';

/// 假的平台：[online] 是会话还在不在。
class _Obe implements HttpClientAdapter {
  bool online = false;
  Map<String, Object?> answer = {'status': 2, 'initial': 0};
  final sent = <String>[];

  /// 要下载的文件；[broken] 时回的是网页。
  final asked = <String>[];
  bool broken = false;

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
    if (path.contains('Download')) {
      asked.add(utf8.decode([await for (final part in body!) ...part]));
      return broken
          ? ResponseBody.fromString('<html>', 200, headers: {'content-type': ['text/html']})
          : ResponseBody.fromBytes([1, 2, 3], 200, headers: {'content-type': ['application/octet-stream']});
    }
    if (path.contains('/document/')) {
      final page = int.parse(RegExp(r'/p/(\d)').firstMatch(path)?[1] ?? '1');
      return ResponseBody.fromString(_documents(page), 200);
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
      onExpired: (a) async => stored = a.expire(),
    );
  });

  test('读作业页', () {
    final [a, b] = parseHomeworks(_page);
    expect((a.id, a.title, a.due, a.finished), ('31', '实验 4 查询分析', DateTime(2026, 12, 23, 22), false));
    expect(a.text, '写出执行计划。\n交 PDF\n一人一份');
    expect(a.at, DateTime(2026, 12, 10, 18, 4, 55));
    expect(a.files.map((f) => (f.id, f.name, f.path, f.at)),
        [('77', '实验 4 说明.pdf', '/index/common/homeworkDownload.html', DateTime(2026, 12, 10, 18, 4, 55))]);
    // 自己交上去的不算老师给的附件。
    expect((b.id, b.text, b.due, b.finished, b.files.length), ('30', '', null, true, 0));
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
    expect(ObeAccount.fromJson(stored!.toJson()).expired, isTrue);
  });

  test('课程菜单；菜单没有了要报错', () {
    expect(parseCourses(_page).map((c) => (c.id, c.name)), [('2026aaaa1111bbbb', 'DBMS 2026'), ('2026cccc2222dddd', '网络与通信')]);
    expect(() => parseCourses('<html></html>'), throwsFormatException);
  });

  test('大纲里的课程名与教师，没填课程名的是空的', () {
    String page(String course) => '$_menu<table><tr><td>课程名称</td><td> $course </td></tr>'
        '<tr><td>教学班号</td> <td>2026aaaa</td></tr></table><h4>教师基本信息</h4>'
        '<p>教师职工号 1</p><p>教师姓名 <b>张孝</b></p><p>教师联系电话</p>';
    expect(parseOutline(page('计算机网络')), (course: '计算机网络', teacher: '张孝'));
    expect(parseOutline(page('')), (course: '', teacher: '张孝'));
    expect(parseOutline('<p>别的页面</p>'), (course: '', teacher: ''));
  });

  test('课件翻到最后一页', () async {
    server.online = true;
    final files = await client.documents('x');
    expect(files.map((f) => f.name), ['1.讲义.pdf', '2.讲义.pdf', '3.讲义.pdf']);
    expect(files.first.at, DateTime(2026, 12, 1, 21, 58, 56));
  });

  test('下载：掉线先登录；回的是网页就报错，不留半个文件', () async {
    final dir = await Directory.systemTemp.createTemp('obe');
    addTearDown(() => dir.delete(recursive: true));
    const file = ObeFile(id: '101', name: 'a.pdf', path: '/index/common/documentDownload.html');
    await client.download(file, '${dir.path}/a.pdf');
    expect(await File('${dir.path}/a.pdf').readAsBytes(), [1, 2, 3]);
    expect(server.sent, hasLength(1));
    expect(server.asked, ['fname=a.pdf&fno=101']);
    server.broken = true;
    await expectLater(client.download(file, '${dir.path}/b.pdf'), throwsStateError);
    expect(await File('${dir.path}/b.pdf').exists(), isFalse);
  });

  test('没记住密码：会话过期后要重新登录', () async {
    stored = const ObeAccount(number: '2026000000');
    await expectLater(client.homeworks('a'), throwsA(isA<ObeSignInRequired>()));
    expect((server.sent.length, stored!.expired), (0, true));
  });

  test('没登录过就不联系登录接口', () async {
    stored = null;
    await expectLater(client.homeworks('a'), throwsA(isA<ObeSignInRequired>()));
    expect(server.sent, isEmpty);
  });
}
