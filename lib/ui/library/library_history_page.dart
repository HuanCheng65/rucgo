import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/near_end.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/library.dart';
import '../../systems/library/library.dart';
import '../async_view.dart';
import '../failure.dart';
import '../format.dart';
import 'library_book_page.dart';

/// 还过的书，按归还的月份分组。
class LibraryHistoryPage extends ConsumerStatefulWidget {
  const LibraryHistoryPage({super.key});

  @override
  ConsumerState<LibraryHistoryPage> createState() => _LibraryHistoryPageState();
}

class _LibraryHistoryPageState extends ConsumerState<LibraryHistoryPage> {
  /// 第二页起往后取到的；第一页在 provider 里。
  final _more = <LibraryLoan>[];
  int _page = 1;
  bool _ended = false;
  bool _busy = false;

  /// 上一次往后取失败了：不再自动取，留着按钮由人点。
  bool _failed = false;

  Future<void> _refresh() async {
    setState(() {
      _more.clear();
      _page = 1;
      _ended = false;
      _failed = false;
    });
    final _ = await ref.refresh(libraryHistoryProvider.future);
  }

  Future<void> _loadMore() async {
    setState(() => _busy = true);
    final next = _page + 1;
    final result = await AsyncValue.guard(() => ref.read(libraryRepositoryProvider).history(page: next));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = result.hasError;
      // 等的时候刷新过，页数从头算了：这一页不要。
      if (result case AsyncData(:final value) when _page == next - 1) {
        _page = next;
        _more.addAll(value.loans);
        _ended = value.loans.isEmpty;
      }
    });
    if (result case AsyncError(:final error)) {
      final l10n = L10n.of(context);
      ScaffoldMessenger.of(context).showRucSnackBar(l10n.loadMoreFailed(errorReason(l10n, error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.libraryHistory,
        onRefresh: _refresh,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(libraryHistoryProvider),
            onRetry: () => ref.invalidate(libraryHistoryProvider),
            data: (first) {
              final all = [...first.loans, ..._more];
              if (all.isEmpty) return RucMessage(text: l10n.libraryHistoryEmpty);
              final months = <DateTime?, List<LibraryLoan>>{};
              for (final loan in all) {
                final at = loan.returned;
                (months[at == null ? null : DateTime(at.year, at.month)] ??= []).add(loan);
              }
              final hasMore = !_ended && all.length < first.total;
              return RucNearEnd(
                onReach: hasMore && !_busy && !_failed ? _loadMore : null,
                child: RucLoadMore(
                  hasMore: hasMore,
                  busy: _busy,
                  label: _failed ? l10n.actionRetry : l10n.libraryHistoryMore,
                  onLoadMore: _loadMore,
                  children: [
                    for (final (i, MapEntry(key: month, value: loans)) in months.entries.indexed) ...[
                      RucSectionLabel(
                        text: month == null ? l10n.libraryUndated : l10n.libraryMonth(month.year, month.month),
                        first: i == 0,
                      ),
                      for (final (j, loan) in loans.indexed)
                        RucGroupedItem(first: j == 0, last: j == loans.length - 1, child: _HistoryRow(loan: loan)),
                    ],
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

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.loan});

  final LibraryLoan loan;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    // 所在的月份上面写着，跨了年的借出日期才带年份。
    final when = switch ((loan.borrowed, loan.returned)) {
      (final from?, final to?) =>
        l10n.libraryHistoryRange(formatNearDate(l10n, from, now: to), formatNearDate(l10n, to, now: to)),
      (null, final to?) => l10n.libraryReturnedOn(formatNearDate(l10n, to, now: to)),
      _ => null,
    };
    return InkWell(
      onTap: loan.recordId.isEmpty
          ? null
          : () => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => LibraryBookPage.ofLoan(loan))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(loan.title, style: t.rowTitle),
            if (when != null) ...[const SizedBox(height: 2), Text(when, style: t.rowMeta)],
          ],
        ),
      ),
    );
  }
}
