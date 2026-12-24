/// 提醒页的设置：各类开关与提前量，以及几项本机记录（问过通知权限没有、阈值提醒
/// 发过没有）。
///
/// 与其余设置存在同一个 [SharedPreferencesWithCache] 里。排程器在 ProviderScope 之外
/// （换身份时界面整个重建，排好的闹钟不跟着丢），所以设置由它自己按键读，不经
/// Riverpod。
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'reminder_plan.dart';

/// 每类提醒的默认开关与可选的提前量。
extension ReminderDefaults on ReminderKind {
  /// 余额低默认关：消费之后本来就看得到余额。新课件默认关：几乎每周都有，也不用马上办。其余默认开。
  bool get initiallyOn => this != ReminderKind.balance && this != ReminderKind.courseware;

  /// 可选的提前量，第一项之外的默认值见 [initialLead]。阈值类没有提前量。
  List<Duration> get leads => switch (this) {
        ReminderKind.classes => const [
            Duration(minutes: 5),
            Duration(minutes: 10),
            Duration(minutes: 15),
            Duration(minutes: 30),
          ],
        ReminderKind.reservations => const [
            Duration(minutes: 15),
            Duration(minutes: 30),
            Duration(hours: 1),
          ],
        ReminderKind.activities => const [
            Duration(minutes: 30),
            Duration(hours: 1),
            Duration(hours: 2),
            Duration(days: 1),
          ],
        // 考前一晚那条另排，与提前量无关。提前量不超过两小时，见 [planExams]。
        ReminderKind.exams => const [
            Duration(minutes: 30),
            Duration(hours: 1),
            Duration(hours: 2),
          ],
        ReminderKind.events => const [
            Duration(minutes: 5),
            Duration(minutes: 15),
            Duration(minutes: 30),
            Duration(hours: 1),
            Duration(days: 1),
          ],
        ReminderKind.todos => const [
            Duration(hours: 1),
            Duration(hours: 3),
            Duration(hours: 12),
            Duration(days: 1),
          ],
        ReminderKind.library => const [Duration(days: 1), Duration(days: 3), Duration(days: 7)],
        ReminderKind.balance || ReminderKind.power || ReminderKind.grades || ReminderKind.applications ||
        ReminderKind.homework || ReminderKind.courseware || ReminderKind.remi || ReminderKind.usage ||
        ReminderKind.hospital => const [],
      };

  Duration get initialLead => switch (this) {
        ReminderKind.classes => const Duration(minutes: 10),
        ReminderKind.reservations => const Duration(minutes: 30),
        ReminderKind.activities => const Duration(hours: 1),
        ReminderKind.exams => const Duration(hours: 1),
        ReminderKind.events => const Duration(minutes: 15),
        ReminderKind.todos => const Duration(hours: 3),
        ReminderKind.library => const Duration(days: 1),
        ReminderKind.balance || ReminderKind.power || ReminderKind.grades || ReminderKind.applications ||
        ReminderKind.homework || ReminderKind.courseware || ReminderKind.remi || ReminderKind.usage ||
        ReminderKind.hospital =>
          throw StateError('$name 不按时刻提醒，没有提前量'),
      };
}

abstract final class ReminderKeys {
  static String on(ReminderKind kind) => 'reminder.${kind.name}.on';
  static String lead(ReminderKind kind) => 'reminder.${kind.name}.lead';

  /// 阈值提醒发过没有，回升到阈值以上之前不再发。
  static String alerted(ReminderKind kind) => 'reminder.${kind.name}.alerted';

  /// 问过通知权限没有。问过一次（打开开关时，或登录后的那张面板）就不再主动问。
  static const permissionAsked = 'reminder.permissionAsked';

  /// 哪一天发过「需要重新登录」「需要完成身份验证」（形如 2026-11-30），一天只发一次。
  static const signInNoticed = 'reminder.signInNoticed';

