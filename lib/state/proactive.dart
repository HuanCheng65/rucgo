/// Remi 主动说话的设置：主动程度、免打扰时段、感兴趣的内容。每日简报与变化提醒在
/// `plugins/builtin/one_chat/proactive.dart`，关注哪些单位的通知用的是资讯订阅的那一份。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../plugins/switches.dart';
import 'dependencies.dart';

/// 放进对话时写的来源，界面据此写出这一条是什么（见 `Conversations.post`）。
const briefingSource = 'builtin.one_chat.briefing';
const changesSource = 'builtin.one_chat.changes';

/// 单独办的事（自动任务、做应用）有了结果，见 `Reports`。
const childSource = 'builtin.one_chat.child';

/// 第一次见面：自我介绍，与接下来几天的安排。
const welcomeSource = 'builtin.one_chat.welcome';
const weekSource = 'builtin.one_chat.week';

/// 隔多久算隔久了：对话另起一段，再打开时停在新的一屏。查到过的余额、空位这时多半已经变了。
const allyGap = Duration(hours: 4);

/// Remi Ally 这个插件的编号。
const allyPluginId = 'builtin.one_chat';

/// Remi Ally 开着没有。
final allyOnProvider = Provider<bool>((ref) {
  PluginSwitches.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => PluginSwitches.changes.removeListener(ref.invalidateSelf));
  return PluginSwitches.isOn(allyPluginId, byDefault: false);
}, name: 'allyOn');

abstract final class ProactiveKeys {
  static const level = 'proactive.level';
  static const quietFrom = 'proactive.quiet.from';
  static const quietUntil = 'proactive.quiet.until';
  static const interests = 'proactive.interests';

  /// 上次看到的样子，见 `Snapshot`。
  static const snapshot = 'proactive.snapshot';

  /// 哪一天发过几条变化提醒，形如「2026-12-23 1」。
  static const told = 'proactive.changes.told';

  /// 看过哪些学校通知与活动，见 `Seen`。
  static const seen = 'proactive.seen';

  /// 哪几段时间启用着 Remi Ally，见 `AllyChats`。
  static const spans = 'proactive.spans';

  /// 上次看着对话是什么时候，见 `AllyLooked`。
  static const looked = 'proactive.looked';

  static const all = {level, quietFrom, quietUntil, interests, snapshot, told, seen, spans, looked};
}

/// 主动程度。
enum ProactiveLevel {
  /// 只在必须马上知道时说，没有每日简报。
  less,

  /// 每日简报，与要紧的变化。
  medium,

  /// 简报里多说几样感兴趣的内容。
  more,
}

/// 感兴趣的内容。[prompt] 是告诉 Remi 的说法，界面上的名字在界面那边。
enum ProactiveInterest {
  scholarship('奖学金与资助'),
  contest('学科竞赛'),
  lecture('讲座'),
  career('实习与就业'),
  exchange('交流项目'),
  volunteer('志愿服务'),
  culture('文体活动'),
  research('科研项目'),
  policy('形势与政策'),
  credits('有素拓积分的活动');

  const ProactiveInterest(this.prompt);

  final String prompt;
}

@immutable
class ProactiveChoices {
  const ProactiveChoices({
    this.level = ProactiveLevel.medium,
    this.quietFrom = 22,
    this.quietUntil = 7,
    this.interests = const {},
  });

  final ProactiveLevel level;

  /// 免打扰从几点到几点（0 到 23）。两个相同就是没有免打扰时段。
  final int quietFrom;
  final int quietUntil;

  final Set<ProactiveInterest> interests;

  bool quietAt(DateTime at) => quietFrom <= quietUntil
      ? at.hour >= quietFrom && at.hour < quietUntil
      : at.hour >= quietFrom || at.hour < quietUntil;

  /// [at] 在免打扰时段里就推到结束的时候。
  DateTime outOfQuiet(DateTime at) => !quietAt(at)
      ? at
      : DateTime(at.year, at.month, at.day + (at.hour < quietUntil ? 0 : 1), quietUntil);

  ProactiveChoices copyWith({
    ProactiveLevel? level,
    int? quietFrom,
    int? quietUntil,
    Set<ProactiveInterest>? interests,
  }) => ProactiveChoices(
    level: level ?? this.level,
    quietFrom: quietFrom ?? this.quietFrom,
    quietUntil: quietUntil ?? this.quietUntil,
    interests: interests ?? this.interests,
  );
}

final proactiveProvider = NotifierProvider<ProactiveNotifier, ProactiveChoices>(ProactiveNotifier.new, name: 'proactive');

class ProactiveNotifier extends Notifier<ProactiveChoices> {
  @override
  ProactiveChoices build() {
    final prefs = ref.watch(preferencesProvider);
    const byDefault = ProactiveChoices();
    final interests = prefs.getStringList(ProactiveKeys.interests) ?? const [];
    return ProactiveChoices(
      level: ProactiveLevel.values.asNameMap()[prefs.getString(ProactiveKeys.level)] ?? byDefault.level,
      quietFrom: prefs.getInt(ProactiveKeys.quietFrom) ?? byDefault.quietFrom,
      quietUntil: prefs.getInt(ProactiveKeys.quietUntil) ?? byDefault.quietUntil,
      interests: {for (final i in ProactiveInterest.values) if (interests.contains(i.name)) i},
    );
  }

  Future<void> save(ProactiveChoices next) async {
    state = next;
    final prefs = ref.read(preferencesProvider);
    await prefs.setString(ProactiveKeys.level, next.level.name);
    await prefs.setInt(ProactiveKeys.quietFrom, next.quietFrom);
    await prefs.setInt(ProactiveKeys.quietUntil, next.quietUntil);
    await prefs.setStringList(ProactiveKeys.interests, [for (final i in next.interests) i.name]);
  }
}

/// 换身份、退出时：看到过的安排是上一个人的。设置留着。
Future<void> forgetProactive(SharedPreferencesWithCache prefs) async {
  await prefs.remove(ProactiveKeys.snapshot);
  await prefs.remove(ProactiveKeys.told);
  await prefs.remove(ProactiveKeys.seen);
}
