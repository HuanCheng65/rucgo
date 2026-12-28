import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/library.dart';
import '../../systems/library/library.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../format.dart';
import 'renew.dart';

/// 「出版社，年份」，缺哪项省哪项。
String publishedText(L10n l10n, LibraryBook book) => book.publisher.isEmpty || book.year.isEmpty
    ? '${book.publisher}${book.year}'
    : l10n.libraryPublished(book.publisher, book.year);

/// 一册不能借时怎么写（能借的、借出的由调用处写）。系统的原话没有对应的照写。
String copyStateText(L10n l10n, LibraryCopy copy) => switch (copy.state) {
      CopyState.available => l10n.libraryAvailableOne,
      CopyState.reference => l10n.libraryReference,
      CopyState.lent => l10n.libraryLent,
      CopyState.other => switch (copy.status) {
          '上预约书架' => l10n.libraryReserved,
          '上委托书架' => l10n.libraryRequested,
          final status => status,
        },
    };

/// 一本书：在借的写应还日期与续借，往下是简介、各处馆藏、目录和图书信息。没有的整块不出现。
///
/// 馆藏里最要紧的是架位，找书就靠它，字最大；能借的排在前面。
class LibraryBookPage extends ConsumerWidget {
  const LibraryBookPage({super.key, required this.book}) : _partial = false;

  /// 从借阅记录点进来：记录里没有出版年、ISBN 这些，要另取书目。
  LibraryBookPage.ofLoan(LibraryLoan loan, {super.key})
      : book = loan.book,
        _partial = true;

  final LibraryBook book;
  final bool _partial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    // 没取到就用手上的：题名、作者、馆藏都不靠它。
    final book = _partial ? ref.watch(libraryDetailProvider(this.book)).value ?? this.book : this.book;
    // 目录与简介查不到、取失败都一样：那一块不出现。
    final notes = ref.watch(libraryNotesProvider(book)).value ?? LibraryBookNotes.none;
    final loan = ref.watch(libraryUsedProvider)
        ? ref.watch(libraryLoansProvider).value?.loans.where((l) => l.recordId == book.recordId).firstOrNull
        : null;
    final now = DateTime.now();
    final issued = publishedText(l10n, book);
    final summary = book.summary ?? notes.summary;
    final info = [
      (l10n.libraryIsbn, book.isbn),
      (l10n.libraryPages, book.pages),
      (l10n.libraryPrice, book.price.isEmpty ? '' : l10n.libraryPriceYuan(book.price)),
      (l10n.librarySubject, book.subject),
      (l10n.libraryClassNo, book.classNo),
    ].where((f) => f.$2.isNotEmpty).toList();

