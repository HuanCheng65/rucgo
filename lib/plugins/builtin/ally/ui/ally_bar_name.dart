import 'package:flutter/material.dart';

import '../../../../design/motion.dart';
import '../../../../design/tokens.dart';
import '../../../../ui/assistant/chat/chat_frame.dart' show ChatTitleLink;

/// 顶栏左上角的名字，点开是 Remi 设置。Remi 在页面上看得见时，名字前面不再放一个。
class AllyBarName extends StatelessWidget {
  const AllyBarName({
    super.key,
    required this.shown,
    required this.withRemi,
    required this.name,
    required this.remi,
    required this.link,
  });

  final bool shown;
  final bool withRemi;
  final String name;
  final Widget remi;
  final ({String label, VoidCallback onTap}) link;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.reduced(context) ? Duration.zero : Motion.enter;
    return ExcludeSemantics(
      excluding: !shown,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: duration,
          child: ChatTitleLink(
            link: link,
            child: SizedBox(
              height: 44,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TweenAnimationBuilder(
                    tween: Tween<double>(end: withRemi ? 1 : 0),
                    duration: duration,
                    curve: Motion.enterCurve,
                    // 收起时也排在原处：大 Remi 飞来时量得到落点。名字让开了才淡入，不压在字上。
                    builder: (context, t, child) => Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: t,
                      child: Opacity(opacity: const Interval(0.7, 1).transform(t.clamp(0, 1)), child: child),
                    ),
                    child: Padding(padding: const EdgeInsets.only(right: Gap.s), child: remi),
                  ),
                  Flexible(child: Text(name, style: context.type.barTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Icon(Icons.chevron_right_rounded, size: 20, color: context.colors.textSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
