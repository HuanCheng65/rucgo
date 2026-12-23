/// OBE（信息学院课程平台 UniCourse+，unicourse.ruc.edu.cn）：登录，各门课的作业与课件。
///
/// **账号自成一套**，与统一身份认证无关：学号加另设的密码。连续输错几次账号会冻结约一天，
/// 冻结时密码对了也报错（2026-12-02 实测）。所以用存着的密码自动登录只试一次，被拒就记下
/// 来，之后不再自己试，等用户重新输入，见 [ObeClient]。
///
/// 页面由服务端渲染，掉线时任何地址都 302 到 [ObeClient.signInPage]。校外由学校的
/// WebVPN 网关拦着，网关那一层 [RucHttp] 会处理。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show Response;
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;

import '../../net/http_client.dart';

/// 存在本机的账号。
class ObeAccount {
  const ObeAccount({required this.number, this.password, this.expired = false});

  factory ObeAccount.fromJson(Map<String, dynamic> json) => ObeAccount(
        number: json['number'] as String,
        password: json['password'] as String?,
        expired: json['expired'] as bool? ?? false,
      );

  final String number;

  /// 用户选了不记住密码时是 null。
  final String? password;

  /// 要用户重新登录：平台拒绝了存着的密码（改过密码，或账号冻结了），或者没有存密码而
  /// 会话过期了。为真时不再自动登录。
  final bool expired;

  ObeAccount expire() => ObeAccount(number: number, password: password, expired: true);

  Map<String, dynamic> toJson() => {'number': number, 'password': ?password, if (expired) 'expired': true};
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

/// 平台上的一门课。
class ObeCourse {
  const ObeCourse({required this.id, required this.name});

  /// 教学班号，如「2026wb2ovj0mt1l7」，与教务的课程号无关。
  final String id;

  /// 老师起的名字，如「DBMS 2026」，常与课表上的课程名不同。
  final String name;
}

/// 大纲里写的正式课程名与教师姓名，没填的是空的。
typedef ObeOutline = ({String course, String teacher});

/// 作业的附件或课件。
class ObeFile {
  const ObeFile({required this.id, required this.name, required this.path, this.at});

  final String id;
  final String name;

  /// 下载的地址，附件与课件不同。
  final String path;

  /// 上传时间。
  final DateTime? at;
}

/// 一项作业，照平台写的。
class ObeHomework {
  const ObeHomework({
    required this.id,
    required this.title,
    required this.text,
    this.due,
    this.at,
    this.finished,
    this.files = const [],
  });

  final String id;
  final String title;

  /// 老师写的要求，纯文字，段落之间换行。
  final String text;

  /// 没写截止时间是 null。
  final DateTime? due;

  /// 发布时间。
  final DateTime? at;

  /// 平台标的「已提交」与否，不替它推断。没有标记是 null。
  final bool? finished;
  final List<ObeFile> files;
}

class ObeClient {
  ObeClient(this._http, {required this.account, required this.onExpired});

  final RucHttp _http;

  /// 现在存着的账号，没登录过是 null。
  final Future<ObeAccount?> Function() account;

  /// 存着的账号要重新登录了。
  final Future<void> Function(ObeAccount account) onExpired;

  static final base = Uri.parse('https://unicourse.ruc.edu.cn');
  static final signInPage = base.resolve('/index/index/index.html');
  static final _signIn = base.resolve('/index/login/login.html');

  /// 一门课的作业页。
  static Uri homeworkPage(String course) => base.resolve('/index/homework/index/cno/$course.html');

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

  /// 丢掉这个平台的会话。
  Future<void> forget() => _http.jar.delete(base);

  /// 这个账号的全部课程，往期的也在里面。
  Future<List<ObeCourse>> courses() async => parseCourses(await _page(base.resolve('/index/home/index.html')));

  Future<List<ObeHomework>> homeworks(String course) async => parseHomeworks(await _page(homeworkPage(course)));

  /// 课件，新的在前。每页十条，全部取完。
  Future<List<ObeFile>> documents(String course) async {
    final all = <ObeFile>[];
    for (var page = 1;; page++) {
      final suffix = page == 1 ? '' : '/p/$page';
      final (:files, :more) =
          parseDocuments(await _page(base.resolve('/index/document/index/cno/$course$suffix.html')), page);
      all.addAll(files);
      if (!more) return all;
    }
  }

  /// 课程大纲里写的课程名与教师。
  Future<ObeOutline> outline(String course) async =>
      parseOutline(await _page(base.resolve('/index/Outline/index/cno/$course.html')));

  /// 把 [file] 下载到 [savePath]。
  Future<void> download(ObeFile file, String savePath) async {
    final url = base.resolve(file.path);
    try {
      final (_, response) =
          await _signed(() => _http.submitDownload(url, {'fname': file.name, 'fno': file.id}, savePath));
      final type = response.headers.value('content-type') ?? '';
      if (response.statusCode != 200 || type.contains('text/html')) {
        throw StateError('下载「${file.name}」失败：HTTP ${response.statusCode}，Content-Type $type');
      }
    } on Object {
      final partial = File(savePath);
      if (await partial.exists()) await partial.delete();
      rethrow;
    }
  }

