import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../failure.dart';

/// 用水码：淋浴与开水机通用的六位数，当天有效。
///
/// 今天申请过就直接亮出那个码；没申请过，一个按钮申请。网页上要先点进页面、再点
/// 「一键预约」、再读弹窗，这里压成一步。
///
/// 码在机器上一用就变「已使用」，所以每次打开都现取，见 [waterCodeProvider]。
class WaterCodeSheet extends ConsumerStatefulWidget {
  const WaterCodeSheet({super.key});

  static Future<void> open(BuildContext context) => showRucSheet<void>(
        context: context,
        builder: (_) => const WaterCodeSheet(),
      );

  @override
  ConsumerState<WaterCodeSheet> createState() => _WaterCodeSheetState();
}

class _WaterCodeSheetState extends ConsumerState<WaterCodeSheet> {
  /// 申请那一下的结果。没点过为 null；失败了就显示失败，不退回申请按钮。
  AsyncValue<void>? _applied;

  @override
  void initState() {
    super.initState();
    // 申请时会话失效、在别处登录回来之后，这里要退回申请前的样子，别一直停在
    // 「需要登录」上。
    ref.listenManual(signInEpochProvider, (_, _) {
      if (mounted) setState(() => _applied = null);
    });
  }

  Future<void> _apply() async {
    setState(() => _applied = const AsyncLoading());
    final repo = ref.read(smartcardRepositoryProvider);
    final result =
        await AsyncValue.guard(() => repo.applyWaterCode(DateTime.now()));
    if (!mounted) return;
    setState(() => _applied = result);
    // 申请到的码就在当天的记录里，重取一次亮出来。
    if (result is AsyncData) ref.invalidate(waterCodeProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final applied = _applied;
    final water = ref.watch(waterCodeProvider);

    return RucSheetFrame(
      title: l10n.cardWaterCode,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.s, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 按钮、码、出错在同一个位置换。高度由面板自己过渡，见 [RucSheetFrame]。
              RucSwitcher(
                child: switch (applied) {
                  AsyncError() => RucAsync<void>(
                      key: const ValueKey(#refused),
                      value: applied,
                      onRetry: _apply,
                      data: (_) => const SizedBox.shrink(),
                    ),
                  // 申请成功了，重取回来的当天记录里却没有码：两个接口对不上，直说。
                  AsyncData() when !water.isLoading && water.value == null && !water.hasError => RucFailure(
                      key: const ValueKey(#missing),
                      error: StateError('申请用水码成功，但当天记录里没有这个码'),
                      onRetry: () => ref.invalidate(waterCodeProvider)),
                  _ => RucAsync(
                      key: const ValueKey(#code),
                      value: water,
                      onRetry: () => ref.invalidate(waterCodeProvider),
                      data: (code) => RucSwitcher(
                        child: code == null
                            ? RucButton(
                                label: l10n.waterApply,
                                icon: Icons.water_drop_rounded,
                                primary: true,
                                // 申请成功后到重取回来之前，这里仍是旧的「没有码」；
                                // 保持转圈，免得被再点一次、多申请一个。
                                busy: applied != null,
                                onPressed: _apply,
                              )
                            : _Code(code: code),
                      ),
                    ),
                },
              ),
              const SizedBox(height: Gap.xl),
              _DeviceSteps(l10n: l10n, color: c.textSecondary),
            ],
          ),
        ),
      ],
    );
  }
}

class _Code extends StatelessWidget {
  const _Code({required this.code});

  final WaterCode code;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Gap.xl + 2),
      decoration: ShapeDecoration(
        color: c.water.withValues(alpha: 0.12),
        shape: rucShape(Radii.card),
      ),
      child: Column(
        children: [
          Semantics(
            label: code.code.split('').join(' '),
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.m),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 312),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: Gap.s,
                  children: [
                    for (final digit in code.code.split(''))
                      Expanded(
                        child: Container(
                          height: 60,
                          alignment: Alignment.center,
                          decoration: ShapeDecoration(
                            color: c.surface,
                            shape: rucShape(Radii.control),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(digit,
                                style: t.figureL.copyWith(color: c.water)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: Gap.m + 2),
          Text(code.used ? l10n.waterUsed : l10n.waterValidToday,
              style: t.body.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}

/// 设备上怎么用：确认 → 输入 → 用完按取消。
///
/// 两个键画成设备上真实的颜色（蓝的确认、橙的取消），照着按就行，不必读说明。
class _DeviceSteps extends StatelessWidget {
  const _DeviceSteps({required this.l10n, required this.color});

  final L10n l10n;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = context.type.rowMeta.copyWith(color: color);
    Widget key(String label, Color bg) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: ShapeDecoration(color: bg, shape: rucShape(Radii.inner)),
          child: Text(label,
              style: context.type.button.copyWith(
                  color: Colors.white, fontSize: 13)),
        );
    final arrow = Icon(Icons.chevron_right_rounded, size: 18, color: color);

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        key(l10n.waterKeyConfirm, const Color(0xFF2D8FD6)),
        arrow,
        Text(l10n.waterEnterCode, style: style),
        arrow,
        Text(l10n.waterWhenDone, style: style),
        key(l10n.waterKeyCancel, const Color(0xFFE08A2E)),
      ],
    );
  }
}
