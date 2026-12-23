import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/repair/repair_repository.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/ui/repair/repair_detail_page.dart';
import 'package:rucgo/ui/repair/repair_form_page.dart';
import 'package:rucgo/ui/repair/repair_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fills.dart';

/// 报修几页用脱敏样本走一遍：报修页、表单的校验与提交、草稿、详情。不连学校。

String _read(String name) => File('test/fixtures/repair/$name').readAsStringSync();
Object? _data(String name) => unwrapEasyform(asJsonObject(_read(name)));

class _Repo implements RepairRepository {
  _Repo({this.rows = const []});

  final List<RepairTicket> rows;
  final submitted = <Map<String, Object>>[];
  Object? submitError;

  /// 头几次取表定义失败（没网）。
  int formFailures = 0;

  @override
  Future<RepairForm> form(RepairKind kind) async {
    if (formFailures > 0) {
      formFailures--;
      throw const SocketException('没网');
    }
    return RepairForm.fromPage(_read('page_${kind.formId}.html'));
  }

  @override
  Future<RepairIdentity> identity() async => RepairIdentity.fromJson(asJsonObject(_data('user_info.json')));

  @override
  Future<RepairRoute> route(RepairKind kind) async =>
      RepairRoute.parse(asJsonObject(_data('context_281.json')), _data('participants_281.json')! as List);

  @override
  Future<List<RepairTicket>> tickets() async => rows;

  @override
  Future<RepairDetail> detail(RepairTicket ticket, RepairForm form) async {
    final (record, history) = switch (ticket.state) {
      RepairState.processing => ('record_open_281.json', 'history_open_281.json'),
      _ => ('record_done_250.json', 'history_done_250.json'),
    };
    return RepairDetail.parse(
      ticket: ticket,
      form: form,
      record: asJsonObject(_data(record)),
      history: _data(history)! as List,
    );
  }

  @override
  Future<String> upload(String path, String name) async => 'stored-$name';

  @override
  Future<void> submit(RepairKind kind, Map<String, Object> body) async {
    if (submitError case final e?) throw e;
    submitted.add(body);
  }

  @override
  Future<File> photo(String stored) async => throw const FileSystemException('样本里没有照片');
}

class _Prefs implements SharedPreferencesWithCache {
  final values = <String, String>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  /// 提交过报修的标记。
  final flags = <String, bool>{};

  @override
  bool? getBool(String key) => flags[key];

  @override
  Future<void> setBool(String key, bool value) async => flags[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('报修页不该用到 ${invocation.memberName}');
}

RepairTicket _ticket(String file) => parseTickets(_data(file)).single;

Future<void> _show(WidgetTester tester, Widget page, _Repo repo, {_Prefs? prefs, bool settle = true}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      repairRepositoryProvider.overrideWithValue(repo),
      preferencesProvider.overrideWithValue(prefs ?? _Prefs()),
      dormPowerProvider.overrideWith((ref) async => const DormPower(
            MyDorm(
              building: DormBuilding(name: '知行1号楼', group: '1'),
              floor: '5',
              room: DormRoom(id: '知行1号楼-532'),
            ),
            null,
          )),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await _settle(tester);
  }
}