  Future<String> _page(Uri url) async {
    final (at, response) = await _signed(() => _http.trace(url));
    if (response.statusCode != 200 || at.path != url.path) {
      throw StateError('取 $url 时到了 $at：HTTP ${response.statusCode}');
    }
    return response.data as String;
  }

  /// 发一个要登录的请求。掉线时用存着的密码登录一次再发，仍不行就抛 [ObeSignInRequired]。
  Future<(Uri, Response<dynamic>)> _signed(Future<(Uri, Response<dynamic>)> Function() send) async {
    final before = _signedIn;
    final first = await send();
    if (first.$1.path != signInPage.path) return first;
    // 几页同时发现掉线，只登录一次：每多试一次，离冻结就近一次。
    // 这一页发出之后别处已经登录好了的，直接重取。
    if (_signedIn == before) await (_again ??= _signInAgain().whenComplete(() => _again = null));
    final second = await send();
    if (second.$1.path == signInPage.path) throw const ObeSignInRequired();
    return second;
  }

  Future<void> _signInAgain() async {
    final stored = await account();
    if (stored == null || stored.expired) throw const ObeSignInRequired();
    if (stored.password case final password? when await signIn(stored.number, password) == ObeSignIn.done) {
      _signedIn++;
      return;
    }
    await onExpired(stored);
    throw const ObeSignInRequired();
  }
}

/// 顶栏「课程」菜单里的课。
List<ObeCourse> parseCourses(String page) {
  final document = html.parse(page);
  final menu = document.querySelector('#header-course');
  // 没有课的账号菜单也在；菜单都没有，说明页面变了，不能当成没有课。
  if (menu == null) throw const FormatException('OBE 页面上没有课程菜单');
  return [
    for (final a in menu.querySelectorAll('a[href*="/notice/index/cno/"]'))
      if (RegExp(r'/cno/(\w+)').firstMatch(a.attributes['href']!) case final m?) ObeCourse(id: m[1]!, name: _line(a)),
  ];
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
            at: _time(panel.querySelector('.time')),
            finished: switch (panel.querySelector('.hw-check')?.classes) {
              final c? when c.contains('unfinished') => false,
              final c? when c.contains('finished') => true,
              _ => null,
            },
            // 自己交上去的文件也是这种表单，在别处；老师给的在「附件」后面。
            files: _files(panel.querySelector('.fujian')?.parent),
          ),
    ];

/// 课件页第 [page] 页，[more] 是后面还有没有。
({List<ObeFile> files, bool more}) parseDocuments(String text, int page) {
  final document = html.parse(text);
  final files = _files(document.documentElement);
  return (
    files: files,
    more: files.isNotEmpty && document.querySelector('a[href*="/p/${page + 1}.html"]') != null,
  );
}

/// 大纲页。各项是「名目 内容」依次排着的文字，老师常常不填，内容就是空的。
ObeOutline parseOutline(String page) {
  final text = _line(html.parse(page).body!);
  String between(String from, String to) =>
      RegExp('$from(.*?)$to').firstMatch(text)?[1]?.trim() ?? '';
  return (course: between('课程名称', '教学班号'), teacher: between('教师姓名', '教师联系电话'));
}

/// [within] 里各个下载表单，一行一个文件。
List<ObeFile> _files(Element? within) => [
      for (final form in within?.querySelectorAll('form[action*="ownload"]') ?? const <Element>[])
        if ((_field(form, 'fname'), _field(form, 'fno')) case (final name?, final id?))
          ObeFile(id: id, name: name, path: form.attributes['action']!, at: _time(form.parent)),
    ];

String? _field(Element form, String name) => form.querySelector('input[name="$name"]')?.attributes['value'];

String _line(Element e) => e.text.replaceAll(RegExp(r'\s+'), ' ').trim();

/// 时间形如「2026-12-09 23:55:00」。
DateTime? _time(Element? e) {
  final m = e == null ? null : RegExp(r'(\d{4}-\d{2}-\d{2}) +(\d{2}:\d{2}(:\d{2})?)').firstMatch(_line(e));
  return m == null ? null : DateTime.parse('${m[1]} ${m[2]}');
}

/// 富文本里的文字。段落、列表项与 `<br>` 处换行。
String _text(Element? content) {
  if (content == null) return '';
  final copy = content.clone(true);
  for (final e in copy.querySelectorAll('br')) {
    e.replaceWith(html.parseFragment('\n'));
  }
  for (final e in copy.querySelectorAll('p, div, li, tr')) {
    e.append(html.parseFragment('\n').nodes.first);
  }
  return [
    for (final line in copy.text.split('\n'))
      if (line.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim() case final l when l.isNotEmpty) l,
  ].join('\n');
}
