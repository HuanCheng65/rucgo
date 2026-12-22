/// 能力层落到设备上的那部分：通知走 flutter_local_notifications，短信走自己的方法通道。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import '../reminders/reminder_plan.dart' show OpenMiniApp;
import 'device/sms.dart';
import 'general/notify.dart';

class LocalCallerNotifier implements CallerNotifier {
  LocalCallerNotifier([FlutterLocalNotificationsPlugin? plugin]) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  // 插件在 App 启动时已经初始化过（见 LocalNotifications.open），时区也设好了。

  static NotificationDetails _details(String caller, NotifyChannel channel, {List<NotifyAction> actions = const []}) {
    final pinned = channel.kind == ChannelKind.ongoing;
    final loud = channel.kind == ChannelKind.reminder;
    return NotificationDetails(
      android: AndroidNotificationDetails(
        channel.id,
        channel.name,
        importance: loud ? Importance.high : Importance.low,
        priority: loud ? Priority.high : Priority.low,
        playSound: loud,
        enableVibration: loud,
        ongoing: pinned,
        autoCancel: !pinned,
        onlyAlertOnce: !loud,
        category: switch (channel.kind) {
          ChannelKind.reminder => AndroidNotificationCategory.reminder,
          ChannelKind.update => AndroidNotificationCategory.event,
          ChannelKind.ongoing => AndroidNotificationCategory.status,
        },
        // 按钮编号就是去向（同内置提醒）。一般点了不打开 App：在后台把编号交给应用（见
        // miniapp/background.dart），常驻通知由应用自己更新或撤掉。要用户确认的按钮
        // （open）打开应用再交。
        actions: [
          for (final a in actions)
            AndroidNotificationAction(OpenMiniApp(caller, action: a.id).encode(), a.label,
                showsUserInterface: a.open, cancelNotification: !pinned),
        ],
      ),
    );
  }

  static String _payload(String caller) => OpenMiniApp(caller).encode();

  /// 建过的渠道：每次进程只建一次。渠道的组要先建好，系统设置里才按应用分组。
  final _made = <String>{};

  Future<void> _ensure(NotifyChannel channel) async {
    if (!Platform.isAndroid || !_made.add(channel.id)) return;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return;
    await android.createNotificationChannelGroup(AndroidNotificationChannelGroup(channel.groupId, channel.groupName));
    final loud = channel.kind == ChannelKind.reminder;
    await android.createNotificationChannel(AndroidNotificationChannel(
      channel.id,
      channel.name,
      groupId: channel.groupId,
      importance: loud ? Importance.high : Importance.low,
      playSound: loud,
      enableVibration: loud,
    ));
  }

  @override
  Future<void> show(int id, String title, String body,
      {required bool pinned,
      required String payload,
      required NotifyChannel channel,
      List<NotifyAction> actions = const []}) async {
    await _ensure(channel);
    await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: _payload(payload),
        notificationDetails: _details(payload, channel, actions: actions));
  }

  @override
  Future<void> schedule(int id, DateTime at, String title, String body,
      {required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []}) async {
    await _ensure(channel);
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      payload: _payload(payload),
      scheduledDate: tz.TZDateTime.from(at, tz.local),
      notificationDetails: _details(payload, channel, actions: actions),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
  }

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);
}

/// 安卓收件箱，见 packages/rucgo_device。
class ChannelSmsInbox implements SmsInbox {
  static const _channel = MethodChannel('rucgo/sms');

  static SmsInbox? get forPlatform => Platform.isAndroid ? ChannelSmsInbox() : null;

  @override
  Future<bool> ensurePermission() async => await _channel.invokeMethod<bool>('ensurePermission') ?? false;

  @override
  Future<void> watch(String app, List<String> keywords) =>
      _channel.invokeMethod('watch', {'app': app, 'keywords': keywords});

  @override
  Future<void> unwatch(String app) => _channel.invokeMethod('unwatch', {'app': app});

  @override
  Future<List<SmsMessage>> list({DateTime? since, required int limit}) async {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>('list', {
      'since': since?.millisecondsSinceEpoch ?? 0,
      'limit': limit,
    });
    return [
      for (final r in rows ?? const <Map<Object?, Object?>>[])
        SmsMessage(
          id: '${r['id']}',
          from: r['from'] as String? ?? '',
          body: r['body'] as String? ?? '',
          at: DateTime.fromMillisecondsSinceEpoch((r['at']! as num).toInt()),
        ),
    ];
  }
}