/// 有个处理中的小圆点在转：等几帧就好，不能 pumpAndSettle。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('报修页：没办完的在顶上，我的报修里有草稿与各单', (tester) async {
    final open = _ticket('my_apply_processing.json');
    final done = _ticket('my_apply_approved.json');
    final prefs = _Prefs()
      ..values[RepairKeys.drafts] = '{"280":{"text":{"field_bvo2":"流量消耗异常"},"photos":{}}}';
    await _show(tester, const RepairPage(), _Repo(rows: [open, done]), prefs: prefs, settle: false);

    expect(find.text('报修'), findsWidgets);
    // 顶上的卡片与列表里都用「类型 · 地点」称呼这一单。
    expect(find.text('无线网络 · 知行1号楼 532'), findsNWidgets(2));
    expect(find.text('处理中'), findsWidgets);
    expect(find.text('8068 1606'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('门禁通行'), 200, scrollable: find.byType(Scrollable).first);
    await _settle(tester);
    expect(find.text('已办结'), findsOneWidget);
    expect(find.text('草稿'), findsOneWidget);
    expect(find.text('流量消耗异常'), findsOneWidget);
  });

  testWidgets('表单：没填完按提交，标出还差哪几项；填完确认后提交', (tester) async {
    final repo = _Repo(rows: []);
    await _show(tester, const RepairFormPage(kind: RepairKind.network), repo);

    // 学校的栏目与提示照样显示，学工号、姓名不显示。
    expect(find.text('故障类型'), findsOneWidget);
    expect(find.text('请注明楼名、楼层及房间号，如明德商学楼-2层-201。'), findsOneWidget);
    expect(find.text('学工号'), findsNothing);
    // 报修还没用真实账号提交过：提交键上方写明测试中。
    expect(find.text('测试中，提交前请核对'), findsOneWidget);
    // 地点建议：电费里绑的宿舍。
    expect(find.text('知行1号楼 532'), findsOneWidget);

    await tester.tap(find.text('提交报修'));
    await tester.pumpAndSettle();
    expect(find.text('还差 故障类型、故障地点、故障描述'), findsOneWidget);

    await tester.tap(find.text('无线网络'));
    await tester.pumpAndSettle();
    // 选了无线网络才给对应的常用说法。
    expect(find.text('连上但上不了网'), findsOneWidget);
    expect(find.text('还差 故障地点、故障描述'), findsOneWidget);
    await tester.tap(find.text('知行1号楼 532'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('连上但上不了网'));
    await tester.tap(find.text('连上但上不了网'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('提交报修'));
    await tester.pumpAndSettle();
    expect(find.text('提交后由信息技术中心受理，不能撤回。处理进度会在「我的报修」里更新。'), findsOneWidget);
    await tester.tap(find.text('提交报修').last);
    await tester.pumpAndSettle();

    final body = repo.submitted.single;
    expect(body['bizData'], {
      'idCode': '2099000001',
      'fullName': '测试同学',
      'mobilePhone': '13800138000',
      'field_u9pw': '无线网络',
      'field_q189': '知行1号楼 532',
      'field_xgtd': '连上但上不了网',
    });
  });

  testWidgets('学校拒绝时给出原话', (tester) async {
    final repo = _Repo()..submitError = const RepairRejected('当前不在办理时间内');
    final prefs = _Prefs()
      ..values[RepairKeys.drafts] =
          '{"281":{"text":{"field_u9pw":"有线网络","field_q189":"明德主楼","field_xgtd":"断线"},"photos":{}}}';
    await _show(tester, const RepairFormPage(kind: RepairKind.network), repo, prefs: prefs);
    await tester.tap(find.text('提交报修'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交报修').last);
    await tester.pumpAndSettle();
    expect(find.text('未能提交报修'), findsOneWidget);
    expect(find.text('当前不在办理时间内'), findsOneWidget);
  });

  testWidgets('中途返回存为草稿，什么都没填就不存', (tester) async {
    final prefs = _Prefs();
    await _show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const RepairFormPage(kind: RepairKind.billing)),
          ),
          child: const Text('进去'),
        ),
      ),
      _Repo(),
      prefs: prefs,
    );
    await tester.tap(find.text('进去'));
    await tester.pumpAndSettle();
    // 计费表的邮箱也预填了。
    expect(find.text('test@ruc.edu.cn'), findsOneWidget);
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await tester.pumpAndSettle();
    expect(prefs.values[RepairKeys.drafts], '{}');

    await tester.tap(find.text('进去'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('流量计费异常'));
    await tester.pumpAndSettle();
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await tester.pump();
    expect(find.text('已存为草稿'), findsOneWidget);
    expect(prefs.values[RepairKeys.drafts], contains('流量计费异常'));
    // 联系方式不进草稿：换了身份不会带着上一个人的。
    expect(prefs.values[RepairKeys.drafts], isNot(contains('test@ruc.edu.cn')));
  });

  testWidgets('表定义取失败，点重试会重新去取', (tester) async {
    final repo = _Repo()..formFailures = 1;
    await _show(tester, const RepairFormPage(kind: RepairKind.network), repo);
    expect(find.text('故障类型'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('故障类型'), findsOneWidget);
  });

  testWidgets('详情：已办结的一单写学校的回复与受理人', (tester) async {
    await _show(tester, RepairDetailPage(ticket: _ticket('my_apply_approved.json')), _Repo());
    expect(find.text('已办结'), findsWidgets);
    expect(find.text('已处理：门禁读卡器已更换。'), findsOneWidget);
    expect(find.text('信息技术中心 · 受理人2'), findsOneWidget);
    expect(find.text('门禁通行'), findsOneWidget);
    expect(find.text('2026-11-18 07:50'), findsOneWidget);
  });

  testWidgets('详情：处理中的一单写由谁处理、何时处理', (tester) async {
    await _show(tester, RepairDetailPage(ticket: _ticket('my_apply_processing.json')), _Repo());
    expect(find.text('处理中'), findsWidgets);
    expect(find.text('信息技术中心处理中'), findsOneWidget);
    expect(find.text('工作日 9:00–17:00 处理，办结后会在这里给出回复，并发通知'), findsOneWidget);
    expect(find.text('无线网络'), findsOneWidget);
  });

  testWidgets('应用能往每一单报修里放东西：没办完的卡片、我的报修', (tester) async {
    await installFills(tester);
    await _show(
      tester,
      const RepairPage(),
      _Repo(rows: [_ticket('my_apply_processing.json'), _ticket('my_apply_approved.json')]),
      settle: false,
    );
    await expectFills(tester, 'repair');
  });
}
