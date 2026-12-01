import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/ui/finance/finance_pages.dart';

Map<String, dynamic> _fixture() =>
    asJsonObject(File('test/fixtures/finance.json').readAsStringSync());

Map<String, dynamic> _copy(Object? json) =>
    asJsonObject(jsonDecode(jsonEncode(json)));

void main() {
  group('缴费表', () {
    test('去掉合计行与项目编号，金额换成分', () {
      final fees = parseFees(_copy(_fixture()['fees']));

      expect(fees.map((f) => (f.year, f.item, f.due, f.paid, f.owed)), [
        (2028, '学费', 800000, 0, 800000),
        (2027, '学费', 800000, 0, 800000),
        (2026, '学费', 800000, 800000, 0),
        (2026, '住宿费', 120000, 120000, 0),
      ]);
    });

    test('当前待缴：收费年度从当年 8 月 1 日起才算该交', () {
      final fees = parseFees(_copy(_fixture()['fees']));

      expect(owedBy(fees, DateTime(2027, 7, 31, 23, 59)), 0);
      expect(owedBy(fees, DateTime(2027, 8, 1)), 800000);
      expect(owedBy(fees, DateTime(2028, 9, 1)), 1600000);
    });

    test('条数与 total 对不上就抛：只取到了一页', () {
      final body = _copy(_fixture()['fees'])..['total'] = 12;
      expect(() => parseFees(body), throwsFormatException);
    });
  });

  group('发放表', () {
    test('按申报月份分组，近的在前，组内按录入日期', () {
      final months = parsePayouts(_copy(_fixture()['payouts']));

      expect(months.map((m) => (m.year, m.month, m.gross, m.tax, m.net)), [
        (2026, 11, 1180000, 16000, 1164000),
        (2026, 10, 200000, 8000, 192000),
      ]);
      expect(months.first.payouts.map((p) => p.summary), [
        '硕士生国家助学金',
        '2026-2027学年学业奖学金发放',
        '王老师2026年11月发放劳务费',
      ]);
    });

    test('列表里的名字：经费项目去掉归类与编号', () {
      Payout named(String project, String category) => Payout(
            year: 2026, month: 11, category: category, project: project,
            summary: '', gross: 0, tax: 0, deduction: 0, net: 0,
            recordedOn: DateTime(2026, 11, 1));

      expect(named('(奖助金)学业奖学金（5811）(6707)', '奖学金等奖励').name, '学业奖学金');
      expect(named('（劳务费）计算机“101计划”', '劳务费').name, '计算机“101计划”');
      expect(named('(劳务费）交叉学科建设', '劳务费').name, '交叉学科建设');
      expect(named('劳务费基于向量检索的系统', '劳务费').name, '基于向量检索的系统');
      expect(named('', '助学金').name, '助学金');
    });

    test('发放项目去掉括号里的填报要求', () {
      final months = parsePayouts(_copy(_fixture()['payouts']));
      expect(months.first.payouts.map((p) => p.category).toSet(),
          {'助学金', '奖学金等奖励', '劳务费'});
    });

    test('逐笔加起来与合计行对不上就抛', () {
      final body = _copy(_fixture()['payouts']);
      final rows = body['xsbzjlcmx'] as List;
      // 11月合计的实发改掉一分钱。
      (rows[3] as Map)['SFJE'] = 11639.99;
      expect(() => parsePayouts(body), throwsFormatException);
    });

    test('一笔的应发减税额与扣款不等于实发就抛', () {
      final body = _copy(_fixture()['payouts']);
      ((body['xsbzjlcmx'] as List)[0] as Map)['FFJE'] = 150;
      expect(() => parsePayouts(body), throwsFormatException);
    });

    test('认不出的合计行就抛', () {
      final body = _copy(_fixture()['payouts']);
      ((body['xsbzjlcmx'] as List)[3] as Map)['YUE'] = '全年合计';
      expect(() => parsePayouts(body), throwsFormatException);
    });
  });

  test('落盘的那份没有学号、银行卡号、录入人、流水号与凭证号，照样能解析', () {
    final kept = keepDisplayedFields(_copy(_fixture()['payouts']), 'xsbzjlcmx');
    final text = jsonEncode(kept);

    for (final key in ['XH', 'YHZH', 'LRR"', 'LSH', 'PZNM']) {
      expect(text, isNot(contains('"$key')), reason: key);
    }
    expect(text, isNot(contains('6200000000000000000')));
    expect(parsePayouts(kept), hasLength(2));
  });

  test('门户菜单里按 lb=xsindex 认链接，不认文字', () {
    final link = studentQueryLink('${(_fixture()['menu'] as Map)['Menu']}',
        Uri.parse('http://10.21.2.36/FINPortal/getMenu.action'));

    expect(link.host, '10.21.2.35');
    expect(link.path, '/wcsys6.0/saveUserInfo.action');
    expect(link.queryParameters['lb'], 'xsindex');
    expect(link.queryParameters['stamp'], '2026-11-29T18:39:34');
  });

  group('仓库', () {
    const ticketed =
        'http://10.21.2.36/FINPortal/casRdLogin?ticket=ST-1-casruceducn';
    const home = 'http://10.21.2.36/FINPortal/newindex.action';
    const menu = 'http://10.21.2.36/FINPortal/getMenu.action';
    const query = 'http://10.21.2.35/wcsys6.0/xsindex.action';
    const fees = 'http://10.21.2.35/wcsys6.0/getSfxx.action';
    const payouts = 'http://10.21.2.35/wcsys6.0/getXsbzjlcmx.action';
    final f = _fixture();
    final link = studentQueryLink(
            '${(f['menu'] as Map)['Menu']}', Uri.parse(menu))
        .toString();

    Map<String, List<_Reply>> chain() => {
          '$financeEntry': [_redirect(ticketed)],
          ticketed: [_redirect(home)],
          // 首页的原始 HTML 里没有菜单，菜单是脚本另要的。
          home: [_html('<html lang="en" class="no-js"><div id="nav"></div>')],
          menu: [_json(jsonEncode(f['menu']))],
          link: [_redirect(query)],
          query: [_html('<title>网上查询系统V6.0</title>')],
          fees: [_json(jsonEncode(f['fees']))],
          payouts: [_json(jsonEncode(f['payouts']))],
        };

    test('走 CAS 进门户，向门户要菜单，跟着菜单里的链接进查询系统，再取两张表并落盘', () async {
      final adapter = _ScriptedAdapter(chain());
      final dir = await Directory.systemTemp.createTemp('finance');
      addTearDown(() => dir.delete(recursive: true));
      final repo = _repo(adapter, JsonCache(dir));

      final record = await repo.fetch();

      expect(record.fees, hasLength(4));
      expect(record.payouts, hasLength(2));
      expect(adapter.requested,
          ['$financeEntry', ticketed, home, menu, link, query, fees, payouts]);

      final cached = await repo.cached();
      expect(cached!.payouts.first.net, 1164000);
      final onDisk = await dir.list().map((e) => File(e.path).readAsStringSync()).join();
      expect(onDisk, isNot(contains('6200000000000000000')));
    });

    test('查询系统会话过期时重新向门户领一条链接，不让人登录', () async {
      final script = chain();
      script[fees] = [_html('${f['expired']}'), _json(jsonEncode(f['fees']))];
      final adapter = _ScriptedAdapter(script);
      final dir = await Directory.systemTemp.createTemp('finance');
      addTearDown(() => dir.delete(recursive: true));

      await _repo(adapter, JsonCache(dir)).fetch();

      expect(adapter.requested.where((u) => u == link), hasLength(2));
      expect(adapter.requested.where((u) => u == fees), hasLength(2));
    });

    test('CAS 没登录时报会话失效', () async {
      final adapter = _ScriptedAdapter({
        '$financeEntry': [_html('<form id="fm1">')],
      });
      final dir = await Directory.systemTemp.createTemp('finance');
      addTearDown(() => dir.delete(recursive: true));

      await expectLater(
        _repo(adapter, JsonCache(dir), store: _HarvestingStore()).fetch(),
        throwsA(isA<SessionExpired>()
            .having((e) => e.system, 'system', financeSystem)),
      );
    });

    test('不在校园网时不碰 CAS', () async {
      final adapter = _ScriptedAdapter({});
      final dir = await Directory.systemTemp.createTemp('finance');
      addTearDown(() => dir.delete(recursive: true));
      final repo = FinanceRepository(
        SessionManager(store: _Store(), http: _http(adapter)),
        JsonCache(dir),
        reachable: () async =>
            throw const CampusNetworkOnly(SocketException('timed out')),
      );

      await expectLater(repo.fetch(), throwsA(isA<CampusNetworkOnly>()));
      expect(adapter.requested, isEmpty);
    });
  });

  group('页面', () {
    testWidgets('收入页：主角是最近一个月的实发，点柱子切月', (tester) async {
      final fake = _FakeRepo(fresh: _record(DateTime.now()));
      await _show(tester, fake, const IncomePage());

      expect(find.text('2026年11月实发'), findsOneWidget);
      expect(find.text('¥11640.00'), findsOneWidget);
      expect(find.text('学业奖学金'), findsOneWidget);
      expect(find.text('奖学金等奖励 · 11月18日'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel(RegExp('2026年10月实发')));
      await tester.pumpAndSettle();
      expect(find.text('¥1920.00'), findsOneWidget);
      expect(find.text('示例科研项目'), findsOneWidget);
    });

    testWidgets('一年十二根柱子在窄屏上：标签一行写得下，柱子底边对齐', (tester) async {
      // 2026-12-01 内测截图：「11月」「12月」被折成竖排逐字换行，柱子跟着高低错开。
      final months = [
        for (var i = 0; i < 12; i++)
          if (DateTime(2025, 12 + i) case final d)
            PayoutMonth(d.year, d.month, [
              Payout(
                year: d.year,
                month: d.month,
                category: '助学金',
                project: '本科生副食补贴',
                summary: '',
                gross: 6000 * (1 + i % 3),
                tax: 0,
                deduction: 0,
                net: 6000 * (1 + i % 3),
                recordedOn: DateTime(d.year, d.month, 3),
              ),
            ]),
      ].reversed.toList();
      final fake = _FakeRepo(
          fresh: FinanceRecord(fees: const [], payouts: months, fetchedAt: DateTime.now()));
      await _show(tester, fake, const IncomePage(), width: 360);

      final oneLine = tester.getSize(find.text('2')).height;
      for (final m in months) {
        expect(tester.getSize(find.text('${m.month}')).height, oneLine,
            reason: '「${m.month}」折行了');
      }
      final bottoms = {
        for (final e in find.byType(AnimatedContainer).evaluate())
          tester.getRect(find.byWidget(e.widget)).bottom,
      };
      expect(bottoms, hasLength(1), reason: '柱子底边没对齐');
      expect(find.text('12月'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点一笔看详情：实发为主，再列应发、税额与出处', (tester) async {
      final fake = _FakeRepo(fresh: _record(DateTime.now()));
      await _show(tester, fake, const IncomePage());

      await tester.tap(find.text('示例课程助教'));
      await tester.pumpAndSettle();

      expect(find.text('¥1040.00'), findsOneWidget);
      expect(find.text('¥1200.00'), findsOneWidget);
      expect(find.text('−¥160.00'), findsOneWidget);
      expect(find.text('（劳务费）示例课程助教'), findsOneWidget);
      expect(find.text('王老师2026年11月发放劳务费'), findsOneWidget);
      expect(find.text('2026年11月20日'), findsOneWidget);
    });

    testWidgets('缴费页：主数字只算已开始缴纳的，学校账面欠费放在下面', (tester) async {
      final fake = _FakeRepo(fresh: _record(DateTime.now()));
      await _show(tester, fake, const FeesPage());

      // 样本里 2026 年度已交清，2027、2028 年度要到当年 8 月才缴纳。
      expect(find.text('当前待缴'), findsOneWidget);
      expect(find.text('¥0.00'), findsOneWidget);
      expect(find.text('学校账面欠费 ¥16000.00，含尚未开始缴纳的学年'), findsOneWidget);
      expect(find.text('2028年度'), findsOneWidget);
      expect(find.text('2027年8月起缴纳'), findsOneWidget);
      expect(find.text('已缴清'), findsNWidgets(2));
      expect(find.textContaining('8 月起缴纳'), findsOneWidget);
    });

    testWidgets('不在校园网、也没有存过：整页说仅限校园网', (tester) async {
      final fake = _FakeRepo(
          failure: const CampusNetworkOnly(SocketException('timed out')));
      await _show(tester, fake, const IncomePage());

      expect(find.text('仅限校园网访问'), findsOneWidget);
      expect(find.text('连接校园网后重试'), findsOneWidget);
    });

    testWidgets('不在校园网、有上次的：照常画出来，标题下说明是什么时候的', (tester) async {
      final fake = _FakeRepo(
        stored: _record(DateTime(2026, 11, 28, 9, 5)),
        failure: const CampusNetworkOnly(SocketException('timed out')),
      );
      await _show(tester, fake, const IncomePage());

      expect(find.text('¥11640.00'), findsOneWidget);
      expect(find.textContaining('仅限校园网访问 · '), findsOneWidget);
    });
  });
}

FinanceRecord _record(DateTime at) => FinanceRecord(
      fees: parseFees(_copy(_fixture()['fees'])),
      payouts: parsePayouts(_copy(_fixture()['payouts'])),
      fetchedAt: at,
    );

class _FakeRepo implements FinanceRepository {
  _FakeRepo({this.fresh, this.stored, this.failure})
      : assert(fresh != null || failure != null);

  final FinanceRecord? fresh;
  final FinanceRecord? stored;
  final Object? failure;

  @override
  Future<FinanceRecord> fetch() async {
    if (failure case final Object error) throw error;
    return fresh!;
  }

  @override
  Future<FinanceRecord?> cached() async => stored;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('替身里没有 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester, FinanceRepository repo, Widget page,
    {double width = 390}) async {
  tester.view.physicalSize = Size(width * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [financeRepositoryProvider.overrideWithValue(repo)],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await tester.pumpAndSettle();
}

FinanceRepository _repo(_ScriptedAdapter adapter, JsonCache cache,
        {SessionStore? store}) =>
    FinanceRepository(
      SessionManager(store: store ?? _Store(), http: _http(adapter)),
      cache,
      reachable: () async {},
    );

RucHttp _http(_ScriptedAdapter adapter) =>
    RucHttp(jar: CookieJar(), userAgent: 'test', adapter: adapter);

class _Store implements SessionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

/// 会话失效时会先从 WebView 重采一次 Cookie；测试里没有 WebView，什么也采不到。
class _HarvestingStore implements SessionStore {
  @override
  Future<int> harvest(List<Uri> origins) async => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

/// 响应每次现造：[ResponseBody] 是一条只能消费一次的流。
typedef _Reply = ResponseBody Function();

_Reply _redirect(String location) => () => ResponseBody.fromString('', 302,
        headers: {
          'location': [location]
        });

_Reply _html(String body) => () => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: ['text/html;charset=UTF-8']
    });

_Reply _json(String body) => () => ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: ['text/html;charset=UTF-8']
    });

/// 按地址回放预设响应。同一地址排多条时依次取用，排到最后一条后固定重复它。
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.script);

  final Map<String, List<_Reply>> script;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri.toString();
    requested.add(url);
    final queue = script[url];
    if (queue == null || queue.isEmpty) {
      throw StateError('测试脚本未准备该地址的响应：$url');
    }
    return (queue.length == 1 ? queue.first : queue.removeAt(0))();
  }

  @override
  void close({bool force = false}) {}
}
