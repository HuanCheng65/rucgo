// App 没开着时跑迷你应用：收到短信、点了通知按钮，都不出界面。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/device/sms.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/background.dart';

class _Notifier implements CallerNotifier {
  final shown = <int, String>{};
  final buttons = <int, List<String>>{};
  final scheduled = <int, DateTime>{};

  @override
  Future<void> show(
    int id,
    String title,
    String body, {
    required bool pinned,
    required String payload,
    required NotifyChannel channel,
    List<NotifyAction> actions = const [],
  }) async {
    shown[id] = '${channel.name}|$title|$body';
    buttons[id] = [for (final a in actions) '${a.id} ${a.label}'];
  }

  @override
  Future<void> schedule(
    int id,
    DateTime at,
    String title,
    String body, {
    required String payload,
    required NotifyChannel channel,
    List<NotifyAction> actions = const [],
  }) async {
    scheduled[id] = at;
    buttons[id] = [for (final a in actions) '${a.id} ${a.label}'];
  }

  @override
  Future<void> cancel(int id) async {
    shown.remove(id);
    scheduled.remove(id);
  }
}

class _Inbox implements SmsInbox {
  final watched = <String>[];

  @override
  Future<void> watch(List<String> keywords) async => watched
    ..clear()
    ..addAll(keywords);

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<List<SmsMessage>> list({DateTime? since, required int limit}) async {
    final now = DateTime.now();
    final tomorrow = now.add(const Duration(days: 1));
    return [
      SmsMessage(id: '3', from: '106', body: '【菜鸟驿站】您的包裹3-1-0442已取件，感谢使用。', at: now.subtract(const Duration(hours: 1))),
      SmsMessage(
        id: '2',
        from: '106',
        body: '【丰巢】您的快递已存入知行楼3号丰巢柜，取件码12345678，请于${tomorrow.month}月${tomorrow.day}日18:00前取件。',
        at: now.subtract(const Duration(hours: 2)),
      ),
      SmsMessage(
        id: '1',
        from: '106',
        body: '【菜鸟驿站】您的中通包裹已到中国人民大学东门菜鸟驿站，请凭6-2-3017及时取件。',
        at: now.subtract(const Duration(hours: 3)),
      ),
      SmsMessage(
        id: '0',
        from: '106',
        body: '【京东快递】您的订单已到达品园京东派送点，取件码：3-1-0442。',
        at: now.subtract(const Duration(hours: 5)),
      ),
      SmsMessage(id: '9', from: '955', body: '您的验证码是 123456', at: now),
    ].take(limit).toList();
  }
}


void main() {
  test('收到短信、点通知按钮，都在后台办完', () async {
    final dir = await Directory.systemTemp.createTemp('miniapp-bg');
    addTearDown(() => dir.delete(recursive: true));
    final code = (
      File('assets/miniapp/runtime.js').readAsStringSync(),
      File(parcelsApp.bundleAsset).readAsStringSync(),
    );
    final notifier = _Notifier();
    final inbox = _Inbox();
    // 每次都是新的能力目录（后台 isolate 里就是这样），数据只能从磁盘上来。
    CapabilityRegistry registry() => CapabilityRegistry([
          ...storeCapabilities(CallerStores(() async => dir)),
          ...notifyCapabilities(notifier),
          ...smsCapabilities(inbox),
        ]);

    // 来了短信：回看收件箱，两件待取各发一条「新快递」，明天截止的排提醒。
    await runMiniAppWithoutUi(parcelsApp, registry(), code: code);
    expect(notifier.shown, hasLength(2));
    expect(notifier.shown.values, everyElement(startsWith('新快递|')));
    expect(notifier.scheduled, hasLength(1));
    expect(inbox.watched, isNotEmpty);
    final fengchao = notificationId('app:parcels', 'new-sms2');
    expect(notifier.buttons[fengchao], ['new-sms2#0 已取', 'new-sms2#1 复制']);

    // 再跑一遍：短信都看过了，不会再加。
    await runMiniAppWithoutUi(parcelsApp, registry(), code: code);
    expect(notifier.shown, hasLength(2));

    // 在丰巢那条上点「已取」：它的通知和截止提醒都撤掉，另一件还在。
    await runMiniAppWithoutUi(parcelsApp, registry(), code: code, action: 'new-sms2#0');
    expect(notifier.shown.keys, [notificationId('app:parcels', 'new-sms1')]);
    expect(notifier.scheduled, isEmpty);
  });
}
