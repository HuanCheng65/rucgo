import 'dart:io';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../cache.dart';
import '../downloads.dart';
import '../json.dart';
import 'identity.dart';
import 'notice.dart';
import 'schedule.dart';
import 'service_app.dart';

/// 门户（my.ruc.edu.cn）的数据接口。
///
/// 仓库只管「这个系统能取到什么」。凭据怎么来、模块要不要先初始化，全在
/// [SessionManager] 里解决，这一层看不见。
class PortalRepository {
  PortalRepository(this._sessions, this._downloads, this._cache, this._accounts,
      {required Directory avatars})
      // ignore: prefer_initializing_formals
      : _avatars = avatars;

  final SessionManager _sessions;
  final Downloads _downloads;
  final JsonCache _cache;

  /// 账号记录单独一个目录：换身份时 [clearCache] 清的是上一个身份的校历，账号记录
  /// 要留着——别的身份已经查到的培养层次还用得上。
  final JsonCache _accounts;

  /// 头像图片存放的目录，按学工号一人一个文件。
  final Directory _avatars;

  /// `_p` 是门户的调用来源标识，Base64 解出来是 `as=3`。
  ///
  /// **不能省。**不带它，服务端返回 HTTP 200、`resultCode: 1`、`result: null`，
  /// 既不报错也不给数据。值来自浏览器里通知模块的真实请求。
  static const _source = 'YXM9Mw==';

  /// 办事大厅那个模块的调用来源标识，与通知的不是同一个。
  ///
  /// 传错不会报错，服务端照样回 `result: "1"`，只是把 `data` 换成空数组。这类
  /// 参数一律照抄浏览器里的真实请求，不要跨模块复用。
  static const _serviceSource = 'YXM9MiZwPTEmbT1OJg__';

  /// 日程中心那个模块的调用来源标识。解出来是 `at=1&p=1&m=N&`，与前两个都不同。
  static const _calendarSource = 'YXQ9MSZwPTEmbT1OJg__';

  /// 通知公告所在的栏目。
  static const _noticeFolder = '597';

  static const _host = 'https://my.ruc.edu.cn';
  static final _notices =
      Uri.parse('$_host/mnews/_web/apps/notice/view/api/notices.rst');
  static final _baseinfo =
      Uri.parse('$_host/mnews/_web/apps/notice/base/api/baseinfo.rst');

  static const _accountKey = 'account';

  /// 这个人名下的全部身份、各自的培养层次、现在登录的是哪一个。
  ///
  /// **登录后取一次存在本机，之后只读本机。**身份与层次不会自己变：换身份时
  /// [refreshAccount] 重取，退出时 [forgetAccount] 清掉。这样冷启动不用等网络，
  /// 没网时成绩页与课表页也知道该按哪种身份显示。
  Future<Account> account() async {
    final cached = await _accounts.read(_accountKey);
    if (cached != null) return Account.fromJson(asJsonObject(cached.value));
    return refreshAccount();
  }

  /// 本机记着登录过的账号。退出之后就没有了；后台取数据此判断该不该取。
  Future<bool> hasAccount() async => await _accounts.read(_accountKey) != null;

  /// 向门户重取身份列表与当前身份的培养层次，存下来。
  ///
  /// 门户只告诉你**当前**身份是什么层次；别的身份的层次沿用以前当过当前身份时
  /// 记下的，所以切来切去之后每个身份都会标上。
  Future<Account> refreshAccount() async {
    // 身份列表只认 POST（GET 回 551 Method Not Allowed）。
    final listed = await _sessions.post(
        portalSystem, Uri.parse('$_host/cuc/v4/human/multi/get'), const {});
    final (identities, current) = parseIdentities(asJsonObject(listed.data));

    final mine = await _sessions.get(portalSystem,
        Uri.parse('$_host/lapp/_web/_customizes/ruc/userdata/view/api/mydata.rst'));
    final level = parseStudyLevel(asJsonObject(mine.data));

    final before = await _accounts.read(_accountKey);
    final known = {
      if (before != null)
        for (final i in Account.fromJson(asJsonObject(before.value)).identities)
          i.code: i.levelText,
    };
    final account = Account(
      identities: [
        for (final i in identities)
          i.withLevel(i.code == current ? level : known[i.code]),
      ],
      currentCode: current,
    );
    await _accounts.write(_accountKey, account.toJson());
    return account;
  }

  /// 退出时清掉账号记录：下一个登录的未必是同一个人。
  Future<void> forgetAccount() => _accounts.clear();

