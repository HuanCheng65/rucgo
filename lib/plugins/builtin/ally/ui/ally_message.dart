import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/tools/format.dart' show hm;
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../ui/assistant/remi.dart';
import '../settings.dart';
import '../welcome.dart';
import 'ally_intro.dart';

/// Remi Ally 主动说的几种：自我介绍照自己的样子画，简报与变化提醒上面写是什么、几点说的。
class AllyMessage extends ConsumerWidget {
  const AllyMessage({super.key, required this.reply, required this.original});

  final ReplyTurn reply;
  final Widget original;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    if (reply.source == welcomeSource) {
      return AllyIntro(text: reply.text, reveal: ref.read(allyWelcomeProvider).stage == WelcomeStage.looking);
    }
    final name = switch (reply.source) {
      briefingSource => l10n.proactiveBriefing,
      changesSource => l10n.proactiveChanges,
      _ => null,
    };
    if (name == null) return original;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset + Gap.xs, Gap.s),
          child: Row(
            children: [
              const Remi(size: 18, mood: RemiMood.done),
              const SizedBox(width: Gap.s),
              Text(
                [name, if (reply.started case final at?) hm(at)].join(' '),
                style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
              ),
            ],
          ),
        ),
        original,
      ],
    );
  }
}
