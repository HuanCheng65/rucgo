import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/notification_port.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只记在内存里的设置存储，提醒与磁贴用到的那几种读写。
class MemoryPrefs implements SharedPreferencesWithCache {
  MemoryPrefs([Map<String, Object>? values]) : values = values ?? {};

  final Map<String, Object> values;

  @override
  bool? getBool(String key) => values[key] as bool?;

  @override
  int? getInt(String key) => values[key] as int?;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  List<String>? getStringList(String key) => values[key] as List<String>?;

  @override
  Future<void> setBool(String key, bool value) async => values[key] = value;

  @override
  Future<void> setInt(String key, int value) async => values[key] = value;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> setStringList(String key, List<String> value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  bool containsKey(String key) => values.containsKey(key);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('提醒的测试不该用到 ${invocation.memberName}');
}

/// 系统通知的替身：排上的记在 [pending]，立即弹的记在 [shown]。
class FakeNotifications implements NotificationPort {
  final pending = <int, Reminder>{};
  final shown = <Reminder>[];
  bool allowed = true;

  /// 弹授权框时用户怎么选。
  bool grant = true;
  int requests = 0;
  int settingsOpened = 0;

  @override
  Future<void> schedule(Reminder reminder, L10n l10n) async {
    // 与系统一样：同一个编号再排一次就替换掉。
    pending[reminder.id] = reminder;
  }

  @override
  Future<void> show(Reminder reminder, L10n l10n) async => shown.add(reminder);

  /// 自动任务的通知：（任务、正文、排到的时刻、带不带撤销）。
  final tasks = <({String task, String body, DateTime? at, bool undoable})>[];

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
  }) async =>
      tasks.add((task: taskId, body: body, at: at, undoable: undoable));

  /// 新邮件的通知。
  final mails = <({String title, String body, OpenMail target})>[];

  @override
  Future<void> showMail({
    required int id,
    required String title,
    required String body,
    required OpenMail target,
    required L10n l10n,
  }) async =>
      mails.add((title: title, body: body, target: target));

  /// 「需要重新登录」这类，记标题与正文。
  final notices = <(String, String)>[];

  @override
  Future<void> showSignInNotice(String title, String body, L10n l10n) async =>
      notices.add((title, body));

  @override
  Future<List<int>> pendingIds() async => pending.keys.toList();

  @override
  Future<void> cancel(int id) async => pending.remove(id);

  @override
  Future<void> cancelAll() async => pending.clear();

  @override
  Future<bool> enabled() async => allowed;

  @override
  Future<bool> request() async {
    requests++;
    allowed = grant;
    return grant;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;
}
