import 'dart:io';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../downloads.dart';
import '../json.dart';
import 'notice.dart';
import 'schedule.dart';
import 'service_app.dart';

/// 门户（my.ruc.edu.cn）的数据接口。
///
/// 仓库只管「这个系统能取到什么」。凭据怎么来、模块要不要先初始化，全在
/// [SessionManager] 里解决，这一层看不见。
class PortalRepository {
  PortalRepository(this._sessions, this._downloads);

  final SessionManager _sessions;
  final Downloads _downloads;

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

    // 标记已读。
    //
    // 顺序不能换，也不能省掉上面那步：实测单独发这个 POST，`read` 纹丝不动；
    // 先取一次详情再发，才变成已读。服务端应当是按会话记住「这篇打开过」，这个
    // POST 只负责落库。这也是门户网页自己的顺序。
    //
    // 它用的是 `articleId`，不是详情地址里的 `siteArticleId`。
    await _sessions.http.post(
      Uri.parse('$_host/mnews/_visitcountdisplay').replace(queryParameters: {
        'siteId': '3',
        'type': '3',
        'articleId': '${detail.articleId}',
      }),
    );

    return detail;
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
    final begin = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59, 59);

    final response = await _sessions.get(
      portalSystem,
      Uri.parse('$_host/calendar/mgr/api/ruc/calendarList.rst')
          .replace(queryParameters: {
        '_p': _calendarSource,
        'queryType': '2',
        'categoryIds': '0,-2,-5',
        'fromDate': begin.toUtc().toIso8601String(),
        'endDate': end.toUtc().toIso8601String(),
        'type': '0',
      }),
    );
    return parseSchedule(asJsonList(response.data));
  }

  /// 把附件下载到本地，返回落盘后的文件。已经下过就直接返回，不重复下载。
  ///
  /// 不用服务端给的文件名做磁盘文件名：那串名字里有全角冒号一类的字符（实测
  /// 「附件1：2026年暑假值班表.docx」），而响应头里的那份还是乱码。磁盘上用
  /// 生成的名字，界面上显示服务端给的名字。
  Future<File> downloadAttachment(
    NoticeAttachment attachment, {
    required int noticeId,
    required int index,
  }) async {
    return _downloads.fetch(attachment.url,
        name: '$noticeId-$index${attachment.extension}');
  }
}
