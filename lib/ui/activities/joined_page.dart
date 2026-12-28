import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';
import 'activities_page.dart';

/// 我参与的活动：还没结束的从近到远排在前，参加过的从近到远排在后。
class JoinedActivitiesPage extends ConsumerWidget {
  const JoinedActivitiesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final now = DateTime.now();
    return Scaffold(
      body: RucPage(
        title: l10n.activitiesJoinedTitle,
        onRefresh: () async {
          ref.invalidate(joinedActivitiesProvider);
          await ref.read(joinedActivitiesProvider.future);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(joinedActivitiesProvider),
            onRetry: () => ref.invalidate(joinedActivitiesProvider),
            data: (all) {
              final coming = [for (final a in all) if (a.end.isAfter(now)) a]
                ..sort((a, b) => a.begin.compareTo(b.begin));
              final past = [for (final a in all) if (!a.end.isAfter(now)) a];
              Widget group(String label, List<JoinedActivity> items) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.s),
                        child: Text(label, style: t.label),
                      ),
                      // 点进去取消了报名，回来时那一张从原位收起。
                      RucColumnChanges(
                        children: [
                          for (final a in items)
                            Padding(
                              key: ValueKey(a.id),
                              padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
                              child: ActivityCard(
                                id: a.id,
                                name: a.name,
                                begin: a.begin,
                                end: a.end,
                                location: a.location,
                                poster: a.poster,
                                now: now,
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
              return RucSwitcher(
                child: all.isEmpty
                    ? RucMessage(text: l10n.activitiesEmpty)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RucMaybe(child: coming.isEmpty ? null : group(l10n.activitiesJoined, coming)),
                          RucMaybe(child: past.isEmpty ? null : group(l10n.activitiesAttended, past)),
                        ],
                      ),
              );
            },
          ),
        ],
      ),
    );
  }
}
