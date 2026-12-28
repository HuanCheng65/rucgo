import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion_list.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../systems/obe/obe.dart' show ObeSignInRequired;
import '../async_view.dart';
import '../courses/obe_pages.dart' show ObeSignInPage;
import '../entries.dart';

/// 哪个来源没取到，一行一个，带重试或登录。「没有安排」与「没取到」看起来一样，所以要说。
///
/// 要登录的不算没取到：同一个认证方的合成一行，写登录后能看到哪几样，只给一个「登录」。
/// 没网时不说：那时每个来源都取不到，页面自己已经有交代。课没取到也不在这里说，有课表
/// 顶着。
class AgendaSourceNotes extends ConsumerWidget {
  const AgendaSourceNotes({super.key, required this.sources, this.also = const [], this.asked = const {}});

  final List<SourceState> sources;

  /// 页面自己取的、同样要登录的几样，合进同一行。
  final List<({RemoteSystem system, String name})> also;

  /// 页面上已经给了「登录」的认证方，不再为它写一行。
  final Set<IdentityProvider> asked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final rows = <Widget>[];
    final events = ref.watch(eventSourcesProvider);
    // 每个认证方一行。OBE 是它自己的账号，键是 null。
    final signIns = <IdentityProvider?, ({RemoteSystem? system, List<String> names})>{};
    void needs(RemoteSystem? system, String name) {
      if (system != null && asked.contains(system.provider)) return;
      final names = (signIns[system?.provider] ??= (system: system, names: [])).names;
      if (!names.contains(name)) names.add(name);
    }

    for (final (:system, :name) in also) {
      needs(system, name);
    }
    void row(Object id, String text, String label, VoidCallback onPressed) => rows.add(Row(
          key: ValueKey(id),
          children: [
            Expanded(child: Text(text, style: context.type.rowMeta)),
            RucTextButton(label: label, onPressed: onPressed),
          ],
        ));
    for (final s in sources) {
      if (s.status == SourceStatus.failed && !isOffline(s.error!)) {
        final (String text, VoidCallback retry, String? name)? note = switch (s.source) {
          AgendaSource.personal => (l10n.agendaPersonalFailed, () => ref.invalidate(agendaBookProvider), null),
          final id when events.any((x) => x.id == id) => switch (events.firstWhere((x) => x.id == id)) {
              final x => (
                  x.failed(l10n),
                  () => x.retry(ProviderScope.containerOf(context, listen: false)),
                  x.name?.call(l10n),
                ),
            },
          _ => switch (ref.watch(todoSourcesProvider).where((x) => x.id == s.source).firstOrNull) {
              TodoSource(:final failed?, :final retry, :final name) => (
                  failed(l10n),
                  () => retry?.call(ProviderScope.containerOf(context, listen: false)),
                  name?.call(l10n),
                ),
              _ => null,
            },
        };
        if (note != null) {
          switch (s.error) {
            case ObeSignInRequired():
              needs(null, note.$3 ?? note.$1);
            case SessionExpired(:final system):
              needs(system, note.$3 ?? note.$1);
            default:
              row(s.source, note.$1, l10n.actionRetry, note.$2);
          }
        }
      }
      if (s.source == AgendaSource.exams && s.unreadable.isNotEmpty) {
        row('unreadable', l10n.agendaExamsUnreadable('${s.unreadable.length}'), l10n.agendaOpenExams,
            () => ref.read(appEntriesProvider).feature('exams')?.open(context));
      }
    }
    for (final MapEntry(key: provider, value: (:system, :names)) in signIns.entries) {
      row(
        ('signIn', provider),
        l10n.agendaSignInFor(names.join(l10n.listSeparator)),
        l10n.actionLogin,
        () => unawaited(system == null ? ObeSignInPage.open(context) : signIn(context, ref, system)),
      );
    }
    // 重试成了、登录上了，那一行收起。
    return RucColumnChanges(children: rows);
  }
}
