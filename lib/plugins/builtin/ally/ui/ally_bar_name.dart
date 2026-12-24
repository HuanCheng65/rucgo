import 'package:flutter/material.dart';

import '../../../../design/motion.dart';
import '../../../../design/tokens.dart';

/// 隔久了的那一屏上，顶栏里的名字：大 Remi 还看得见时不写。
class AllyBarName extends StatelessWidget {
  const AllyBarName({super.key, required this.shown, required this.name, required this.remi});

  final bool shown;
  final String name;
  final Widget remi;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        excluding: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: Motion.reduced(context) ? Duration.zero : Motion.enter,
          child: Row(
            children: [
              remi,
              const SizedBox(width: Gap.s),
              Flexible(child: Text(name, style: context.type.barTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      );
}
