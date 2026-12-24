/// 排程器与系统通知之间的那一层。排程器只认 [NotificationPort]，测试里换成假的。
library;

import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../l10n/l10n.dart';
import '../miniapp/background.dart' show miniAppNotificationResponse;
import 'reminder_plan.dart';

/// 排程器要系统做的几件事。
abstract interface class NotificationPort {
  /// 到 [Reminder.at] 时弹出。
  Future<void> schedule(Reminder reminder, L10n l10n);

  /// 现在就弹出。
  Future<void> show(Reminder reminder, L10n l10n);

  /// 「需要重新登录」这类关于账号的通知，单独一个渠道，不属于哪一类提醒。
  Future<void> showSignInNotice(String title, String body, L10n l10n);

  /// 自动任务的通知：点开进那段任务对话。[at] 不为空时排到那一刻（上课期间推迟到下课）。
  /// [undoable] 时带「撤销」「查看」两个按钮。[inChat] 时点开到主对话。
  Future<void> showTask({
    required int id,
    required String taskId,
    required String title,
    required String body,
    required bool undoable,
    required L10n l10n,
    DateTime? at,
    bool inChat = false,
  });

  /// 新邮件的通知，单独一个渠道。
  Future<void> showMail({
    required int id,
    required String title,
    required String body,
    required OpenMail target,
    required L10n l10n,
  });

  /// 已经排好、还没到点的那些的编号。
  Future<List<int>> pendingIds();

  Future<void> cancel(int id);

  /// 排好的、已经弹出的全部取消。
  Future<void> cancelAll();

  /// 系统允不允许本应用发通知。
  Future<bool> enabled();

  /// 弹系统的授权框。返回授权后的结果；系统不再弹框时（拒过两次）直接是 false。
  Future<bool> request();

  /// 打开系统里本应用的通知设置。
  Future<void> openSettings();
}

/// 点开提醒通知：App 开着时的每一次，以及把 App 从头启动的那一次。
abstract interface class ReminderTaps {
  Stream<ReminderTarget> get taps;

  /// 启动 App 的那条通知的去向，取一次就清掉；不是点通知启动的为 null。
  ReminderTarget? takeLaunchTarget();
}

/// 走 flutter_local_notifications 的实现。
class LocalNotifications implements NotificationPort, ReminderTaps {
  LocalNotifications._(this._plugin, this._launchTarget);

  final FlutterLocalNotificationsPlugin _plugin;

  ReminderTarget? _launchTarget;

  final _taps = StreamController<ReminderTarget>.broadcast();

  @override
  Stream<ReminderTarget> get taps => _taps.stream;

  Future<void> dispose() => _taps.close();

  @override
  ReminderTarget? takeLaunchTarget() {
    final target = _launchTarget;
    _launchTarget = null;
    return target;
  }

