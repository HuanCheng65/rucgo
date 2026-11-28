/// 磁贴自己的设置。
///
/// 设置跟着每一块走，不跟着种类：同一种磁贴放两块可以各配各的。每种磁贴在
/// [TileSpec.options] 里声明自己有哪些选项；内容、轻重、一览读的是同一份
/// [TileConfig]，改了阈值，变色跟着变。
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../l10n/l10n.dart';
import '../../../state/dependencies.dart';
import '../../../state/today_tiles.dart' show todayTileConfigKey;
import '../../card/card_format.dart';

/// 一个选项：开关，或者几档里选一档。
sealed class TileOption {
  const TileOption({required this.id, required this.label, this.hint});

  /// 存进设置里的名字。
  final String id;
  final String Function(L10n) label;

  /// 选项下面那行小字，说清开了会怎样。
  final String Function(L10n)? hint;
}

class TileSwitch extends TileOption {
  const TileSwitch({required super.id, required super.label, super.hint, required this.initial});

  final bool initial;
}

class TileChoice extends TileOption {
  const TileChoice({
    required super.id,
    required super.label,
    super.hint,
    required this.values,
    required this.initial,
    required this.describe,
  });

  /// 可选的几档，存的是其中一个值。
  final List<String> values;
  final String initial;
  final String Function(L10n, String value) describe;
}

/// 一块磁贴（叠放里的一层）此刻的设置。没设过的选项取默认值。
class TileConfig {
  const TileConfig(this.values);

  static const none = TileConfig({});

  final Map<String, Object> values;

  bool flag(TileSwitch option) => switch (values[option.id]) {
        null => option.initial,
        final bool v => v,
        final v => throw FormatException('磁贴设置 ${option.id} 存的是「$v」，不是开关'),
      };

  String choice(TileChoice option) => switch (values[option.id]) {
        null => option.initial,
        final String v when option.values.contains(v) => v,
        final v => throw FormatException('磁贴设置 ${option.id} 存的是「$v」，不在可选的几档里'),
      };

  /// 当作缓存键的一部分：设置变了，磁贴内容要重新画。
  String get signature => jsonEncode(values);
}

/// 这一层的设置，由网格给出。
class TileConfigScope extends InheritedWidget {
  const TileConfigScope({super.key, required this.config, required super.child});

  final TileConfig config;

  static TileConfig of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<TileConfigScope>();
    if (scope == null) throw StateError('磁贴要放在网格（TileBoard）里，网格给出它的设置');
    return scope.config;
  }

  @override
  bool updateShouldNotify(TileConfigScope old) => config.signature != old.config.signature;
}

/// 一块磁贴在设置里的名字：哪一块、哪一层。
String tileInstance(String slotKey, String member) => '$slotKey|$member';

/// 所有磁贴的设置：「哪一块|哪一层」→ 选项 → 值。没设过的块不在里面。
class TileConfigNotifier extends Notifier<Map<String, Map<String, Object>>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  Map<String, Map<String, Object>> build() {
    final saved = ref.watch(preferencesProvider).getString(todayTileConfigKey);
    if (saved == null) return const {};
    final map = jsonDecode(saved);
    if (map is! Map<String, dynamic>) throw FormatException('存的磁贴设置不是对象：$saved');
    return {
      for (final MapEntry(:key, :value) in map.entries)
        key: switch (value) {
          final Map<String, dynamic> m => m.map((k, v) => MapEntry(k, v as Object)),
          _ => throw FormatException('存的磁贴设置「$key」不是对象：$value'),
        },
    };
  }

  TileConfig of(String slotKey, String member) =>
      TileConfig(state[tileInstance(slotKey, member)] ?? const {});

  Future<void> set(String slotKey, String member, String option, Object value) async {
    final key = tileInstance(slotKey, member);
    state = {
      ...state,
      key: {...?state[key], option: value},
    };
    await _prefs.setString(todayTileConfigKey, jsonEncode(state));
  }
}

final tileConfigProvider =
    NotifierProvider<TileConfigNotifier, Map<String, Map<String, Object>>>(
  TileConfigNotifier.new,
  name: 'tileConfig',
);

// ---------------------------------------------------------------------------
// 各磁贴的选项
// ---------------------------------------------------------------------------

/// 新成绩：分数写不写在「今天」页上。默认不写，「今天」页常被旁人看到。
final showScoresOption = TileSwitch(
  id: 'showScores',
  label: (l10n) => l10n.tileOptShowScores,
  hint: (l10n) => l10n.tileOptShowScoresHint,
  initial: false,
);

/// 最近消费：充值算不算进去。
final includeTopUpsOption = TileSwitch(
  id: 'includeTopUps',
  label: (l10n) => l10n.tileOptIncludeTopUps,
  initial: false,
);

/// 通知：只列未读的。
final unreadOnlyOption = TileSwitch(
  id: 'unreadOnly',
  label: (l10n) => l10n.tileOptUnreadOnly,
  initial: false,
);

/// 电量低于多少度提醒；低于一半算紧急。`off` 不提醒。
final powerAlertOption = TileChoice(
  id: 'alertBelow',
  label: (l10n) => l10n.tileOptAlertBelow,
  hint: (l10n) => l10n.tileOptAlertHint,
  values: const ['5', '10', '20', 'off'],
  initial: '10',
  describe: (l10n, v) => v == 'off' ? l10n.tileOptNoAlert : l10n.tileOptKwh(v),
);

/// 余额低于多少提醒（单位分）；低于一半算紧急。`off` 不提醒。
final balanceAlertOption = TileChoice(
  id: 'alertBelow',
  label: (l10n) => l10n.tileOptAlertBelow,
  hint: (l10n) => l10n.tileOptAlertHint,
  values: const ['1000', '2000', '5000', 'off'],
  initial: '2000',
  describe: (l10n, v) => v == 'off' ? l10n.tileOptNoAlert : yuan(int.parse(v)),
);

/// 周次：倒计时到哪个节点。
final countdownOption = TileChoice(
  id: 'countdown',
  label: (l10n) => l10n.tileOptCountdown,
  values: const ['next', 'exams', 'vacation'],
  initial: 'next',
  describe: (l10n, v) => switch (v) {
    'exams' => l10n.tileOptCountdownExams,
    'vacation' => l10n.tileOptCountdownVacation,
    _ => l10n.tileOptCountdownNext,
  },
);
