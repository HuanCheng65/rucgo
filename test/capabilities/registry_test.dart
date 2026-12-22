import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/device/sms.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';

class _Caller implements CapabilityCaller {
  _Caller(this.id, this.scopes, {this.agree = true});

  @override
  final String id;
  @override
  final Set<String> scopes;
  final bool agree;
  final asked = <String>[];

  @override
  String get name => id;

  @override
  Future<bool> confirm(Capability capability, String summary) async {
    asked.add(summary);
    return agree;
  }
}

class _Notifier implements CallerNotifier {
  final log = <String>[];

  @override
  Future<void> show(int id, String title, String body,
          {required bool pinned,
          required String payload,
          required NotifyChannel channel,
          List<NotifyAction> actions = const []}) async =>
      log.add('show $id $title ${pinned ? 'pinned' : ''} ${channel.id}');

  @override
  Future<void> schedule(int id, DateTime at, String title, String body,
          {required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []}) async =>
      log.add('schedule $id $title ${channel.id}');

  @override
  Future<void> cancel(int id) async => log.add('cancel $id');
}

class _Inbox implements SmsInbox {
  final watched = <String>[];

  @override
  Future<void> unwatch(String app) async {}

  @override
  Future<void> watch(String app, List<String> keywords) async => watched
    ..clear()
    ..addAll(keywords);

  _Inbox(this.granted);

  final bool granted;

  @override
  Future<bool> ensurePermission() async => granted;

  @override
  Future<List<SmsMessage>> list({DateTime? since, required int limit}) async => [
        SmsMessage(id: '1', from: '106', body: '【菜鸟驿站】取件码 6-2-3017', at: DateTime(2026, 12, 11, 10)),
        SmsMessage(id: '2', from: '955', body: '您的验证码是 1234', at: DateTime(2026, 12, 11, 9)),
      ].take(limit).toList();
}

Capability _fake(String name, int version, Consequence c, String scope) => Capability(
    name: name, version: version, consequence: c, scope: scope, description: name, run: (_, a) async => '$name@$version');

void main() {
  test('按版本查、没写版本取最新、下线的报 retired', () async {
    final r = CapabilityRegistry([
      _fake('a.b.get', 1, Consequence.read, 'a'),
      _fake('a.b.get', 2, Consequence.read, 'a'),
    ], retired: {'a.b.get@1'});
    final me = _Caller('t', {'a'});
    expect(await r.call('a.b.get@2', null, me), 'a.b.get@2');
    expect(await r.call('a.b.get', null, me), 'a.b.get@2');
    await expectLater(r.call('a.b.get@1', null, me), throwsA(isA<CapabilityError>().having((e) => e.code, 'code', 'retired')));
    await expectLater(r.call('x.y@1', null, me), throwsA(isA<CapabilityError>().having((e) => e.code, 'code', 'invalid')));
  });

  test('没声明权限、不开放的、用户拒绝', () async {
    final r = CapabilityRegistry([
      _fake('a.get', 1, Consequence.read, 'a'),
      _fake('pay.do', 1, Consequence.forbidden, 'pay'),
      _fake('space.bookings.create', 1, Consequence.reversible, 'space:write'),
    ]);
    Matcher code(String c) => throwsA(isA<CapabilityError>().having((e) => e.code, 'code', c));
    await expectLater(r.call('a.get@1', null, _Caller('t', {})), code('denied'));
    await expectLater(r.call('pay.do@1', null, _Caller('t', {'pay'})), code('denied'));
    final no = _Caller('t', {'space:write'}, agree: false);
    await expectLater(r.call('space.bookings.create@1', null, no), code('declined'));
    expect(no.asked, hasLength(1));
    final yes = _Caller('t', {'space:write'});
    expect(await r.call('space.bookings.create@1', null, yes), 'space.bookings.create@1');
  });

  test('存储按调用方分开，写盘后重读一致', () async {
    final dir = await Directory.systemTemp.createTemp('cap');
    addTearDown(() => dir.delete(recursive: true));
    final r = CapabilityRegistry(storeCapabilities(CallerStores(() async => dir)));
    final a = _Caller('app:a', {'store'}), b = _Caller('app:b', {'store'});
    await r.call('store.set@1', {'key': 'k', 'value': {'n': 1}}, a);
    expect(await r.call('store.get@1', {'key': 'k'}, a), {'n': 1});
    expect(await r.call('store.get@1', {'key': 'k'}, b), isNull);
    final fresh = CapabilityRegistry(storeCapabilities(CallerStores(() async => dir)));
    expect(await fresh.call('store.keys@1', null, a), ['k']);
    await fresh.call('store.delete@1', {'key': 'k'}, a);
    expect(await fresh.call('store.get@1', {'key': 'k'}, a), isNull);
  });

  test('通知：编号按调用方和 key，常驻、定时、撤销', () async {
    final n = _Notifier();
    final r = CapabilityRegistry(notifyCapabilities(n));
    final me = _Caller('app:parcels', {'notify'});
    await r.call('notify.pin@1', {'key': 'code', 'title': '6-2-3017'}, me);
    await r.call('notify.schedule@1',
        {'key': 'due', 'at': DateTime.now().add(const Duration(hours: 1)).toIso8601String(), 'title': '快递今天到期'}, me);
    await r.call('notify.cancel@1', {'key': 'code'}, me);
    final id = notificationId('app:parcels', 'code');
    expect(id, greaterThanOrEqualTo(1000000));
    expect(n.log, [
      'show $id 6-2-3017 pinned app.parcels.ongoing',
      'schedule ${notificationId('app:parcels', 'due')} 快递今天到期 app.parcels.default',
      'cancel $id',
    ]);
    await expectLater(r.call('notify.schedule@1', {'key': 'x', 'at': '2020-01-01T00:00:00', 'title': 't'}, me),
        throwsA(isA<CapabilityError>()));
    // 应用声明的渠道：每个应用一组；常驻只能走 ongoing。
    const due = {'key': 'due', 'name': '截止提醒', 'kind': 'reminder'};
    await r.call('notify.send@1', {'key': 'a', 'title': 't', 'channel': due}, me);
    expect(n.log.last, endsWith('app.parcels.due'));
    await expectLater(r.call('notify.pin@1', {'key': 'b', 'title': 't', 'channel': due}, me),
        throwsA(isA<CapabilityError>()));
    await expectLater(
        r.call('notify.send@1', {'key': 'c', 'title': 't', 'channel': {'key': 'x', 'name': 'x', 'kind': 'loud'}}, me),
        throwsA(isA<CapabilityError>()));
  });

  test('短信：关键词在本机筛，没权限报 declined', () async {
    final me = _Caller('app:parcels', {'sms:read'});
    final r = CapabilityRegistry(smsCapabilities(_Inbox(true)));
    final hit = await r.call('device.sms.list@1', {'contains': ['取件码']}, me) as List;
    expect(hit, hasLength(1));
    expect((hit.single as Map)['body'], contains('6-2-3017'));
    final denied = CapabilityRegistry(smsCapabilities(_Inbox(false)));
    await expectLater(denied.call('device.sms.list@1', null, me),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', 'declined')));
  });
}