  /// 上课期间不通知：对 App 发的全部通知（各类提醒与自动任务）都生效。
  static const quietInClass = 'reminder.quietInClass';

  /// 此前「上课期间不通知」只管自动任务、存在这里。打开设置时迁到 [quietInClass]，
  /// 见 [ReminderSettings.migrate]。
  static const legacyQuietInClass = 'tasks.quietInClass';

  /// 自动任务（Remi 建的任务）发不发通知。
  static const tasksOn = 'reminder.tasks.on';

  static final all = {
    for (final kind in ReminderKind.values) ...[on(kind), lead(kind), alerted(kind)],
    permissionAsked,
    signInNoticed,
    quietInClass,
    legacyQuietInClass,
    tasksOn,
  };
}

/// 此刻的提醒设置。
class ReminderSettings {
  const ReminderSettings(this._prefs);

  final SharedPreferencesWithCache _prefs;

  bool isOn(ReminderKind kind) => _prefs.getBool(ReminderKeys.on(kind)) ?? kind.initiallyOn;

  Duration lead(ReminderKind kind) {
    final minutes = _prefs.getInt(ReminderKeys.lead(kind));
    if (minutes == null) return kind.initialLead;
    final lead = Duration(minutes: minutes);
    if (!kind.leads.contains(lead)) {
      throw FormatException('存的${kind.name}提前量是 $minutes 分钟，不在可选的几档里');
    }
    return lead;
  }

  bool get permissionAsked => _prefs.getBool(ReminderKeys.permissionAsked) ?? false;

  /// 旧版存下的「上课期间不通知」：新键从没写过的话沿用旧值；旧键随即删掉。
  Future<void> migrate() async {
    final legacy = _prefs.getBool(ReminderKeys.legacyQuietInClass);
    if (legacy == null) return;
    if (!_prefs.containsKey(ReminderKeys.quietInClass)) await setQuietInClass(legacy);
    await _prefs.remove(ReminderKeys.legacyQuietInClass);
  }

  bool get quietInClass => _prefs.getBool(ReminderKeys.quietInClass) ?? true;

  Future<void> setQuietInClass(bool on) => _prefs.setBool(ReminderKeys.quietInClass, on);

  bool get tasksOn => _prefs.getBool(ReminderKeys.tasksOn) ?? true;

  Future<void> setTasksOn(bool on) => _prefs.setBool(ReminderKeys.tasksOn, on);

  bool alerted(ReminderKind kind) => _prefs.getBool(ReminderKeys.alerted(kind)) ?? false;

  Future<void> setOn(ReminderKind kind, bool on) => _prefs.setBool(ReminderKeys.on(kind), on);

  Future<void> setLead(ReminderKind kind, Duration lead) {
    if (!kind.leads.contains(lead)) throw ArgumentError('$lead 不是${kind.name}可选的提前量');
    return _prefs.setInt(ReminderKeys.lead(kind), lead.inMinutes);
  }

  String? get signInNoticed => _prefs.getString(ReminderKeys.signInNoticed);

  Future<void> setSignInNoticed(String day) => _prefs.setString(ReminderKeys.signInNoticed, day);

  Future<void> clearSignInNoticed() => _prefs.remove(ReminderKeys.signInNoticed);

  Future<void> setPermissionAsked() => _prefs.setBool(ReminderKeys.permissionAsked, true);

  Future<void> setAlerted(ReminderKind kind, bool alerted) =>
      _prefs.setBool(ReminderKeys.alerted(kind), alerted);

  /// 换身份、退出时：阈值记录是上一个人的卡与宿舍的。开关、提前量与「问过权限」是
  /// 这台手机的事，留着——通知权限被拒过，换个人登录也不该再追问。
  Future<void> forgetIdentity() async {
    for (final kind in ReminderKind.values) {
      await _prefs.remove(ReminderKeys.alerted(kind));
    }
    await _prefs.remove(ReminderKeys.signInNoticed);
  }
}
