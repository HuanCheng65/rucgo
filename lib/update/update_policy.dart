import 'package:shared_preferences/shared_preferences.dart';

import 'manifest.dart';

/// 检查更新存的键。要并进 `SettingKeys.all`。
abstract final class UpdateKeys {
  /// 哪一天静默检查成功过（形如 2026-11-30），一天只静默查一次。
  static const lastCheck = 'update.lastCheck';

  /// 用户点过「稍后」的那一版的版本号。比它新的照样提示。
  static const snoozed = 'update.snoozed';

  /// 接收测试版更新，默认关。
  static const beta = 'update.beta';

  static const all = {lastCheck, snoozed, beta};
}

/// 什么时候静默检查、查到了要不要提示。手动检查不经过这里。
class UpdatePolicy {
  UpdatePolicy(this._prefs, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final SharedPreferencesWithCache _prefs;
  final DateTime Function() _now;

  /// 今天（本地时间）还没静默检查成功过。
  bool get dueToday => _prefs.getString(UpdateKeys.lastCheck) != _day(_now());

  /// 记下今天已经查过。只在检查成功后调用：没网时下一次进前台再试。
  Future<void> recordChecked() => _prefs.setString(UpdateKeys.lastCheck, _day(_now()));

  /// 检查时要不要带上测试版。
  bool get beta => _prefs.getBool(UpdateKeys.beta) ?? false;

  /// 换了渠道，今天查过的不算数，清掉重查。
  Future<void> setBeta(bool value) async {
    await _prefs.setBool(UpdateKeys.beta, value);
    await _prefs.remove(UpdateKeys.lastCheck);
  }

  /// 静默检查查到 [info] 后，要不要告诉用户。
  ///
  /// 不比当前新的不提示；被「稍后」过的那一版（及更旧的）不提示；但当前版本已
  /// 低于 `minSupported` 时，不管「稍后」过没有都提示。
  bool shouldAnnounce(UpdateInfo info, {required int installedCode}) {
    if (info.versionCode <= installedCode) return false;
    if (isForced(info, installedCode: installedCode)) return true;
    final snoozed = _prefs.getInt(UpdateKeys.snoozed);
    return snoozed == null || info.versionCode > snoozed;
  }

  /// 当前版本已低于 [info] 给的最低可用版本。
  static bool isForced(UpdateInfo info, {required int installedCode}) {
    final min = info.minSupportedCode;
    return min != null && installedCode < min;
  }

  /// 用户对 [info] 点了「稍后」。
  Future<void> snooze(UpdateInfo info) => _prefs.setInt(UpdateKeys.snoozed, info.versionCode);

  static String _day(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
}
