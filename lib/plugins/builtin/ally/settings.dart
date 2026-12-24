/// Remi 主动说话的设置：主动程度、免打扰时段、感兴趣的内容。每日简报与变化提醒在
/// `proactive.dart`，关注哪些单位的通知用的是资讯订阅的那一份。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../capabilities/general/files.dart' show PluginData;
import '../../../state/plugins.dart' show pluginStorageProvider;
import '../../switches.dart';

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

/// Remi Ally 存在本机的东西：选择放在设置里，退出登录也留着；看到过什么是这个人的，放在文件里，退出时
/// 跟着各插件的文件一起清。
final allyDataProvider = Provider<PluginData>(
  (ref) => ref.watch(pluginStorageProvider).data(allyPluginId),
  name: 'allyData',
);

final proactiveProvider = NotifierProvider<ProactiveNotifier, ProactiveChoices>(ProactiveNotifier.new, name: 'proactive');

class ProactiveNotifier extends Notifier<ProactiveChoices> {
  static const _level = 'level', _quietFrom = 'quietFrom', _quietUntil = 'quietUntil', _interests = 'interests';

  late Future<void> _loaded;
  var _chosen = false;

  @override
  ProactiveChoices build() {
    _loaded = _load();
    return const ProactiveChoices();
  }

  /// 读出存着的以后的样子。
  Future<ProactiveChoices> ready() async {
    await _loaded;
    return state;
  }

  Future<void> _load() async {
    final saved = await ref.read(allyDataProvider).settings.all();
    // 还没读完用户就改了：以改的为准。
    if (_chosen || !ref.mounted || saved.isEmpty) return;
    final interests = saved[_interests] as List? ?? const [];
    state = ProactiveChoices(
      level: ProactiveLevel.values.asNameMap()[saved[_level]] ?? state.level,
      quietFrom: saved[_quietFrom] as int? ?? state.quietFrom,
      quietUntil: saved[_quietUntil] as int? ?? state.quietUntil,
      interests: {for (final i in ProactiveInterest.values) if (interests.contains(i.name)) i},
    );
  }

  Future<void> save(ProactiveChoices next) async {
    _chosen = true;
    state = next;
    final settings = ref.read(allyDataProvider).settings;
    await settings.set(_level, next.level.name);
    await settings.set(_quietFrom, next.quietFrom);
    await settings.set(_quietUntil, next.quietUntil);
    await settings.set(_interests, [for (final i in next.interests) i.name]);
  }
}
