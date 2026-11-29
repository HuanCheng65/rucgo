import 'dart:async';
import 'dart:io';

import 'package:html/parser.dart' as html;

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../cache.dart';
import '../json.dart';
import 'finance.dart';

/// 财务系统在校园网之外连不上。
///
/// 与「没网」分开：手机有网、只是不在校园网里，说「无法连接，请检查网络」会让人
/// 去查信号。
class CampusNetworkOnly implements Exception {
  const CampusNetworkOnly(this.cause);

  /// 连接失败的原文，留给「复制错误信息」。
  final Object cause;

  @override
  String toString() => 'CampusNetworkOnly($cause)';
}

/// 缴费与发放，以及它们是什么时候取回来的。
class FinanceRecord {
  const FinanceRecord({
    required this.fees,
    required this.payouts,
    required this.fetchedAt,
  });

  final List<FeeItem> fees;
  final List<PayoutMonth> payouts;
  final DateTime fetchedAt;
}

/// 财务网上综合平台里「学生缴费及发放查询」的数据。
///
/// 进入要三步，全照网页：
///
/// 1. 走 CAS 进门户首页 [financeEntry]。
/// 2. 门户菜单里「学生缴费及发放查询」那条链接带着门户现算的签名与时间
///    （`saveUserInfo.action?userid&cypt&stamp&LoginUrl&lb=xsindex`），跟过去，查询系统
///    302 到 `xsindex.action` 并签发自己的会话。**签名不自己算，也不存**：算法不知道，
///    链接里又带着时间，每次都向门户现要一条。
/// 3. 向查询系统的接口 POST 表单取数。
///
/// 回包落盘，校外打开时先显示上次的。缴费与发放都变得慢，而且在校外最想看的就是
/// 「上次那笔到了没有」。
class FinanceRepository {
  FinanceRepository(this._sessions, this._cache,
      {Future<void> Function()? reachable})
      : _reachable = reachable ?? _connectPortal;

  final SessionManager _sessions;
  final JsonCache _cache;

  /// 确认在校园网里，不在就抛 [CampusNetworkOnly]。测试换掉它，不去连真的地址。
  final Future<void> Function() _reachable;

  static final _query = Uri.parse('http://10.21.2.35/wcsys6.0/');
  static final _menu = Uri.parse('http://10.21.2.36/FINPortal/getMenu.action');

  /// 探测校园网用的门户地址。
  static const _portalHost = '10.21.2.36';

  /// 校外连 10.x 的地址，有的网络立刻拒绝，有的一直没有回应。等到网络层的连接
  /// 超时（15 秒）才说「仅限校园网」太久；校园网里这一握手是毫秒级的。
  static const _reachTimeout = Duration(seconds: 3);

  /// 一次取全表。网页的表格按 10 行分页；这里不分页，条数由 `total` 核对。
  static const _pageSize = '1000';

  /// 已建好的查询系统会话。并发的几个请求共用一次进入。
  Future<void>? _entered;

  Future<FinanceRecord> fetch() async {
    // 先确认在校园网里，再走 CAS：校外 CAS 可能要二次验证，为一个本来就连不上的
    // 系统把人请去验证不应该。
    await _reachable();

    final feesBody = await _post('getSfxx.action', {});
    final payoutsBody = await _post('getXsbzjlcmx.action', {
      // 网页给的区间是 1900 年到今年之后第四年，等于不限。
      'condition': '{"year_s":"1900","year_e":"${DateTime.now().year + 4}"}',
    });

    // 先解析再落盘：解析不了的回包不能存下来顶替上一份能用的。
    final record = FinanceRecord(
      fees: parseFees(feesBody),
      payouts: parsePayouts(payoutsBody),
      fetchedAt: DateTime.now(),
    );
    await _cache.write('fees', keepDisplayedFields(feesBody, 'sfxx'),
        at: record.fetchedAt);
    await _cache.write('payouts', keepDisplayedFields(payoutsBody, 'xsbzjlcmx'),
        at: record.fetchedAt);
    return record;
  }

