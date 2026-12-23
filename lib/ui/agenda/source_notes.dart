import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/academic.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/booking.dart';
import '../../systems/obe/obe.dart' show ObeSignInRequired;
import '../async_view.dart';
import '../courses/obe_pages.dart' show ObeSignInPage;
import '../services/features.dart';

/// 哪个来源没取到，一行一个，带重试或登录。「没有安排」与「没取到」看起来一样，所以要说。
///
/// 没网时不说：那时每个来源都取不到，页面自己已经有交代。课没取到也不在这里说，有课表
/// 顶着。
class AgendaSourceNotes extends ConsumerWidget {
  const AgendaSourceNotes({super.key, required this.sources});

  final List<SourceState> sources;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final rows = <Widget>[];
    void row(String text, String label, VoidCallback onPressed) => rows.add(Row(
          children: [
            Expanded(child: Text(text, style: context.type.rowMeta)),
            RucTextButton(label: label, onPressed: onPressed),
          ],
        ));
    for (final s in sources) {
      if (s.status == SourceStatus.failed && !isOffline(s.error!)) {
        final (String text, VoidCallback retry)? note = switch (s.source) {
          AgendaSource.exams => (l10n.agendaExamsFailed, () => ref.invalidate(examsProvider)),
          AgendaSource.bookings => (l10n.agendaBookingsFailed, () => ref.invalidate(myReservationsProvider)),
          AgendaSource.personal => (l10n.agendaPersonalFailed, () => ref.invalidate(agendaBookProvider)),
          _ => switch (ref.watch(todoSourcesProvider).where((x) => x.id == s.source).firstOrNull) {
              TodoSource(:final failed?, :final retry) => (
                  failed(l10n),
                  () => retry?.call(ProviderScope.containerOf(context, listen: false)),
                ),
              _ => null,
            },
        };
        if (note != null) {
          switch (s.error) {
            case ObeSignInRequired():
              row(note.$1, l10n.actionLogin, () => unawaited(ObeSignInPage.open(context)));
            case SessionExpired(:final system):
              row(note.$1, l10n.actionLogin, () => signIn(context, ref, system));
            default:
              row(note.$1, l10n.actionRetry, note.$2);
          }
        }
      }
      if (s.source == AgendaSource.exams && s.unreadable.isNotEmpty) {
        row(l10n.agendaExamsUnreadable('${s.unreadable.length}'), l10n.agendaOpenExams,
            () => features.firstWhere((f) => f.id == 'exams').open(context));
      }
    }
    return Column(children: rows);
  }
}
