import 'package:flutter/material.dart';

import '../../../../design/motion.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/page.dart';
import '../../../../design/tokens.dart';
import 'briefing_note.dart';
import 'day_break.dart';
import 'ally_intro.dart' show AllyRise;

/// 隔久了再打开时的那一屏，接在以前的对话下面，往上翻就是。从屏幕顶上占到输入框，以前的一点都不露。
class AllyBackView extends StatelessWidget {
  const AllyBackView({
    super.key,
    required this.now,
    required this.newDay,
    required this.text,
    required this.leaving,
    required this.remi,
  });

  static const remiSize = 88.0;

  final DateTime now;

  /// 今天还没有说过话，上面写「今天」。
  final bool newDay;

  /// 那句话，还没取到时为空。
  final String? text;

  /// 问出一句了：那句话淡出，Remi 飞进标题。
  final bool leaving;

  /// 大 Remi，飞走时为空。
  final Widget? remi;

  /// 上面让出顶栏与它下面那段渐隐。
  static double topOf(BuildContext context) => MediaQuery.paddingOf(context).top + barHeight + Gap.xl;

  /// 从屏幕顶上到底部那几样有多高。
  static double heightOf(BuildContext context, {required double bottom}) => MediaQuery.sizeOf(context).height - bottom;

  @override
  Widget build(BuildContext context) {
    final height = heightOf(context, bottom: MediaQuery.paddingOf(context).bottom);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: topOf(context)),
          if (newDay) PauseLabel(pause: (at: now, newDay: true), now: now),
          SizedBox(height: (height * 0.1).clamp(Gap.s, 72)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(dimension: remiSize, child: remi),
                const SizedBox(height: Gap.xl),
                AnimatedOpacity(
                  opacity: leaving ? 0 : 1,
                  duration: Motion.of(context, Motion.exit),
                  curve: Motion.exitCurve,
                  child: RucSwitcher(
                    alignment: Alignment.topLeft,
                    child: text == null
                        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
                        : AllyRise(
                            key: ValueKey(text),
                            wait: const Duration(milliseconds: 120),
                            child: Text(text!, style: context.type.heading.copyWith(height: 1.5)),
                          ),
                  ),
                ),
                const SizedBox(height: Gap.xl),
                AnimatedOpacity(
                  opacity: leaving ? 0 : 1,
                  duration: Motion.of(context, Motion.exit),
                  curve: Motion.exitCurve,
                  child: const BriefingNote(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
