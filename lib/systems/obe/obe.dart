/// OBE（信息学院课程平台 UniCourse+，unicourse.ruc.edu.cn）：登录与各门课的作业。
///
/// **账号自成一套**，与统一身份认证无关：学号加另设的密码。连续输错几次账号会冻结约一天，
/// 冻结时密码对了也报错（2026-12-02 实测）。所以用存着的密码自动登录只试一次，被拒就记下
/// 来，之后不再自己试，等用户重新输入，见 [ObeClient]。
///
/// 页面由服务端渲染，掉线时任何地址都 302 到 [ObeClient.signInPage]。校外由学校的
/// WebVPN 网关拦着，网关那一层 [RucHttp] 会处理。
library;

import 'dart:convert';

import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;

import '../../net/http_client.dart';

/// 存在本机的账号。
class ObeAccount {
  const ObeAccount({required this.number, required this.password, this.rejected = false});

  factory ObeAccount.fromJson(Map<String, dynamic> json) => ObeAccount(
        number: json['number'] as String,
        password: json['password'] as String,
        rejected: json['rejected'] as bool? ?? false,
      );

  final String number;
  final String password;

  /// 平台拒绝过这份密码（改过密码，或账号冻结了）：不再拿它自动登录。
  final bool rejected;

  ObeAccount reject() => ObeAccount(number: number, password: password, rejected: true);

  Map<String, dynamic> toJson() => {'number': number, 'password': password, if (rejected) 'rejected': true};
}

/// 登录的结果。
enum ObeSignIn {
  done,

  /// 学号或密码不对，或者账号冻结了：平台对这两种回的是同一个状态。
  rejected,

  /// 还在用初始密码，平台要求先去网页改掉。
  initialPassword,

  /// 是教师账号，这里只有学生的页面。
  teacher,
}

/// 要用户重新登录 OBE 才能接着取。
class ObeSignInRequired implements Exception {
  const ObeSignInRequired();

  @override
  String toString() => 'OBE 需要重新登录';
}

/// 一项作业，照平台写的。
class ObeHomework {
  const ObeHomework({
    required this.id,
    required this.title,
    required this.text,
    this.due,
    this.finished,
  });

  final String id;
  final String title;

  /// 老师写的要求，纯文字，段落之间换行。
  final String text;

  /// 没写截止时间是 null。
  final DateTime? due;

  /// 平台标的「已完成」与否，不替它推断。没有标记是 null。
  final bool? finished;
}

class ObeClient {
  ObeClient(this._http, {required this.account, required this.onRejected});

  final RucHttp _http;

  /// 现在存着的账号，没登录过是 null。
  final Future<ObeAccount?> Function() account;

  /// 存着的密码被拒了。
  final Future<void> Function(ObeAccount account) onRejected;

  static final base = Uri.parse('https://unicourse.ruc.edu.cn');
  static final signInPage = base.resolve('/index/index/index.html');
  static final _signIn = base.resolve('/index/login/login.html');

  Future<void>? _again;

  /// 自动登录成功过几次。
  int _signedIn = 0;

  /// 用 [number] 与 [password] 登录一次，不重试。
  Future<ObeSignIn> signIn(String number, String password) async {
    final (_, response) = await _http.submitForm(_signIn, {'usernumber': number, 'password': password});
    final data = response.data;
    final Object? body;
    try {
      body = data is String ? jsonDecode(data) : data;
    } on FormatException {
      throw StateError('OBE 登录返回的不是 JSON：HTTP ${response.statusCode}');
    }
    if (body is! Map) throw StateError('OBE 登录返回的不是对象：HTTP ${response.statusCode}');
    return switch ('${body['status']}') {
      '0' => ObeSignIn.rejected,
      '1' => ObeSignIn.teacher,
      '2' => '${body['initial']}' == '1' ? ObeSignIn.initialPassword : ObeSignIn.done,
      final other => throw StateError('OBE 登录返回了不认识的状态 $other'),
    };
  }

  /// 课程 [course]（平台的教学班号）的作业。
  Future<List<ObeHomework>> homeworks(String course) async =>
      parseHomeworks(await _page(base.resolve('/index/homework/index/cno/$course.html')));

  /// 取一页。掉线时用存着的密码登录一次再取，仍不行就抛。
  Future<String> _page(Uri url) async {
    final before = _signedIn;
    var (at, response) = await _http.trace(url);
    if (at.path == signInPage.path) {
      // 几页同时发现掉线，只登录一次：每多试一次，离冻结就近一次。
      // 这一页发出之后别处已经登录好了的，直接重取。
      if (_signedIn == before) await (_again ??= _signInAgain().whenComplete(() => _again = null));
      (at, response) = await _http.trace(url);
      if (at.path == signInPage.path) throw const ObeSignInRequired();
    }
    if (response.statusCode != 200 || at.path != url.path) {
      throw StateError('取 $url 时到了 $at：HTTP ${response.statusCode}');
    }
    return response.data as String;
  }

  Future<void> _signInAgain() async {
    final stored = await account();
    if (stored == null || stored.rejected) throw const ObeSignInRequired();
    if (await signIn(stored.number, stored.password) == ObeSignIn.done) {
      _signedIn++;
      return;
    }
    await onRejected(stored);
    throw const ObeSignInRequired();
  }
}

/// 作业页里的各项作业，次序照页面。
List<ObeHomework> parseHomeworks(String page) => [
      for (final panel in html.parse(page).querySelectorAll('[id^="panel-"]'))
        if (panel.querySelector('.homework-title') case final title?)
          ObeHomework(
            id: panel.id.substring('panel-'.length),
            title: _line(title),
            text: _text(panel.querySelector('.content')),
            due: _time(panel.querySelector('.deadline')),
            finished: switch (panel.querySelector('.hw-check')?.classes) {
              final c? when c.contains('unfinished') => false,
              final c? when c.contains('finished') => true,
              _ => null,
            },
          ),
    ];

String _line(Element e) => e.text.replaceAll(RegExp(r'\s+'), ' ').trim();

/// 截止时间形如「2026-12-09 23:55:00」，前面可能带着字。
DateTime? _time(Element? e) {
  final m = e == null ? null : RegExp(r'(\d{4}-\d{2}-\d{2}) +(\d{2}:\d{2}(:\d{2})?)').firstMatch(_line(e));
  return m == null ? null : DateTime.parse('${m[1]} ${m[2]}');
}

/// 富文本里的文字。段落、列表项与 `<br>` 处换行。
String _text(Element? content) {
  if (content == null) return '';
  final copy = content.clone(true);
  for (final e in copy.querySelectorAll('br, p, div, li, tr')) {
    if (e.localName == 'br') {
      e.replaceWith(html.parseFragment('\n'));
    } else {
      e.append(html.parseFragment('\n').nodes.first);
    }
  }
  return [
    for (final line in copy.text.split('\n'))
      if (line.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim() case final l when l.isNotEmpty) l,
  ].join('\n');
}