  /// 上次取回来的那份；没取过返回 null。
  Future<FinanceRecord?> cached() async {
    final fees = await _cache.read('fees');
    final payouts = await _cache.read('payouts');
    if (fees == null || payouts == null) return null;
    return FinanceRecord(
      fees: parseFees(asJsonObject(fees.value)),
      payouts: parsePayouts(asJsonObject(payouts.value)),
      // 两份是同一次写下的；取早的那个，宁可说旧不说新。
      fetchedAt: fees.fetchedAt.isBefore(payouts.fetchedAt)
          ? fees.fetchedAt
          : payouts.fetchedAt,
    );
  }

  /// 换身份、退出时用：丢掉查询系统的会话与存下的数据。
  Future<void> forget() async {
    _entered = null;
    await _cache.clear();
  }

  static Future<void> _connectPortal() async {
    try {
      final socket =
          await Socket.connect(_portalHost, 80, timeout: _reachTimeout);
      socket.destroy();
    } on SocketException catch (e) {
      throw CampusNetworkOnly(e);
    }
  }

  Future<Map<String, dynamic>> _post(
      String path, Map<String, String> fields) async {
    final url = _query.resolve(path);
    final form = {
      'pagenum': '0',
      'pagesize': _pageSize,
      'recordstartindex': '0',
      'recordendindex': _pageSize,
      ...fields,
    };

    await _ensureEntered();
    var response = await _sessions.postForm(financeSystem, url, form);
    if (_expired(response.data)) {
      // 查询系统的会话过期了，门户的还在：重新领一条链接进去，再发一次。
      _entered = null;
      await _ensureEntered();
      response = await _sessions.postForm(financeSystem, url, form);
      if (_expired(response.data)) {
        throw StateError('刚从门户进入查询系统，$path 仍说会话已过期');
      }
    }
    return asJsonObject(response.data);
  }

  /// 查询系统会话过期时的回答：HTTP 200，一段弹窗脚本（2026-11-29 不带 Cookie 实测）。
  static bool _expired(Object? body) =>
      body is String && body.contains('会话已过期');

  /// 进入失败时不留着那次失败：下一次请求要重新进，而不是一直拿到同一个错误。
  Future<void> _ensureEntered() =>
      _entered ??= _enter().catchError((Object e, StackTrace stack) {
        _entered = null;
        Error.throwWithStackTrace(e, stack);
      });

  Future<void> _enter() async {
    // 走一遍 CAS，门户的会话就建好了；首页本身用不上，链接不在里面。
    await _sessions.get(financeSystem, financeEntry);

    // 首页的导航菜单是页面脚本向 `getMenu.action` 要来再填进去的，原始 HTML 里没有
    // 链接（2026-11-29 模拟器上踩到：首页取到了，链接一条也没有）。照网页的请求要
    // 一份：POST、空表单，回 `{msg, Menu: "<li>…"}`。
    final menu = asJsonObject(
        (await _sessions.postForm(financeSystem, _menu, const {})).data);
    final html = menu['Menu'];
    if (html is! String) {
      throw FormatException('门户菜单的回包里没有 Menu：${describeJsonShape(menu)}');
    }
    final link = studentQueryLink(html, _menu);

    final landed = await _sessions.get(financeSystem, link);
    if (_expired(landed.data)) {
      throw StateError('跟着门户的链接进入查询系统，落地页仍说会话已过期');
    }
  }
}

/// 门户菜单里「学生缴费及发放查询」那条链接。
///
/// 认 `lb=xsindex` 而不认链接文字：文字是给人看的，学校改个说法不该让这里失效。
Uri studentQueryLink(String page, Uri base) {
  final links = [
    for (final anchor in html.parse(page).querySelectorAll('a[href]'))
      base.resolve(anchor.attributes['href']!),
  ].where((link) =>
      link.path.endsWith('/saveUserInfo.action') &&
      link.queryParameters['lb'] == 'xsindex');
  if (links.isEmpty) {
    throw StateError('门户菜单里没有学生缴费及发放查询的链接（lb=xsindex）');
  }
  return links.first;
}
