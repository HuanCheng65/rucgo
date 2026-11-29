/// 后台取数最近一次的结果，存在设置里，调试页上显示。
///
/// 后台没有界面，出了错用户看不见；这一条记录是它唯一看得见的地方。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 一次取数怎么结束的。
enum RefreshOutcome {
  /// 全部取到了。
  done,

  /// 0–6 点，不打扰。
  night,

  /// 没登录（退出了，或从没登录过）。
  signedOut,

  /// 前台还没存过 User-Agent：装上之后一次都没打开过。
  noUserAgent,

  /// App 开着，交给前台去取。
  handedOff,

  /// 取到一半 App 被打开了，让给前台。
  yielded,

  /// 连不上学校的服务器。
  offline,

  /// 登录失效。
  signInNeeded,

  /// 统一身份认证要求二次验证。
  verificationNeeded,

  /// 没见过的错误，[RefreshRecord.error] 里是原文。
  failed,
}

const _lastRunKey = 'background.lastRun';

/// 设置存储的名单里要有的键，见 SettingKeys.all。
const backgroundKeys = {_lastRunKey};

class RefreshRecord {
  const RefreshRecord(this.at, this.outcome, [this.error]);

  final DateTime at;
  final RefreshOutcome outcome;
  final String? error;

  static RefreshRecord? read(SharedPreferencesWithCache prefs) {
    final saved = prefs.getString(_lastRunKey);
    if (saved == null) return null;
    final map = jsonDecode(saved) as Map<String, dynamic>;
    return RefreshRecord(
      DateTime.fromMillisecondsSinceEpoch(map['at'] as int),
      RefreshOutcome.values.byName(map['outcome'] as String),
      map['error'] as String?,
    );
  }

  Future<void> write(SharedPreferencesWithCache prefs) => prefs.setString(
        _lastRunKey,
        jsonEncode({
          'at': at.millisecondsSinceEpoch,
          'outcome': outcome.name,
          if (error != null) 'error': error,
        }),
      );
}
