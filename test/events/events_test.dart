// 事件与读数：编号、起点、去重、筛选；应用里 on() 从装上起收、游标存着、筛选在 App 里做；
// history() 读读数。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/events.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';
import 'package:rucgo/miniapp/studio/studio.dart';
import 'package:rucgo/workspace/workspace.dart';

EventDraft _trade(String key, DateTime at, int amount, {String merchant = '东区食堂'}) =>
    (key: key, at: at, data: {'merchant': merchant, 'kind': amount < 0 ? '持卡人消费' : '充值', 'amount': amount});

class _Caller implements CapabilityCaller {
  @override
  String get id => 'app:watch';
  @override
  String get name => '流水';
  @override
  Set<String> get scopes => {'store', 'card:read'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

const _app = '''
import { on, stored, history } from 'rucgo';

export const got = stored('got', { spent: [] as number[], power: [] as number[] });

on('card.trade', { amount: { max: -1 } }, (t) => {
  got.spent.push(t.amount);
});

history('dorm.power', { days: 7 }).then((points) => {
  got.power = points.map((p) => p.value);
});

export default function App() {
  return null;
}
''';

void main() {
  late Directory tmp;
  late EventLog log;
  var now = DateTime(2026, 12, 12, 10);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('events');
    now = DateTime(2026, 12, 12, 10);
    log = EventLog(() async => tmp, now: () => now);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('头一回只当起点；之后没见过的才是新事件，按时间排、编号递增', () async {
    final t0 = DateTime(2026, 12, 1, 12);
    expect(await log.add(EventKinds.cardTrade, [_trade('a', t0, -100)]), isEmpty);
    expect(await log.latest(EventKinds.cardTrade), 0);
    final fresh = await log.add(EventKinds.cardTrade, [
      _trade('a', t0, -100),
      _trade('c', t0.add(const Duration(hours: 2)), -300),
      _trade('b', t0.add(const Duration(hours: 1)), 1000),
    ]);
    expect([for (final e in fresh) (e.id, e.data['amount'])], [(1, 1000), (2, -300)]);
    expect(await log.add(EventKinds.cardTrade, [_trade('b', t0, 1000)]), isEmpty);
    expect(await log.latest(EventKinds.cardTrade), 2);
  });

  test('按游标读，筛选：相等、contains、min/max；不给游标只回 latest', () async {
    final t0 = DateTime(2026, 12, 1, 12);
    await log.add(EventKinds.cardTrade, const []);
    await log.add(EventKinds.cardTrade, [
      _trade('a', t0, -100),
      _trade('b', t0.add(const Duration(hours: 1)), 5000, merchant: '微信充值'),
      _trade('c', t0.add(const Duration(hours: 2)), -2500, merchant: '西区食堂'),
    ]);
    expect((await log.after(EventKinds.cardTrade, null)).events, isEmpty);
    Future<List<int>> ids(Map<String, Object?>? filter, [int after = 0]) async =>
        [for (final e in (await log.after(EventKinds.cardTrade, after, filter: filter)).events) e.id];
    expect(await ids(null), [1, 2, 3]);
    expect(await ids(null, 2), [3]);
    expect(await ids({'amount': {'min': 1}}), [2]);
    expect(await ids({'amount': {'max': -1000}}), [3]);
    expect(await ids({'merchant': {'contains': ['西区', '东区']}}), [1, 3]);
    expect(await ids({'merchant': '微信充值'}), [2]);
    expect(() => ids({'amount': {'gt': 1}}), throwsFormatException);
  });

  test('事件留 60 天；读数按时刻去重、按时间排', () async {
    await log.add(EventKinds.notice, const []);
    await log.add(EventKinds.notice, [(key: '1', at: now, data: {'title': '旧'})]);
    now = now.add(const Duration(days: 61));
    await log.add(EventKinds.notice, [(key: '2', at: now, data: {'title': '新'})]);
    final r = await log.after(EventKinds.notice, 0);
    expect([for (final e in r.events) e.data['title']], ['新']);
    expect(r.latest, 2);

    final at = DateTime(2026, 12, 10, 8);
    await log.record(Readings.dormPower, at.add(const Duration(hours: 2)), 30.5);
    await log.record(Readings.dormPower, at, 31);
    await log.record(Readings.dormPower, at, 31);
    expect([for (final p in await log.history(Readings.dormPower)) p.value], [31, 30.5]);
  });

  test('分组记的，每组各有各的起点；没有东西的组也记着，之后的第一条算新的', () async {
    Future<List<Object?>> add(String group, List<String> keys) async => [
      for (final e in await log.add(EventKinds.courseware, [for (final k in keys) (key: k, at: now, data: {'name': k})], group: group))
        e.data['name'],
    ];
    expect(await add('甲', ['1']), isEmpty);
    expect(await add('乙', []), isEmpty);
    expect(await add('甲', ['1', '2']), ['2']);
    expect(await add('乙', ['3']), ['3']);

    Future<List<Object?>> homework(Map<String, String> dues) async => [
      for (final e in await log.changes(
        EventKinds.homework,
        [for (final MapEntry(:key, :value) in dues.entries) (key: key, state: value, data: {'title': key, 'due': value})],
        group: '甲',
      ))
        (e.data['title'], e.data['due'], e.data['was']),
    ];
    expect(await homework({'a': '1日'}), isEmpty);
    expect(await homework({'a': '1日', 'b': ''}), [('b', '', null)]);
    expect(await homework({'a': '3日', 'b': '5日'}), [('a', '3日', '1日'), ('b', '5日', '')]);
    expect(await homework({'a': '3日', 'b': '5日'}), isEmpty);
  });

  test('一直列着的，过了 60 天也不会又当成新的', () async {
    EventDraft pinned() => (key: '1', at: DateTime(2026, 12, 1), data: {'title': '置顶'});
    await log.add(EventKinds.notice, [pinned()]);
    for (final days in [40, 40, 100]) {
      now = now.add(Duration(days: days));
      expect(await log.add(EventKinds.notice, [pinned()]), isEmpty);
    }
  });

  test('应用里 on()：从装上起收，只收筛选到的；history() 读电量', () async {
    final caps = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => tmp)),
      ...eventCapabilities(log),
    ]);
    final studio = await MiniStudio.start(
      shell: File('assets/miniapp/shell.js').readAsStringSync(),
      runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
      sandbox: StudioSandbox(caps, appId: 'watch'),
      app: MemoryMount('/app', {'App.tsx': _app, 'app.json': jsonEncode({'id': 'watch', 'name': '流水', 'scopes': ['store', 'card:read']})}),
      sdk: (jsonDecode(File('assets/miniapp/sdk.json').readAsStringSync()) as Map).cast<String, String>(),
      docs: const {},
    );
    final compiled = await studio.compile();
    studio.dispose();
    expect(compiled['ok'], isTrue, reason: '$compiled');
    final code = compiled['code']! as String;
    final runtime = File('assets/miniapp/runtime.js').readAsStringSync();
    final caller = _Caller();