    return Scaffold(
      body: RucPage(
        title: book.title,
        // 外文书的题名常有一两行，用小一号的字。
        longTitle: book.title.length > 24,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (book.subtitle.isNotEmpty) ...[const SizedBox(height: Gap.xs), Text(book.subtitle, style: t.rowTitle)],
            const SizedBox(height: Gap.s),
            if (book.author.isNotEmpty) Text(book.author, style: t.body),
            if (issued.isNotEmpty) Text(issued, style: t.body),
          ],
        ),
        onRefresh: () => ref.refresh(libraryCopiesProvider(book.recordId).future),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 在借、简介、目录、图书信息各取各的，先后到：到了以后展开，不把下面的一下子顶开。
          RucMaybe(
            child: switch (loan) {
              LibraryLoan(:final due?) => Padding(
                  padding: const EdgeInsets.only(bottom: Gap.xl),
                  child: RucGroupedItem(first: true, last: true, child: _OnLoan(loan: loan, due: due, now: now)),
                ),
              _ => null,
            },
          ),
          RucMaybe(
            child: summary == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RucSectionLabel(text: l10n.librarySummary, first: true),
                      _Card(child: _Summary(text: summary)),
                      const SizedBox(height: Gap.xl),
                    ],
                  ),
          ),
          RucAsync(
            value: ref.watch(libraryCopiesProvider(book.recordId)),
            onRetry: () => ref.invalidate(libraryCopiesProvider(book.recordId)),
            data: (copies) => copies.isEmpty
                ? RucMessage(text: l10n.libraryNoCopies)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, place) in shelvesOf(copies).indexed) ...[
                        RucSectionLabel(text: place.name, first: i == 0),
                        for (final (j, shelf) in place.shelves.indexed)
                          RucGroupedItem(
                            first: j == 0,
                            last: j == place.shelves.length - 1,
                            child: _ShelfRow(shelf: shelf, now: now),
                          ),
                      ],
                    ],
                  ),
          ),
          RucMaybe(
            child: notes.contents.isEmpty
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RucSectionLabel(text: l10n.libraryContents),
                      _Card(child: _Contents(lines: notes.contents)),
                    ],
                  ),
          ),
          RucMaybe(
            child: info.isEmpty
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RucSectionLabel(text: l10n.libraryInfo),
                      for (final (i, (name, value)) in info.indexed)
                        RucGroupedItem(
                          first: i == 0,
                          last: i == info.length - 1,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: Gap.l,
                              children: [
                                Text(name, style: t.body),
                                Expanded(
                                  child: Text(value,
                                      textAlign: TextAlign.end,
                                      style: t.body.copyWith(color: context.colors.textPrimary)),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          RucMaybe(
            child: book.plainIsbn.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: Gap.m),
                    child: RucGroupedItem(
                      first: true,
                      last: true,
                      child: InkWell(
                        onTap: () => openInApp(
                          context,
                          Uri.https('book.douban.com', '/subject_search', {'search_text': book.plainIsbn}),
                          book.title,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
                          child: Row(
                            children: [
                              Expanded(child: Text(l10n.libraryDouban, style: t.rowTitle)),
                              Icon(Icons.chevron_right_rounded, size: 20, color: context.colors.textTertiary),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 自己正借着这一本：什么时候还，能续的给「续借」。续成了，日期与按钮在原处换掉。
class _OnLoan extends StatelessWidget {
  const _OnLoan({required this.loan, required this.due, required this.now});

  final LibraryLoan loan;
  final DateTime due;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
      child: Row(
        children: [
          Expanded(
            child: RucSwitcher(
              alignment: Alignment.centerLeft,
              child: Column(
                key: ValueKey(due),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(loan.daysLeft(now) < 0 ? l10n.libraryOverdue : l10n.libraryOnLoanLabel, style: t.rowMeta),
                  const SizedBox(height: 2),
                  Text(l10n.libraryDue(formatNearDate(l10n, due, now: now)), style: t.heading),
                ],
              ),
            ),
          ),
          RucSwitcher(
            alignment: Alignment.centerRight,
            child: loan.canRenew(now)
                ? RenewButton(loan: loan, primary: true)
                : loan.renewed
                    ? Text(l10n.libraryRenewed, style: t.rowMeta.copyWith(color: context.colors.textTertiary))
                    : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// 一处馆藏地，连同那里的几行。
typedef LibraryPlace = ({String name, List<LibraryShelf> shelves});

/// 馆藏地里的一行：同一架位能借的几册合成一行，借出的各占一行（应还日期各不相同）。
typedef LibraryShelf = ({LibraryCopy copy, int count});

int _rank(LibraryCopy copy) => switch (copy.state) {
      CopyState.available => 0,
      CopyState.lent || CopyState.other => 1,
      CopyState.reference => 2,
    };

/// 各册按馆藏地分组。有能借的馆藏地在前，只能在馆里看的在最后；组里也这样排。
List<LibraryPlace> shelvesOf(List<LibraryCopy> copies) {
  final places = <String, List<LibraryCopy>>{};
  for (final copy in copies) {
    (places[[copy.campus, copy.area].where((s) => s.isNotEmpty).join(' ')] ??= []).add(copy);
  }
  // List.sort 不保证同名次的次序不变，按原来的先后补一个键。
  List<T> ranked<T>(Iterable<T> items, int Function(T) rank) => ([for (final (i, e) in items.indexed) (i, e)]
        ..sort((a, b) => rank(a.$2) != rank(b.$2) ? rank(a.$2) - rank(b.$2) : a.$1 - b.$1))
      .map((e) => e.$2)
      .toList();

  return ranked([
    for (final MapEntry(:key, :value) in places.entries)
      (name: key, shelves: () {
        final rows = <LibraryShelf>[];
        for (final copy in ranked(value, _rank)) {
          final same = copy.state != CopyState.available
              ? -1
              : rows.indexWhere((r) =>
                  r.copy.state == CopyState.available && r.copy.shelf == copy.shelf && r.copy.callNo == copy.callNo);
          if (same < 0) {
            rows.add((copy: copy, count: 1));
          } else {
            rows[same] = (copy: rows[same].copy, count: rows[same].count + 1);
          }
        }
        return rows;
      }()),
  ], (place) => _rank(place.shelves.first.copy));
}

class _ShelfRow extends StatelessWidget {
  const _ShelfRow({required this.shelf, required this.now});

  final LibraryShelf shelf;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final LibraryShelf(:copy, :count) = shelf;
    final free = copy.state == CopyState.available;
    final place = copy.shelf.isEmpty ? copy.callNo : copy.shelf;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(place, style: free ? t.barTitle : t.rowTitle),
                if (copy.shelf.isNotEmpty && copy.callNo.isNotEmpty) ...[
                  const SizedBox(height: Gap.xs),
                  Text(copy.callNo, style: t.figureS.copyWith(color: c.textSecondary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: Gap.m),
          Text(
            switch (copy) {
              _ when count > 1 => l10n.libraryAvailable(count),
              LibraryCopy(:final due?) => l10n.libraryDue(formatNearDate(l10n, due, now: now)),
              _ => copyStateText(l10n, copy),
            },
            style: t.rowTitle.copyWith(color: free ? c.positive : c.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: Material(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      );
}

class _More extends StatelessWidget {
  const _More();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Gap.s),
        child: Text(L10n.of(context).libraryExpand,
            style: context.type.action.copyWith(color: context.colors.textPrimary)),
      );
}

/// 简介：先露三行，点一下全部展开。
class _Summary extends StatefulWidget {
  const _Summary({required this.text});

  final String text;

  @override
  State<_Summary> createState() => _SummaryState();
}

class _SummaryState extends State<_Summary> {
  static const _lines = 3;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final style = context.type.body.copyWith(color: context.colors.textPrimary);
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: DefaultTextStyle.of(context).style.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: _lines,
        )..layout(maxWidth: box.maxWidth - Gap.l * 2);
        final folded = painter.didExceedMaxLines && !_open;
        painter.dispose();
        return InkWell(
          onTap: folded ? () => setState(() => _open = true) : null,
          child: Padding(
            padding: const EdgeInsets.all(Gap.l),
            child: RucResize(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(widget.text,
                      maxLines: folded ? _lines : null,
                      overflow: folded ? TextOverflow.ellipsis : null,
                      style: style),
                  if (folded) const _More(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 目录：先露四行，点一下全部展开。
class _Contents extends StatefulWidget {
  const _Contents({required this.lines});

  final List<String> lines;

  @override
  State<_Contents> createState() => _ContentsState();
}

class _ContentsState extends State<_Contents> {
  static const _shown = 4;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final style = context.type.body.copyWith(color: context.colors.textPrimary);
    final folded = !_open && widget.lines.length > _shown;
    Widget line(String text) =>
        Padding(padding: const EdgeInsets.symmetric(vertical: Gap.xs), child: Text(text, style: style));
    return InkWell(
      onTap: folded ? () => setState(() => _open = true) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final text in widget.lines.take(_shown)) line(text),
            RucExpand(
              open: _open,
              builder: (_) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final text in widget.lines.skip(_shown)) line(text)],
              ),
            ),
            RucExpand(open: folded, builder: (_) => const _More()),
          ],
        ),
      ),
    );
  }
}
