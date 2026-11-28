import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';

/// 用水码：淋浴与开水机通用的六位数，当天有效。
///
/// 今天申请过就直接亮出那个码；没申请过，一个按钮申请。网页上要先点进页面、再点
/// 「一键预约」、再读弹窗，这里压成一步。
class WaterCodeSheet extends StatefulWidget {
  const WaterCodeSheet({super.key, required this.app});

  final AppContext app;

  static Future<void> open(BuildContext context, AppContext app) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.colors.surface,
        builder: (_) => WaterCodeSheet(app: app),
      );

  @override
  State<WaterCodeSheet> createState() => _WaterCodeSheetState();
}

class _WaterCodeSheetState extends State<WaterCodeSheet> {
  Loadable<WaterCode?> _code = const Loading();
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _code = const Loading());
    final next =
        await loadInto(() => widget.app.smartcard.waterCode(DateTime.now()));
    if (mounted) setState(() => _code = next);
  }

  Future<void> _apply() async {
    setState(() => _applying = true);
    final now = DateTime.now();
    final result = await loadInto(() async {
      final code = await widget.app.smartcard.applyWaterCode(now);
      return WaterCode(code: code, issuedAt: now, used: false);
    });
    if (!mounted) return;
    setState(() {
      _applying = false;
      _code = result;
    });
  }

  Future<void> _signIn(NeedsLogin<WaterCode?> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.cardWaterCode,
                style: t.pageTitle.copyWith(fontSize: 24)),
            const SizedBox(height: Gap.xl),
            switch (_code) {
              Loading() => RucMessage.loading(),
              NeedsLogin() && final state => RucNeedsLogin(
                  system: state.system, onSignIn: () => _signIn(state)),
              Failed(error: final error) => RucFailure(error: error, onRetry: _load),
              Ready(value: final WaterCode code) => _Code(code: code),
              Ready(value: null) => RucPillButton(
                  label: l10n.waterApply,
                  icon: Icons.water_drop_outlined,
                  primary: true,
                  busy: _applying,
                  onPressed: _apply,
                ),
            },
            const SizedBox(height: Gap.xl),
            _DeviceSteps(l10n: l10n, color: c.textSecondary),
          ],
        ),
      ),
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
      decoration: BoxDecoration(
        color: c.water.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Column(
        children: [
          Semantics(
            label: code.code.split('').join(' '),
            excludeSemantics: true,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final digit in code.code.split(''))
                  Container(
                    width: 44,
                    height: 60,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(digit,
                        style: t.figureL.copyWith(fontSize: 32, color: c.water)),
                  ),
              ],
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
    final style = context.type.body.copyWith(color: color, fontSize: 14);
    Widget key(String label, Color bg) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
              color: bg, borderRadius: BorderRadius.circular(9)),
          child: Text(label,
              style: style.copyWith(
                  color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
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
