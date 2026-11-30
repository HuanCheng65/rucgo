/// 余额、电量提醒的阈值。阈值只在「今天」页的磁贴里设，提醒页只有开关。
library;

import '../state/today_tiles.dart';
import '../ui/today/tiles/tile_options.dart';

/// 页面上放的某种磁贴各自设的阈值，取较高的那个：放了两块时，哪一块先报低就该提醒。
///
/// 没放这种磁贴时用磁贴的默认值，与「此刻」替没放的磁贴说话时一致。放了、但每一块都
/// 选了「关闭提醒」，就是用户不要这项提醒：返回 null。
String? _threshold(
  List<TileSlot> slots,
  Map<String, Map<String, Object>> configs,
  String tile,
  TileChoice option,
) {
  final chosen = [
    for (final slot in slots)
      for (final member in slot.members)
        if (member == tile)
          TileConfig(configs[tileInstance(slot.key, member)] ?? const {}).choice(option),
  ];
  if (chosen.isEmpty) return option.initial;
  final set = [for (final v in chosen) if (v != 'off') num.parse(v)];
  if (set.isEmpty) return null;
  return set.reduce((a, b) => a > b ? a : b).toString();
}

/// 余额低于多少分提醒。
int? balanceThreshold(List<TileSlot> slots, Map<String, Map<String, Object>> configs) =>
    switch (_threshold(slots, configs, 'balance', balanceAlertOption)) {
      null => null,
      final v => int.parse(v),
    };

/// 电量低于多少度提醒。
double? powerThreshold(List<TileSlot> slots, Map<String, Map<String, Object>> configs) =>
    switch (_threshold(slots, configs, 'power', powerAlertOption)) {
      null => null,
      final v => double.parse(v),
    };
