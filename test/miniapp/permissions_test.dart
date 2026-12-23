/// 用户的选择怎么存、什么时候问、没允许时怎样。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/permissions.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/builder/tools.dart';
import 'package:rucgo/miniapp/permissions.dart';

const _app = MiniAppManifest(
  id: 'parcels',
  name: '取快递',
  icon: Icons.abc,
  scopes: {'can:sms', 'can:notify', 'can:payments', 'api:2'},
  api: 2,
  purposes: {
    AppPermission.sms: (use: '整理取件码', background: '有新快递时提醒'),
    AppPermission.notify: (use: '截止提醒', background: null),
    AppPermission.payments: (use: '统计餐费', background: null),
  },
);
const _old = MiniAppManifest(id: 'old', name: '旧的', icon: Icons.abc, scopes: {'sms:read', 'notify', 'card:read'});
const _sms = PermissionNeed(AppPermission.sms, range: {'取件'});
const _notify = PermissionNeed(AppPermission.notify);

void main() {
  late Directory dir;
  final asked = <PermissionQuestion>[];
  var answers = <PermissionAnswer?>[];
  var inUse = true, tapped = false;

  PermissionGate gate(BuildContext? context, [MiniAppManifest app = _app]) => PermissionGate(
    app,
    prompt: (_, q) async {
      asked.add(q);
      return answers.removeAt(0);
    },
    screen: () => context,
    inUse: () => inUse,
    tapped: () => tapped,
    manifest: () async => const {
      'sms': [
        ['取件', '快递'],
      ],
    },
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('grants');
    AppPermissions.useRoot(dir);
    AppPermissions.clock = DateTime.now;
    asked.clear();
    answers = [];
    inUse = true;
    tapped = false;
  });
  tearDown(() async {
    // 使用记录是后台写的，写完再删文件夹。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    dir.deleteSync(recursive: true);
  });

  Future<BuildContext> screen(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    return tester.element(find.byType(SizedBox));
  }

  Matcher refused([String code = CapabilityError.notPermitted, String key = 'sms']) => throwsA(
    isA<CapabilityError>().having((e) => e.code, 'code', code).having((e) => e.permission, 'permission', key),
  );

  testWidgets('选「使用时允许」：在后台读的紧接着问后台；同时调两次只问一遍', (tester) async {
    final context = await screen(tester);
    await tester.runAsync(() async {
      answers = [PermissionAnswer.inUseOnly, PermissionAnswer.always];
      final g = gate(context);
      expect(await Future.wait([g.permit(_sms), g.permit(_sms)]), [true, true]);
      expect(asked, hasLength(2));
      expect(asked.first.purpose, '整理取件码');
      expect(asked.first.need.range, {'取件', '快递'});
      expect((asked.last.background, asked.last.purpose, asked.last.timing), (true, '有新快递时提醒', '收到新短信时'));
      inUse = false;
      expect(await g.permit(_sms), isTrue);
      expect(AppPermissions.uses.map((u) => (u.key, u.background)), [('sms', true), ('sms', false)]);
    });
  });

  testWidgets('仅使用时：后台不给，也不弹窗；范围变大了重新问', (tester) async {
    final context = await screen(tester);
    await tester.runAsync(() async {
      answers = [PermissionAnswer.inUseOnly, PermissionAnswer.inUseOnly];
      final g = gate(context);
      await g.permit(_sms);
      inUse = false;
      await expectLater(g.permit(_sms), refused());
      expect(g.status(_sms), (status: 'granted', background: false));
      expect(asked, hasLength(2));
      inUse = true;
      answers = [PermissionAnswer.deny];
      await expectLater(g.permit(const PermissionNeed(AppPermission.sms, range: {'验证码'})), refused());
      expect(asked.last.need.range, {'取件', '快递', '验证码'});
    });
  });

  testWidgets('允许一次：离开以后不算数；不允许：不再弹，只有刚点了按钮才再问', (tester) async {
    final context = await screen(tester);
    await tester.runAsync(() async {
      final g = gate(context);
      answers = [PermissionAnswer.once];
      expect(await g.permit(_sms), isTrue);
      expect(await g.permit(_sms), isTrue);
      expect(asked, hasLength(1));
      g.left();
      answers = [PermissionAnswer.deny];
      await expectLater(g.permit(_sms), refused());
      await expectLater(g.permit(_sms), refused());
      expect(await g.request(_sms), (status: 'denied', background: false));
      expect(asked, hasLength(2));
      tapped = true;
      answers = [PermissionAnswer.once];
      expect((await g.request(_sms)).status, 'granted');
    });
  });

  testWidgets('位置：只有使用时，不问后台；给过坐标的不再问在哪栋楼，反过来要重新问', (tester) async {
    const app = MiniAppManifest(
      id: 'way',
      name: '去教室',
      icon: Icons.abc,
      scopes: {'can:location', 'api:2'},
      api: 2,
      purposes: {AppPermission.location: (use: '计算步行时间', background: '随时查看')},
    );
    const building = PermissionNeed(AppPermission.location, range: {PermissionNeed.building});
    const coordinates = PermissionNeed(AppPermission.location, range: {PermissionNeed.coordinates});
    final context = await screen(tester);
    await tester.runAsync(() async {
      answers = [PermissionAnswer.inUseOnly, PermissionAnswer.inUseOnly];
      final g = gate(context, app);
      expect(await g.permit(building), isTrue);
      expect(asked, hasLength(1), reason: '没有后台定位，不接着问');
      expect(permissionRange(asked.single.need), '所在的楼，与校内各处的距离');
      expect(await g.permit(coordinates), isTrue);
      expect(permissionRange(asked.last.need), '精确坐标');
      expect(await g.permit(building), isTrue);
      expect(asked, hasLength(2));
      inUse = false;
      await expectLater(g.permit(building), refused(CapabilityError.notPermitted, 'location'));
      expect(const AppNeed(app, building, declared: true).choices, isNot(contains(PermissionLevel.always)));
    });
  });

  testWidgets('通知由应用请求：发的时候不弹窗；请求了才问', (tester) async {
    final context = await screen(tester);
    await tester.runAsync(() async {
      final g = gate(context);
      await expectLater(g.permit(_notify), refused(CapabilityError.notPermitted, 'notify'));
      expect(asked, isEmpty);
      answers = [PermissionAnswer.allow];
      expect((await g.request(_notify)).status, 'granted');
      inUse = false;
      expect(await g.permit(_notify), isTrue);
    });
  });

  testWidgets('旧应用：报 declined；通知不允许时不报错', (tester) async {
    await tester.runAsync(() async {
      final g = gate(null, _old);
      await expectLater(g.permit(_sms), refused(CapabilityError.declined));
      expect(await g.permit(_notify), isFalse);
    });
  });

  test('0.2.0 添加的：权限单写清楚的沿用，没写清的下次问', () async {
    await AppPermissions.load(dir, const [_old, _app]);
    expect(AppPermissions.grantsOf('app:old').keys, {'sms', 'notify', 'card'});
    expect(AppPermissions.grant('app:old', 'payments'), isNull);
    expect(AppPermissions.grantsOf('app:parcels'), isEmpty);
  });

  test('3 个月没用：收回，不允许的留着；关了收回的不动；存得下、读得回', () async {
    final start = DateTime(2026, 9);
    AppPermissions.clock = () => start;
    await AppPermissions.load(dir, const [_app, _old]);
    await AppPermissions.set('app:parcels', 'sms', PermissionLevel.always, range: {'取件'});
    await AppPermissions.set('app:parcels', 'notify', PermissionLevel.denied);
    await AppPermissions.setKeep('app:old', true);
    AppPermissions.useRoot(dir);
    AppPermissions.clock = () => start.add(const Duration(days: 89));
    await AppPermissions.load(dir, const [_app, _old]);
    expect(AppPermissions.grant('app:parcels', 'sms')?.range, {'取件'});
    AppPermissions.clock = () => start.add(const Duration(days: 91));
    await AppPermissions.load(dir, const [_app, _old]);
    expect(AppPermissions.grantsOf('app:parcels').keys, ['notify']);
    expect(AppPermissions.reclaimed('app:parcels'), isTrue);
    expect(AppPermissions.grantsOf('app:old'), hasLength(3));
    AppPermissions.touch('app:parcels');
    expect(AppPermissions.reclaimed('app:parcels'), isFalse);
    await AppPermissions.forget('app:parcels');
    expect(AppPermissions.grantsOf('app:parcels'), isEmpty);
  });

  test('改动里带着的数据也列出来，默认允许', () {
    final needs = appNeeds(_app, const {
      'wraps': ['grades.course@1'],
      'hooks': [
        {'kind': 'after', 'name': 'data.card.trades@1'},
      ],
    });
    expect([for (final n in needs) (n.need.key, n.declared, permissionStatus(n))], [
      ('sms', true, '未询问'),
      ('grades', false, '允许'),
      ('payments', true, '未询问'),
      ('notify', true, '未询问'),
    ]);
    expect(needs[2].need.range, {'trades'});
  });

  group('制作时核对', () {
    final sdk = File('miniapps/sdk/rucgo.ts').readAsStringSync();
    List<String> check(String code, String permissions) => BuildTools.undeclaredReads({
      'App.tsx': code,
      'app.json': '{"api": 2, "scopes": [], "permissions": {$permissions}}',
    }, sdk);

    test('读了没声明、后台读没写用途', () {
      expect(check('resource(() => card.trades())', '').single, contains('payments'));
      expect(check('resource(() => card.trades())', '"payments": "统计"'), isEmpty);
      expect(check("sms.on({}, f)", '"sms": "整理"').single, contains('background'));
    });

    test('发通知要请求授权；后台应用用模型也要', () {
      const notes = 'notifications(() => []);';
      expect(check(notes, '"notify": "提醒"').single, contains("permission('notify').request()"));
      expect(check("$notes permission('notify').request()", '"notify": "提醒"'), isEmpty);
      expect(check('ai.generate({})', '"ai": "解读"'), isEmpty);
      expect(check('every(60, f); ai.generate({})', '"ai": "解读"').single, contains("permission('ai').request()"));
    });

    test('从代码认出读什么：示例应用', () {
      Set<String> of(String app) => scanReads(sdk, [File('miniapps/examples/$app/App.tsx').readAsStringSync()]);
      expect(of('cardhome'), {'card.account.get', 'card.trades.list'});
      expect(of('bookguard'), {'calendar.events.list'});
      expect(of('studyrooms'), contains('spaces.mine'));
    });

    test('旧应用升上来：说清要改什么', () {
      final said = BuildTools.appJsonProblems(
        '{"id": "old", "name": "旧", "description": "x", "scopes": ["sms:read"]}',
        scopes: {'sms:read'},
      ).join();
      expect(said, allOf(contains('"api": 2'), contains('not_permitted'), contains('改写到 permissions')));
    });
  });
}
