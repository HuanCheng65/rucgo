import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/sse.dart' show LlmError;
import '../../../../design/motion_kit.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../net/http_client.dart' show SessionExpired, isOffline;
import '../../../../state/assistant.dart' show assistantClockProvider;
import '../../../../ui/assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../../../../ui/assistant/chat/chat_reply.dart' show ChatOption;
import '../../../triggers.dart' show BackgroundBudgetSpent;
import '../briefing_status.dart';

/// 今天的简报没写成时写什么：原因，与怎样才会补上。
String briefingFailure(L10n l10n, Object error) => switch (error) {
      LlmError(unpaid: true) => l10n.briefingUnpaid,
      LlmError(:final message) => l10n.briefingModelFailed(message),
      SessionExpired() => l10n.briefingSignIn,
      BackgroundBudgetSpent() => l10n.briefingBudget,
      _ when isOffline(error) => l10n.briefingOffline,
      _ => l10n.briefingFailed,
    };

/// 隔久了再打开的那一屏，那句话下面的一行：今天的简报正在写，或为什么没写成。
class BriefingNote extends ConsumerWidget {
  const BriefingNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(briefingStatusProvider);
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final now = ref.read(assistantClockProvider)();
    final child = switch (status) {
      null => const SizedBox(key: ValueKey('none'), width: double.infinity),
      _ when !now.isBefore(status.until) => const SizedBox(key: ValueKey('none'), width: double.infinity),
      (error: null, until: _) => RucShimmerText(
          l10n.briefingWriting,
          key: const ValueKey('writing'),
          style: t.body,
          base: c.textTertiary,
          highlight: c.textPrimary,
        ),
      (:final error?, until: _) => Column(
          key: ValueKey(error),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(briefingFailure(l10n, error), style: t.body.copyWith(color: c.textSecondary)),
            if (error is LlmError) ...[
              const SizedBox(height: Gap.l),
              ChatOption(label: l10n.briefingModelSettings, height: 44, onTap: () => ModelSettingsPage.open(context)),
            ],
          ],
        ),
    };
    return Semantics(liveRegion: true, child: RucSwitcher(alignment: Alignment.topLeft, child: child));
  }
}