    Future<Map<String, Object?>> run() async {
      final host = await MiniAppHost.start(
        runtime: runtime,
        bundle: code,
        capabilities: (name, args) => caps.call(name, args, caller),
        mount: false,
      );
      await host.whenIdle();
      final inspected = await host.inspect();
      host.dispose();
      final got = await caps.call('store.get@1', {'key': 'got'}, caller);
      return {'got': got, 'declared': inspected['declared']};
    }

    final t0 = DateTime(2026, 12, 12, 9);
    await log.record(Readings.dormPower, t0, 12.5);
    await log.add(EventKinds.cardTrade, [_trade('old', t0, -100)]);
    await log.add(EventKinds.cardTrade, [_trade('before', t0, -200)]);
    // 头一次跑：装上之前的那笔不交，只记下游标。
    var r = await run();
    expect(r['got'], {'spent': <Object?>[], 'power': [12.5]});
    expect((r['declared']! as Map)['events'], ['card.trade']);
    await log.add(EventKinds.cardTrade, [
      _trade('meal', t0.add(const Duration(minutes: 30)), -500),
      _trade('topup', t0.add(const Duration(minutes: 40)), 10000, merchant: '微信充值'),
    ]);
    r = await run();
    expect((r['got']! as Map)['spent'], [-500]);
    // 再跑一次不重交。
    r = await run();
    expect((r['got']! as Map)['spent'], [-500]);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('状态类：新出现的与变了的记成事件、带 was；没出现的不算没了；头一回是起点', () async {
    StateDraft app(String id, String status, String code) =>
        (key: id, state: code, data: {'applicationId': int.parse(id), 'name': '在读证明', 'status': status});
    expect(await log.changes(EventKinds.application, [app('1', '审批中', '1')]), isEmpty);
    var fresh = await log.changes(EventKinds.application, [app('1', '审批中', '1'), app('2', '已提交', '1')]);
    expect([for (final e in fresh) (e.data['applicationId'], e.data['was'])], [(2, null)]);
    fresh = await log.changes(EventKinds.application, [app('1', '已办结', '2')]);
    expect([for (final e in fresh) (e.id, e.data['status'], e.data['was'])], [(2, '已办结', '审批中')]);
    // 2 这次没出现：不算变了，下次照原样出现也不算。
    expect(await log.changes(EventKinds.application, [app('2', '已提交', '1')]), isEmpty);
    final grades = await log.changes(EventKinds.grade, [(key: 'a', state: '90', data: {'course': '算法', 'score': '90'})]);
    expect(grades, isEmpty);
    final changed = await log.changes(EventKinds.grade, [(key: 'a', state: '92', data: {'course': '算法', 'score': '92'})]);
    expect(changed.single.data['was'], '90');
    expect((await log.after(EventKinds.grade, 0, filter: {'course': {'contains': '算'}})).events, hasLength(1));
  });
}