  AndroidFlutterLocalNotificationsPlugin get _android {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) throw UnsupportedError('提醒只做了安卓');
    return android;
  }

  /// 读时区库、定本机时区、初始化插件。在第一帧之前调用一次。
  static Future<LocalNotifications> open() async {
    // 闹钟按带时区的时刻排：夏令时切换、出国改了时区，都按当地的钟点响。
    tz.initializeTimeZones();
    final zone = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(zone.identifier));

    final plugin = FlutterLocalNotificationsPlugin();
    final launch = await plugin.getNotificationAppLaunchDetails();
    final launched = launch?.didNotificationLaunchApp == true ? launch!.notificationResponse : null;
    final port = LocalNotifications._(plugin, launched == null ? null : _targetOf(launched));
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
      ),
      onDidReceiveNotificationResponse: (response) => port._taps.add(_targetOf(response)),
      onDidReceiveBackgroundNotificationResponse: miniAppNotificationResponse,
    );
    return port;
  }

  /// 点的是按钮就去按钮的去向（按钮编号即去向），点的是通知本身就去通知的。
  static ReminderTarget _targetOf(NotificationResponse response) {
    final action = response.actionId;
    if (action != null && action.isNotEmpty) return ReminderTarget.decode(action);
    final payload = response.payload;
    if (payload == null) throw StateError('点开的通知没有去向：${response.id}');
    return ReminderTarget.decode(payload);
  }

  /// 每类一个通知渠道：系统设置里可以按类关掉，也按类显示在通知顶上（「RUCGo · 课程」）。
  NotificationDetails _details(Reminder r, L10n l10n) {
    final channel = reminderChannelName(l10n, r.kind);
    return NotificationDetails(
      android: AndroidNotificationDetails(
        'reminder.${r.kind.name}',
        channel,
        subText: channel,
        importance: Importance.high,
        priority: Priority.high,
        category: r.kind.timed ? AndroidNotificationCategory.reminder : AndroidNotificationCategory.status,
        // 按钮的编号就是它的去向，点了原样交回，见 [_targetOf]。
        actions: [
          for (final a in r.actions)
            AndroidNotificationAction(a.target.encode(), a.label, showsUserInterface: true),
        ],
      ),
    );
  }

  @override
  Future<void> schedule(Reminder reminder, L10n l10n) => _plugin.zonedSchedule(
        id: reminder.id,
        title: reminder.title,
        body: reminder.body,
        payload: reminder.payload,
        scheduledDate: tz.TZDateTime.from(reminder.at, tz.local),
        notificationDetails: _details(reminder, l10n),
        // 上课前十分钟的提醒晚响几分钟就没有意义了，要精确闹钟（USE_EXACT_ALARM，
        // 见清单）。
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );

  @override
  Future<void> show(Reminder reminder, L10n l10n) => _plugin.show(
        id: reminder.id,
        title: reminder.title,
        body: reminder.body,
        payload: reminder.target.encode(),
        notificationDetails: _details(reminder, l10n),
      );

  @override
  Future<void> showSignInNotice(String title, String body, L10n l10n) => _plugin.show(
        id: signInNoticeId,
        title: title,
        body: body,
        payload: const OpenSignIn().encode(),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'account',
            l10n.reminderChannelAccount,
            importance: Importance.defaultImportance,
            category: AndroidNotificationCategory.status,
          ),
        ),
      );

  @override
  Future<void> showTask({
    required int id,
    required String taskId,
    required String title,
    required String body,
    required bool undoable,
    required L10n l10n,
    DateTime? at,
    bool inChat = false,
  }) {
    // 主对话里也有这一条，卡片在那里：两个按钮都到那里。
    ReminderTarget target({bool undo = false}) => inChat ? OpenRemi(undo: undo) : OpenTask(taskId, undo: undo);
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'tasks',
        l10n.reminderChannelTasks,
        subText: l10n.reminderChannelTasks,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.status,
        actions: [
          if (undoable) ...[
            AndroidNotificationAction(target(undo: true).encode(), l10n.taskNoticeUndo, showsUserInterface: true),
            AndroidNotificationAction(target().encode(), l10n.taskNoticeView, showsUserInterface: true),
          ],
        ],
      ),
    );
    final payload = target().encode();
    if (at == null) {
      return _plugin.show(id: id, title: title, body: body, payload: payload, notificationDetails: details);
    }
    return _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      payload: payload,
      scheduledDate: tz.TZDateTime.from(at, tz.local),
      notificationDetails: details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
  }

  @override
  Future<void> showMail({
    required int id,
    required String title,
    required String body,
    required OpenMail target,
    required L10n l10n,
  }) =>
      _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: target.encode(),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'mail',
            l10n.mailChannel,
            subText: l10n.mailChannel,
            importance: Importance.defaultImportance,
            category: AndroidNotificationCategory.email,
            styleInformation: BigTextStyleInformation(body),
          ),
        ),
      );

  @override
  Future<List<int>> pendingIds() async =>
      [for (final p in await _plugin.pendingNotificationRequests()) p.id];

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);

  @override
  Future<void> cancelAll() => _plugin.cancelAll();

  @override
  Future<bool> enabled() async {
    final on = await _android.areNotificationsEnabled();
    if (on == null) throw StateError('系统没有回答能否发通知');
    return on;
  }

  @override
  Future<bool> request() async {
    final granted = await _android.requestNotificationsPermission();
    if (granted == null) throw StateError('系统没有回答通知授权的结果');
    return granted;
  }

  @override
  Future<void> openSettings() async {
    await _plugin.openAppNotificationSettings();
  }
}

/// 通知渠道的名字，也是通知顶上「RUCGo · 课程」里的那个词。
String reminderChannelName(L10n l10n, ReminderKind kind) => switch (kind) {
      ReminderKind.classes => l10n.reminderChannelClasses,
      ReminderKind.reservations => l10n.reminderChannelReservations,
      ReminderKind.activities => l10n.reminderChannelActivities,
      ReminderKind.balance => l10n.reminderChannelBalance,
      ReminderKind.power => l10n.reminderChannelPower,
      ReminderKind.grades => l10n.reminderChannelGrades,
      ReminderKind.applications => l10n.reminderChannelApplications,
      ReminderKind.exams => l10n.reminderChannelExams,
      ReminderKind.events => l10n.reminderChannelEvents,
      ReminderKind.todos => l10n.reminderChannelTodos,
      ReminderKind.homework => l10n.reminderHomework,
      ReminderKind.courseware => l10n.reminderCourseware,
      ReminderKind.remi => l10n.assistantName,
      ReminderKind.usage => l10n.usageTitle,
      ReminderKind.library => l10n.reminderChannelLibrary,
      ReminderKind.hospital => l10n.reminderChannelHospital,
    };
