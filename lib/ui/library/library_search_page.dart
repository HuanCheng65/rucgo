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
import 'library_book_page.dart';

/// 检索图书。进来就弹出键盘；没输入时列最近搜过的。
///
/// 每条右边写可借几本。检索接口给的在架数不能信（算进了只能在馆里看的），所以逐条去取各册
/// 的状态，取到一条写一条；选了校区只数那个校区的。
class LibrarySearchPage extends ConsumerStatefulWidget {
  const LibrarySearchPage({super.key});

  @override
  ConsumerState<LibrarySearchPage> createState() => _LibrarySearchPageState();
}

/// 第二页起往后取到的。
class _More {
  final books = <LibraryBook>[];
  int? next;
}

class _LibrarySearchPageState extends ConsumerState<LibrarySearchPage> {
  final _text = TextEditingController();
  String _keyword = '';
  LibraryCampus? _campus;

  /// 按搜的什么分开存；第一页在 provider 里。
  final _more = <LibraryQuery, _More>{};
  bool _loadingMore = false;

  /// 上一次往后取失败了：不再自动取，留着按钮由人点。
  bool _moreFailed = false;

  LibraryQuery get _query => (keyword: _keyword, campus: _campus);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _search(String keyword) {
    final trimmed = keyword.trim();
    if (trimmed.isNotEmpty) ref.read(librarySearchesProvider.notifier).remember(trimmed);
    setState(() {
      _keyword = trimmed;
      _moreFailed = false;
    });
  }

  /// [query] 是哪一份结果要的：换了条件，正在淡出的那一份也可能刚好滚到底，它要的不取。
  Future<void> _loadMore(LibraryQuery query, int page) async {
    if (query != _query) return;
    setState(() => _loadingMore = true);
    final result = await AsyncValue.guard(
        () => ref.read(libraryRepositoryProvider).search(query.keyword, campus: query.campus, page: page));
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      // 等的时候换了词或校区：失败的是刚才那次，不算到现在这次头上。
      if (query == _query) _moreFailed = result.hasError;
      if (result case AsyncData(:final value)) {
        (_more[query] ??= _More())
          ..books.addAll(value.books)
          ..next = value.next;
      }
    });
    if (result case AsyncError(:final error) when query == _query) {
      final l10n = L10n.of(context);
      ScaffoldMessenger.of(context).showRucSnackBar(l10n.loadMoreFailed(errorReason(l10n, error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.libraryTitle,
        large: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        barChild: RucSearchField(
          controller: _text,
          hint: l10n.librarySearchHint,
          onPage: true,
          autofocus: true,
          // 清空时回到最近搜索。
          onChanged: (text) {
            if (text.isEmpty) setState(() => _keyword = '');
          },
          onSubmitted: _search,
        ),
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
        children: [
          // 最近搜索与结果是同一处的两样东西。
          RucSwitcher(
            child: Column(
              key: ValueKey(_keyword.isEmpty),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _keyword.isEmpty ? [_recent(l10n)] : _results(l10n),
            ),
          ),
        ],
      ),
    );
  }

  void _clearRecent(List<String> recent) {
    final l10n = L10n.of(context);
    final searches = ref.read(librarySearchesProvider.notifier);
    searches.clear();
    ScaffoldMessenger.of(context).showRucSnackBar(
      l10n.libraryRecentCleared,
      replace: true,
      action: SnackBarAction(label: l10n.actionUndo, onPressed: () => searches.restore(recent)),
    );
  }

  Widget _recent(L10n l10n) {
    final recent = ref.watch(librarySearchesProvider);
    if (recent.isEmpty) return const RucMaybe(child: null);
    return RucMaybe(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RucSectionLabel(
            text: l10n.libraryRecent,
            first: true,
            trailing: RucTextButton(
              label: l10n.mailClear,
              color: context.colors.textSecondary,
              onPressed: () => _clearRecent(recent),
            ),
          ),
          for (final (i, s) in recent.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == recent.length - 1,
              child: InkWell(
                onTap: () {
                  _text.text = s;
                  FocusScope.of(context).unfocus();
                  _search(s);
                },
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.rowTitle),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _results(L10n l10n) {
    final query = _query;
    return [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: Row(
          spacing: Gap.s,
          children: [
            for (final campus in [null, ...LibraryCampus.values])
              RucChip(
                label: campusLabel(l10n, campus),
                selected: _campus == campus,
                onPressed: () => setState(() {
                  _campus = campus;
                  _moreFailed = false;
                }),
              ),
          ],
        ),
      ),
      const SizedBox(height: Gap.l),
      RucSwitcher(
        child: RucAsync(
          key: ValueKey(query),
          value: ref.watch(librarySearchProvider(query)),
          onRetry: () => ref.invalidate(librarySearchProvider(query)),
          data: (first) {
            final more = _more[query];
            final books = [...first.books, ...?more?.books];
            final next = more == null ? first.next : more.next;
            if (books.isEmpty && next == null) return RucMessage(text: l10n.libraryNoResults);
            return RucNearEnd(
              onReach: next != null && !_loadingMore && !_moreFailed ? () => _loadMore(query, next) : null,
              child: RucLoadMore(
                hasMore: next != null,
                busy: _loadingMore,
                label: _moreFailed ? l10n.actionRetry : l10n.libraryHistoryMore,
                onLoadMore: () => _loadMore(query, next!),
                children: [
                  for (final (i, book) in books.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == books.length - 1,
                      child: _BookRow(book: book, campus: query.campus),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    ];
  }
}

String campusLabel(L10n l10n, LibraryCampus? campus) => switch (campus) {
      null => l10n.libraryAllCampuses,
      LibraryCampus.zhongguancun => l10n.todaySetZhongguancun,
      LibraryCampus.tongzhou => l10n.todaySetTongzhou,
      LibraryCampus.suzhou => l10n.librarySuzhou,
    };

class _BookRow extends ConsumerWidget {
  const _BookRow({required this.book, required this.campus});

  final LibraryBook book;
  final LibraryCampus? campus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final issued = publishedText(l10n, book);
    // 没取到就空着：点进去能看到各册，也能重试。
    final copies = ref.watch(libraryCopiesProvider(book.recordId)).value;
    final here = [
      for (final copy in copies ?? const <LibraryCopy>[])
        if (campus == null || copy.campus == campus!.prefix) copy,
    ];
    final free = here.where((copy) => copy.state == CopyState.available).length;
    final state = here.isEmpty
        ? null
        : free > 0
            ? l10n.libraryAvailable(free)
            : here.any((copy) => copy.state == CopyState.lent)
                ? l10n.libraryLent
                : copyStateText(l10n, here.firstWhere((copy) => copy.state == CopyState.other, orElse: () => here.first));
    return InkWell(
      onTap: () {
        FocusScope.of(context).unfocus();
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LibraryBookPage(book: book)));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.fullTitle, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                  if (book.author.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(book.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
                  ],
                  if (issued.isNotEmpty) ...[const SizedBox(height: 2), Text(issued, style: t.rowMeta)],
                ],
              ),
            ),
            const SizedBox(width: Gap.m),
            RucSwitcher(
              fast: true,
              alignment: Alignment.topRight,
              child: state == null
                  ? const SizedBox.shrink()
                  : Text(
                      state,
                      key: ValueKey(state),
                      style: free > 0
                          ? t.rowTitle.copyWith(color: c.positive)
                          : t.rowTitle.copyWith(color: c.textTertiary, fontWeight: FontWeight.w400),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
