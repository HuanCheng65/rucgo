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

  static NotificationDetails _details({required bool pinned}) => NotificationDetails(
        android: AndroidNotificationDetails(
          pinned ? 'miniapp.pinned' : 'miniapp',
          pinned ? '应用常驻' : '应用',
          importance: pinned ? Importance.low : Importance.high,
          priority: pinned ? Priority.low : Priority.high,
          ongoing: pinned,
          autoCancel: !pinned,
          onlyAlertOnce: pinned,
          category: pinned ? AndroidNotificationCategory.status : AndroidNotificationCategory.reminder,
        ),
      );

  static String _payload(String caller) => OpenMiniApp(caller).encode();

  @override
  Future<void> show(int id, String title, String body, {required bool pinned, required String payload}) =>
      _plugin.show(
          id: id, title: title, body: body, payload: _payload(payload), notificationDetails: _details(pinned: pinned));

  @override
  Future<void> schedule(int id, DateTime at, String title, String body, {required String payload}) =>
      _plugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        payload: _payload(payload),
        scheduledDate: tz.TZDateTime.from(at, tz.local),
        notificationDetails: _details(pinned: false),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);
}

/// 安卓收件箱，见 SmsChannel.kt。
class ChannelSmsInbox implements SmsInbox {
  static const _channel = MethodChannel('rucgo/sms');

  static SmsInbox? get forPlatform => Platform.isAndroid ? ChannelSmsInbox() : null;

  @override
  Future<bool> ensurePermission() async => await _channel.invokeMethod<bool>('ensurePermission') ?? false;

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