  /// 把 [identity] 设为主身份。**这一步只改门户那边的记录**，CAS 的登录还是原来
  /// 的身份；要接着在 WebView 里走一遍 [casSwitchUrl] 才真正换过去。
  Future<void> setMainIdentity(Identity identity) async {
    final response = await _sessions.post(
      portalSystem,
      Uri.parse('$_host/cuc/v4/human/multi/setMain'),
      {'humCode': identity.code, 'orgCode': identity.orgCode},
    );
    final body = asJsonObject(response.data);
    if (body['resultCode'] != 0) {
      throw StateError('设置主身份失败：${body['errorMsg'] ?? body['resultCode']}');
    }
  }

  /// 让 CAS 换成 [identity] 的地址。网页在 `setMain` 成功后整页跳到这里，CAS 校验
  /// 完再回到门户首页。
  static Uri casSwitchUrl(Identity identity) => Uri.parse(
      'https://cas.ruc.edu.cn/cas/account/check').replace(queryParameters: {
        'target': identity.code,
        'service': '$_host/?_userid=${identity.code}',
      });

  /// 门户认为现在登录的是谁（学工号）。切换身份后拿它核对，不信「应该已经换了」。
  Future<String> currentCode() async {
    final response = await _sessions.get(portalSystem,
        Uri.parse('$_host/sopplus/_web/portal/api/user/loginInfo.rst'));
    final data = asJsonObject(response.data)['data'];
    if (data is! Map || data['loginName'] == null) {
      throw const FormatException('登录信息里没有 loginName');
    }
    return '${data['loginName']}';
  }

  /// 丢掉本机存的校历。换身份、退出时用。
  Future<void> clearCache() => _cache.clear();

  Future<NoticePage> notices({
    int page = 1,
    int rows = 20,
    NoticeQuery query = const NoticeQuery(),
  }) async {
    final response = await _sessions.get(
      portalSystem,
      _notices.replace(queryParameters: {
        '_p': _source,
        'siteFolderId': _noticeFolder,
        'enabledCache': '1',
        'page': '$page',
        'rows': '$rows',
        ...query.params,
      }),
    );
    return parseNotices(asJsonObject(response.data));
  }

  /// 分类与部门清单。整个通知模块的筛选项都在这一个接口里。
  Future<NoticeFilters> noticeFilters() async {
    final response = await _sessions.get(
      portalSystem,
      _baseinfo.replace(queryParameters: {'_p': _source}),
    );
    return parseNoticeFilters(asJsonObject(response.data));
  }

  Future<NoticeDetail> noticeDetail(int id) async {
    final response = await _sessions.get(
      portalSystem,
      Uri.parse('$_host/mnews/_web/apps/notice/view/api/$id/detail.rst')
          .replace(queryParameters: {'_p': _source, 'domainId': '1'}),
    );
    final detail = parseNoticeDetail(asJsonObject(response.data));
    await markNoticeRead(detail.articleId);
    return detail;
  }

  /// 把一条通知标成已读。用的是 `articleId`，不是详情地址里的 `siteArticleId`。
  ///
  /// 照门户网页打开详情时的两步：POST `_visitcountdisplay` 只是给阅读数加一，
  /// **真正标已读的是随后那个 GET `_visitcount`**。2026-11-28 在浏览器里逐个请求
  /// 发过去对照：只发 POST，列表里的 `read` 一直是 0；发完 GET 才变成 1。
  ///
  /// **还必须带 `Referer`。**同一个 GET，不带它照样回 200，但不记已读；带上门户
  /// 首页作来源才记（同日在浏览器里分别用 `no-referrer` 与带来源各发一次对照）。
  /// 服务端回什么都看不出差别，只能照网页把来源带全。
  Future<void> markNoticeRead(int articleId) async {
    Uri visit(String path) => Uri.parse('$_host/mnews/$path').replace(
        queryParameters: {'siteId': '3', 'type': '3', 'articleId': '$articleId'});
    const fromPortal = {'Referer': '$_host/'};
    await _sessions.http.post(visit('_visitcountdisplay'), headers: fromPortal);
    await _sessions.http.ping(visit('_visitcount'), headers: fromPortal);
  }

  /// 当前身份的头像。下过一次就存在本机，之后只读本机；[refresh] 为真时重下。
  ///
  /// 门户页头用的就是这个地址，图是用户自己在门户里设的。
  Future<File> avatar(String code, {bool refresh = false}) async {
    final file = File('${_avatars.path}/$code');
    if (!refresh && await file.exists()) return file;
    await _avatars.create(recursive: true);
    // 先下到临时文件，下完再换上：半途失败不能留下一个之后会被当成头像的残片。
    final partial = File('${file.path}.part');
    await _sessions.http
        .download(Uri.parse('$_host/ywtbapi/public/v1/getHumPhoto'), partial.path);
    return partial.rename(file.path);
  }

  /// 删掉存下的头像。退出时用。
  Future<void> forgetAvatars() async {
    if (await _avatars.exists()) await _avatars.delete(recursive: true);
  }

