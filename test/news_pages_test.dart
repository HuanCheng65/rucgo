import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/news.dart';
import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/news/news_repository.dart';
import 'package:rucgo/systems/news/site_catalog.dart';
import 'package:rucgo/systems/news/site_list.dart';
import 'package:rucgo/ui/news/news_feed_page.dart';
import 'package:rucgo/ui/news/news_sources_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fills.dart';

/// 信息流与订阅页用真实列表页样本走一遍：取得到、合得起来、画得出来。

class _Prefs implements SharedPreferencesWithCache {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> setStringList(String key, List<String> value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('资讯订阅不该用到 ${invocation.memberName}');
}

/// 官网栏目一律只有一页，就是样本那一页；[failing] 里的栏目取不到。
class _News implements NewsRepository {
  _News({this.failing = const {}});

  final Set<String> failing;

  @override
  Future<NewsPage> sitePage(SiteChannel channel, Uri url, int page) async {
    if (failing.contains(channel.id)) throw StateError('取不到 ${channel.id}');
    final body = File('test/fixtures/news/${channel.id}.html').readAsStringSync();
    final parsed = parseSiteList(body, channel, page: page, pageUrl: url);
    return NewsPage(items: parsed.items, hasMore: false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

String _site(String id, String unit, String name) => jsonEncode(
    {'kind': 'site', 'id': id, 'unit': unit, 'name': name});

Future<_Prefs> _show(WidgetTester tester, Widget page,
    {List<String> subscribed = const [], _News? news}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final prefs = _Prefs({newsSubscriptionsKey: subscribed});
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(prefs),
      newsRepositoryProvider.overrideWithValue(news ?? _News()),
      // 目录直接读文件：测试里读资源包要真的等 I/O，pumpAndSettle 等不到它。
      siteCatalogProvider.overrideWith((ref) async => SiteCatalog.fromJson(
          jsonDecode(File('assets/news/sites.json').readAsStringSync())
              as Map<String, dynamic>)),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      builder: fillsHost,
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await tester.pumpAndSettle();
  return prefs;
}

void main() {
  testWidgets('没有订阅时给出去选来源的入口', (tester) async {
    await _show(tester, const NewsFeedPage());
    expect(find.text('暂无订阅'), findsOneWidget);
    expect(find.text('选择来源'), findsOneWidget);
  });

  testWidgets('应用能往每条新闻里放东西、改标题、划掉', (tester) async {
    final subscribed = [_site('info.xygg', '信息学院', '学院公告'), _site('grs.tzkx', '研究生院', '通知快讯')];
    await installFills(tester);
    await _show(tester, const NewsFeedPage(), subscribed: subscribed);
    await expectFills(tester, 'news');
    await tester.pumpWidget(const SizedBox());

    await installFills(
      tester,
      source: "wrap('news.item@1', (n, Original) => h(Original, "
          "n.title.includes('博士') ? { title: '招生简章', struck: true } : { dimmed: true }));",
    );
    await _show(tester, const NewsFeedPage(), subscribed: subscribed);
    expect(find.text('招生简章'), findsWidgets);
    expect(find.textContaining('2027年电子信息博士'), findsNothing);
  });

  testWidgets('两个官网栏目合成一条按日分组的信息流', (tester) async {
    await _show(tester, const NewsFeedPage(), subscribed: [
      _site('info.xygg', '信息学院', '学院公告'),
      _site('grs.tzkx', '研究生院', '通知快讯'),
    ]);
    expect(find.text('中国人民大学信息学院2027年电子信息博士专业学位研究生招生简章'), findsOneWidget);
    // 研究生院 11 月 6 日那条排在信息学院 10 月 22 日那条前面。
    final grs = tester.getTopLeft(find.textContaining('求是学术－栋梁”项目结项')).dy;
    final info = tester.getTopLeft(find.textContaining('2027年电子信息博士')).dy;
    expect(info, lessThan(grs), reason: '11 月 17 日的在 11 月 6 日的上面');
    expect(find.text('信息学院 · 学院公告'), findsWidgets);

    // 只看研究生院：信息学院的条目不见了，附注里也不再写来源。
    final chip = find.widgetWithText(RucChip, '研究生院 · 通知快讯');
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.textContaining('2027年电子信息博士'), findsNothing);
    expect(find.textContaining('求是学术－栋梁”项目结项'), findsOneWidget);
  });

  testWidgets('取不到的来源写明是哪个，别的照常显示', (tester) async {
    await _show(tester, const NewsFeedPage(),
        subscribed: [
          _site('info.xygg', '信息学院', '学院公告'),
          _site('econ.tzgg', '经济学院', '通知公告'),
        ],
        news: _News(failing: {'econ.tzgg'}));
    expect(find.text('1 个来源加载失败'), findsOneWidget);
    expect(find.text('经济学院 · 通知公告'), findsWidgets, reason: '失败说明里写明是哪个');
    expect(find.textContaining('2027年电子信息博士'), findsOneWidget);
  });

  testWidgets('订阅页点「订阅」只有按钮变，那一行不动，并记到本机', (tester) async {
    final semantics = tester.ensureSemantics();
    final prefs = await _show(tester, const NewsSourcesPage());
    expect(find.text('已订阅'), findsNothing);
    // 搜索逐字生效：输入单位名就只剩它的栏目。
    await tester.enterText(find.byType(TextField), '心理');
    await tester.pumpAndSettle();
    final row = find.ancestor(of: find.text('心理学系'), matching: find.byType(RucListRow));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('订阅心理学系 · 通知公告'), findsOneWidget,
        reason: '读屏要读得出订的是哪一个');
    final before = tester.getTopLeft(row);
    await tester.tap(find.descendant(of: row, matching: find.text('订阅')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: row, matching: find.text('已订阅')), findsOneWidget);
    expect(find.text('已订阅'), findsOneWidget, reason: '没有多出一组「已订阅」');
    expect(tester.getTopLeft(row), before, reason: '按错了在同一个地方再按一次');
    final saved = prefs.values[newsSubscriptionsKey]! as List<String>;
    expect(saved.single, contains('psy.tzgg'));
    semantics.dispose();
  });

  testWidgets('订阅过的在打开时排在前面，搜索词变了重新排', (tester) async {
    await _show(tester, const NewsSourcesPage(), subscribed: [_site('psy.tzgg', '心理学系', '通知公告')]);
    expect(find.text('已订阅'), findsNWidgets(2), reason: '小标题与按钮各一个');
    final row = find.ancestor(of: find.text('心理学系'), matching: find.byType(RucListRow)).first;
    await tester.tap(find.descendant(of: row, matching: find.text('已订阅')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: row, matching: find.text('订阅')), findsOneWidget, reason: '退了也留在原处');
    await tester.enterText(find.byType(TextField), '心理');
    await tester.pumpAndSettle();
    expect(find.text('已订阅'), findsNothing, reason: '重新排过，已经没有订阅的了');
  });

  testWidgets('搜索来源：不分大小写，三类一起找，各成一组', (tester) async {
    await _show(tester, const NewsSourcesPage(), news: _Sources());
    await tester.enterText(find.byType(TextField), 'RUC');
    await tester.pumpAndSettle();
    expect(find.text('ruc 青年'), findsOneWidget);
    expect(find.text('Ruc 要闻'), findsOneWidget);
    expect(find.text('公众号'), findsOneWidget);
    expect(find.text('新闻栏目'), findsOneWidget);
    expect(find.text('别的号'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.text('ruc 青年'), findsNothing, reason: '不搜了回到选着的那一类');
  });
}

class _Sources extends _News {
  @override
  Future<List<NewsSource>> wechatAccounts() async => const [
        NewsSource(kind: NewsSourceKind.wechat, id: 'w1', unit: 'ruc 青年', name: 'ruc 青年'),
        NewsSource(kind: NewsSourceKind.wechat, id: 'w2', unit: '别的号', name: '别的号'),
      ];

  @override
  Future<List<NewsSource>> portalColumns() async =>
      const [NewsSource(kind: NewsSourceKind.column, id: 'c1', unit: 'Ruc 要闻', name: '头条')];
}
