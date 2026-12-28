import 'package:flutter/material.dart';

import '../../../../design/motion.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';

/// Remi 的自我介绍：一句话、会做的几件事、怎么找它。[text] 是存在对话里的那段。
class AllyIntro extends StatefulWidget {
  const AllyIntro({super.key, required this.text, required this.reveal});

  final String text;

  /// 刚说出来，一行一行出现；翻回来看时直接都在。
  final bool reveal;

  @override
  State<AllyIntro> createState() => _AllyIntroState();
}

class _AllyIntroState extends State<AllyIntro> {
  late final _reveal = widget.reveal;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final body = context.type.body.copyWith(color: c.textPrimary);
    final lines = [for (final l in widget.text.split('\n')) if (l.trim().isNotEmpty) l.trim()];
    var wait = 300;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset + Gap.xs, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, line) in lines.indexed)
            AllyRise(
              wait: Duration(milliseconds: _reveal ? (i == 0 ? wait : wait += line.startsWith('- ') ? 350 : 700) : -1),
              child: line.startsWith('- ')
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: Gap.s),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(_icon(l10n, line.substring(2)), size: 20, color: c.textSecondary),
                          ),
                          const SizedBox(width: Gap.m),
                          Expanded(child: Text(line.substring(2), style: body)),
                        ],
                      ),
                    )
                  : Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.m, bottom: i == 0 ? Gap.s : 0),
                      child: Text(line, style: body),
                    ),
            ),
        ],
      ),
    );
  }

  IconData _icon(L10n l10n, String line) => line == l10n.allyHelloBriefing
      ? Icons.wb_sunny_outlined
      : line == l10n.allyHelloChanges
      ? Icons.notifications_none_rounded
      : line == l10n.allyHelloNotices
      ? Icons.campaign_outlined
      : Icons.check_rounded;
}

/// 等 [wait] 以后往上浮现一小段；[wait] 为负时直接都在。
class AllyRise extends StatelessWidget {
  const AllyRise({super.key, required this.wait, required this.child});

  final Duration wait;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (wait.isNegative || Motion.reduced(context)) return child;
    final rise = Motion.reveal.inMilliseconds;
    final total = wait.inMilliseconds + rise;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(wait.inMilliseconds / total, 1, curve: Motion.enterCurve),
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}