  /// 办事大厅的全量清单，一次取完。
  ///
  /// 六百多条、四百多 KB，但只有这一个请求，之后搜索与排序都在本地做，不用每敲
  /// 一个字就打一次服务端。返回里包含当前用户办不了的条目（`allowed` 为假），
  /// 由界面决定要不要显示——在这里就滤掉的话，调用方看到的条数与服务端对不上，
  /// 排查时会很费解。
  Future<List<ServiceApp>> serviceApps() async {
    final response = await _sessions.get(
      portalSystem,
      Uri.parse('$_host/sopplus/mobile/loadAllServiceApps.rst')
          .replace(queryParameters: {'_p': _serviceSource}),
    );
    return parseServiceApps(asJsonObject(response.data));
  }

  /// 某一段日期区间里的日程，按天分组，含没有事的那些天。
  ///
  /// [from] 与 [to] 只取日期部分，两端都含。接口收的是 UTC 时刻，本地那一天的
  /// 零点到二十三点五十九分换算过去正好是它要的区间。
  ///
  /// **`categoryIds` 与 `_p` 这个模块都不看**：实测传单个分类、传错来源标识、
  /// 整个不传，返回的都是同一份全量。分类筛选因此只能在本地做。仍然照原样带上
  /// 它们——门户别的模块里传错这两个参数会静默返回空，而带对了不花什么代价。
  Future<List<ScheduleDay>> schedule({
    required DateTime from,
    required DateTime to,
  }) async {
    final response = await _sessions.get(portalSystem, _calendarUri(from, to));
    return parseSchedule(asJsonList(response.data));
  }

  Uri _calendarUri(DateTime from, DateTime to) {
    final begin = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59, 59);

    return Uri.parse('$_host/calendar/mgr/api/ruc/calendarList.rst')
        .replace(queryParameters: {
      '_p': _calendarSource,
      'queryType': '2',
      'categoryIds': '0,-2,-5',
      'fromDate': begin.toUtc().toIso8601String(),
      'endDate': end.toUtc().toIso8601String(),
      'type': '0',
    });
  }

  /// 一整个学期的校历备注，落盘存一份。
  ///
  /// 与 [schedule] 是同一个接口，区间拉到整学期。整学期一次取完是因为课表页要能
  /// 随便翻周，翻一周打一次服务端会让每一周都先空着再补上。实测本学期十九周共
  /// 五十 KB 上下，一次取完不算贵。
  ///
  /// **同一个区间里返回哪几类，服务端自己有一套说不清的取舍**：区间拉到半年时，
  /// 返回里只剩校历，课表那一类整个消失；按周取则两类都有。这里只读校历，而校历
  /// 在长短两种区间下都是齐的——分周取到的每一条都能在整学期那一份里找到。
  Future<CalendarNotes> calendarNotes({
    required DateTime from,
    required DateTime to,
  }) async {
    final response = await _sessions.get(portalSystem, _calendarUri(from, to));
    final body = asJsonList(response.data);
    await _cache.write(_calendarKey(from, to), body);
    return CalendarNotes.from(parseSchedule(body));
  }

  /// 上次取回来的那一段校历。没存过返回 null。
  Future<Cached<CalendarNotes>?> cachedCalendarNotes({
    required DateTime from,
    required DateTime to,
  }) async {
    final cached = await _cache.read(_calendarKey(from, to));
    return cached?.map(
        (body) => CalendarNotes.from(parseSchedule(asJsonList(body))));
  }

  /// 键里带着区间，因为存的就是这一段。学期换了区间跟着换，取到的是另一份，不会
  /// 把上学期的假期标到这学期的表上。
  static String _calendarKey(DateTime from, DateTime to) =>
      'calendar-${_day(from)}-${_day(to)}';

  static String _day(DateTime at) => '${at.year}'
      '${at.month.toString().padLeft(2, '0')}'
      '${at.day.toString().padLeft(2, '0')}';

  /// 把附件下载到本地，返回落盘后的文件。已经下过就直接返回，不重复下载。
  ///
  /// 不用服务端给的文件名做磁盘文件名：那串名字里有全角冒号一类的字符（实测
  /// 「附件1：2026年暑假值班表.docx」），而响应头里的那份还是乱码。磁盘上用
  /// 生成的名字，界面上显示服务端给的名字。
  ///
  /// [fresh] 为 true 表示这次是真的下载了，不是取的已有文件：只有这时才把它另存进
  /// 系统「下载」，免得每点一次就多一份。
  Future<({File file, bool fresh})> downloadAttachment(
    NoticeAttachment attachment, {
    required int noticeId,
    required int index,
  }) async {
    final name = '$noticeId-$index${attachment.extension}';
    final fresh = !await _downloads.has(name);
    final file = await _downloads.fetch(attachment.url, name: name);
    return (file: file, fresh: fresh);
  }
}
