/// 磁贴自己的设置。
///
/// 设置跟着每一块走，不跟着种类：同一种磁贴放两块可以各配各的。每种磁贴在
/// [TileSpec.options] 里声明自己有哪些选项；内容、轻重、「此刻」读的是同一份
/// [TileConfig]，改了阈值，变色跟着变。
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/academic.dart';
import '../../../state/today_tiles.dart';
import '../../../systems/sports/traffic.dart';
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

/// 几项里选一项，但有哪几项要现查（如有哪些教学楼）。存的是所选那项的编号。
class TileDynamicChoice extends TileOption {
  const TileDynamicChoice({
    required super.id,
    required super.label,
    super.hint,
    required this.initial,
    required this.initialLabel,
    required this.choices,
  });

  /// 不选具体哪项时存的值，如「全部」。
  final String initial;
  final String Function(L10n) initialLabel;

  /// 可选的几项：编号与名字。
  final AsyncValue<List<(String, String)>> Function(WidgetRef ref) choices;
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

  /// 现查的选项存的值。所选的那项现在还在不在，由用它的地方去对。
  String pick(TileDynamicChoice option) => switch (values[option.id]) {
        null => option.initial,
        final String v => v,
        final v => throw FormatException('磁贴设置 ${option.id} 存的是「$v」，不是一项的编号'),
      };

  /// 当作缓存键的一部分：设置变了，磁贴内容要重新画。
  String get signature => jsonEncode(values);
}

/// 「哪一块、哪一层」此刻的设置。存储在 [TileConfigNotifier]，这里换成带默认值的样子。
extension TileConfigOf on TileConfigNotifier {
  TileConfig of(String slotKey, String member) => TileConfig(valuesOf(slotKey, member));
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

/// 场馆人流：主看哪个场地。默认健身房，人最多、最常有人问。
final trafficSiteOption = TileChoice(
  id: 'site',
  label: (l10n) => l10n.tileOptTrafficSite,
  values: [for (final s in trafficSites) '${s.id}'],
  initial: '${trafficSites.first.id}',
  describe: (l10n, v) => trafficSites.firstWhere((s) => '${s.id}' == v).name,
);

/// 空闲教室：只看一栋楼。默认看全部。
final buildingOption = TileDynamicChoice(
  id: 'building',
  label: (l10n) => l10n.tileOptBuilding,
  initial: 'all',
  initialLabel: (l10n) => l10n.tileOptAllBuildings,
  choices: (ref) => ref
      .watch(teachingBuildingsProvider)
      .whenData((list) => [for (final b in list) (b.id, b.name)]),
);
