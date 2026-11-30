import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/repair/repair.dart';

/// 「线上报修」格子上的短名。
String repairKindName(L10n l10n, RepairKind kind) => switch (kind) {
      RepairKind.network => l10n.repairKindNetwork,
      RepairKind.card => l10n.repairKindCard,
      RepairKind.billing => l10n.repairKindBilling,
    };

/// 表单页、列表行与详情页上的表名。学校的表名（「网络问题咨询与报修」）太长，
/// 而且三张都叫「……咨询与报修」，放在一起分不出来。
String repairFormTitle(L10n l10n, RepairKind kind) => switch (kind) {
      RepairKind.network => l10n.repairFormNetwork,
      RepairKind.card => l10n.repairFormCard,
      RepairKind.billing => l10n.repairFormBilling,
    };

IconData repairKindIcon(RepairKind kind) => switch (kind) {
      RepairKind.network => Icons.wifi_rounded,
      RepairKind.card => Icons.credit_card_rounded,
      RepairKind.billing => Icons.speed_rounded,
    };

String repairStateLabel(L10n l10n, RepairState state) => switch (state) {
      RepairState.processing => l10n.repairStateProcessing,
      RepairState.done => l10n.repairStateDone,
      RepairState.returned => l10n.repairStateReturned,
      RepairState.canceled => l10n.repairStateCanceled,
    };

/// 还没办完的：报修页顶上那几张卡片。
bool repairOpen(RepairState state) => state == RepairState.processing || state == RepairState.returned;

/// 「已提交 15 小时」：不足一小时写分钟，不足一天写小时，再往后写天。
String repairWaited(L10n l10n, DateTime submitted, DateTime now) {
  final d = now.difference(submitted);
  if (d.inMinutes < 1) return l10n.repairJustSubmitted;
  if (d.inHours < 1) return l10n.repairWaitedMinutes(d.inMinutes);
  if (d.inDays < 1) return l10n.repairWaitedHours(d.inHours);
  return l10n.repairWaitedDays(d.inDays);
}

/// 描述栏上方的常用说法，按所选类型（学校选项的原值）给。对不上的类型不给。
List<String> repairPhrases(L10n l10n, RepairKind kind, String type) {
  final text = switch ((kind, type)) {
    (RepairKind.network, '有线网络') => l10n.repairPhrasesWired,
    (RepairKind.network, '无线网络') => l10n.repairPhrasesWireless,
    (RepairKind.card, '虚拟校园卡') => l10n.repairPhrasesVirtualCard,
    (RepairKind.card, '充值问题') => l10n.repairPhrasesTopUp,
    (RepairKind.card, '门禁通行') => l10n.repairPhrasesGate,
    (RepairKind.billing, '流量计费异常') => l10n.repairPhrasesBilling,
    (RepairKind.billing, '流量消耗异常') => l10n.repairPhrasesUsage,
    _ => null,
  };
  return text == null ? const [] : text.split('|');
}

/// 列表行尾的状态标签：小圆角色块，与 [RucBadge] 同一种形状。处理中用 warning、
/// 已办结用 positive，各取一层淡底；草稿、退回、取消用浅灰。
class RepairStateTag extends StatelessWidget {
  const RepairStateTag({super.key, required this.label, this.tone});

  final String label;

  /// 色调：null 是浅灰。
  final Color? tone;

  factory RepairStateTag.of(BuildContext context, RepairState state) {
    final c = context.colors;
    return RepairStateTag(
      label: repairStateLabel(L10n.of(context), state),
      tone: switch (state) {
        RepairState.processing => c.warning,
        RepairState.done => c.positive,
        RepairState.returned || RepairState.canceled => null,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tone = this.tone;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 3),
      decoration: ShapeDecoration(
        color: tone == null ? c.surfaceMuted : Color.alphaBlend(tone.withValues(alpha: 0.14), c.surface),
        shape: rucShape(Radii.mark),
      ),
      child: Text(label, style: context.type.badge.copyWith(color: tone ?? c.textSecondary)),
    );
  }
}

/// 处理中的小圆点：warning 色，外圈一道光慢慢散开，循环。说的是「这件事还在办」。
/// 减少动态效果时只是一个静止的圆点。
class RepairPulse extends StatefulWidget {
  const RepairPulse({super.key});

  @override
  State<RepairPulse> createState() => _RepairPulseState();
}

class _RepairPulseState extends State<RepairPulse> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: const Duration(seconds: 2));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.colors.warning;
    return SizedBox.square(
      dimension: 16,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeOut.transform(_controller.value);
          return Stack(
            alignment: Alignment.center,
            children: [
              if (_controller.isAnimating)
                Container(
                  width: 8 + 8 * t,
                  height: 8 + 8 * t,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: color.withValues(alpha: 0.45 * (1 - t)),
                  ),
                ),
              Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
            ],
          );
        },
      ),
    );
  }
}
