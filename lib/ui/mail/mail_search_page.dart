import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mailbox.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import 'mail_actions.dart';
import 'mail_page.dart';
import 'mail_retry.dart';
import 'mail_tile.dart';

enum _Filter { unread, files, starred, me, month }

/// 搜索：已经取到的边打边找，停下来再让服务器找正文与更早的。只选了筛选、没写词的也让服务器找。
class MailSearchPage extends ConsumerStatefulWidget {
  const MailSearchPage({super.key, this.account});

  final String? account;

  static Future<void> open(BuildContext context, {String? account}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailSearchPage(account: account)));

  @override
  ConsumerState<MailSearchPage> createState() => _MailSearchPageState();
}

class _MailSearchPageState extends ConsumerState<MailSearchPage> {
  final _text = TextEditingController();
  final _filters = <_Filter>{};
  Timer? _wait;

  /// 服务器找到的，与它是搜什么得来的。
  List<MailSummary> _found = const [];
  ({String text, Set<_Filter> filters})? _foundFor;

  /// 服务器上还有更早的没列出来。
  bool _more = false;
  Object? _error;
  bool _busy = false;
  late final _retry = MailRetry(() => _search(quiet: true));

  String get _query => _text.text.trim();
  bool get _idle => _query.isEmpty && _filters.isEmpty;

  @override
  void dispose() {
    _wait?.cancel();
    _retry.dispose();
    _text.dispose();
    super.dispose();
  }

  /// 改了字、换了筛选。
  void _changed() {
    _wait?.cancel();
    _retry.stop();
    setState(() {
      _error = null;
      _busy = !_idle;
    });
    if (!_idle) _wait = Timer(const Duration(milliseconds: 450), () => unawaited(_search()));
  }

  /// 让服务器找。[quiet] 是连不上以后自己再试的，有结果之前界面不动。返回是不是连不上。
  Future<bool> _search({bool quiet = false}) async {
    _wait?.cancel();
    if (_idle) return false;
    final text = _query;
    final filters = {..._filters};
    if (!quiet) setState(() => _busy = true);
    final now = ref.read(assistantClockProvider)();
    final result = await ref.read(mailboxProvider.notifier).search(
          text,
          account: widget.account,
          unseen: filters.contains(_Filter.unread),
          flagged: filters.contains(_Filter.starred),
          toMe: filters.contains(_Filter.me),
          since: filters.contains(_Filter.month) ? _monthAgo(now) : null,
          // 有没有附件服务器不会查，多取一些回来自己挑。
          limit: filters.contains(_Filter.files) ? 100 : 50,
        );
    // 又改了，这一次的不要了。
    if (!mounted || text != _query || !setEquals(filters, _filters)) return false;
    final cut = result.error is MailUnreachable;
    setState(() {
      _found = result.mails;
      _foundFor = (text: text, filters: filters);
      _more = result.more;
      _error = result.error;
      _busy = false;
    });
    if (cut) {
      _retry.start();
    } else {
      _retry.stop();
    }
    return cut;
  }

  static DateTime _monthAgo(DateTime now) => DateTime(now.year, now.month - 1, now.day);

  void _remember() {
    final query = _query;
    if (query.isEmpty) return;
    ref.read(mailPrefsProvider.notifier).change(
        (p) => p.copyWith(searches: [query, for (final s in p.searches) if (s != query) s].take(8).toList()));
  }

  List<MailSummary> _results(DateTime now, List<MailAccount> accounts) {
    final box = ref.watch(mailboxProvider);
    final query = _query.toLowerCase();
    if (query.isEmpty && _filters.isEmpty) return const [];
    final all = <String, MailSummary>{};
    for (final MapEntry(key: id, value: b) in box.boxes.entries) {
      if (widget.account != null && id.account != widget.account) continue;
      final role = box.foldersOf(id.account).where((f) => f.path == id.path).firstOrNull?.role;
      if (role == MailRole.drafts || role == MailRole.junk || role == MailRole.trash) continue;
      for (final m in b.mails) {
        if (query.isEmpty || '${m.subject} ${m.from} ${m.to.join(' ')} ${m.preview}'.toLowerCase().contains(query)) all[m.key] = m;
      }
    }
    // 再加筛选时，手上的里面先挑，不等服务器。
    if (_foundFor case final got? when got.text == _query && _filters.containsAll(got.filters)) {
      for (final m in _found) {
        all.putIfAbsent(m.key, () => m);
      }
    }
    final month = _monthAgo(now);
    return [
      for (final m in all.values)
        if (!box.away.contains(m.key) &&
            _filters.every((f) => switch (f) {
                  _Filter.unread => !m.seen,
                  _Filter.files => m.hasFiles,
                  _Filter.starred => m.flagged,
                  _Filter.me => m.to.any((p) => accounts.any((a) => p.same(a.address))),
                  _Filter.month => !m.date.isBefore(month),
                }))
          m,
    ]..sort((a, b) => b.date.compareTo(a.date));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final now = ref.read(assistantClockProvider)();
    final results = _results(now, accounts);
    final idle = _idle;
    // 说的是这一次的结果；正在重新找的时候先不说。
    final more = !_busy && _more && _foundFor?.text == _query && setEquals(_foundFor?.filters, _filters);
    final recent = ref.watch(mailPrefsProvider.select((p) => p.searches));
    return Scaffold(
      body: RucPage(
        title: l10n.mailSearch,
        large: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        barChild: RucSearchField(
          controller: _text,
          hint: l10n.mailSearchHint,
          onPage: true,
          autofocus: true,
          busy: _busy && results.isEmpty,
          onChanged: (_) => _changed(),
          onSubmitted: (_) {
            _remember();
            unawaited(_search());
          },
        ),
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 44 + Gap.l,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.s),
                children: [
                  for (final (f, label) in [
                    (_Filter.unread, l10n.mailUnreadShort),
                    (_Filter.files, l10n.mailFilterFiles),
                    (_Filter.starred, l10n.mailStarred),
                    (_Filter.me, l10n.mailFilterMe),
                    (_Filter.month, l10n.mailFilterMonth),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: Gap.s),
                      child: RucChip(
                        label: label,
                        selected: _filters.contains(f),
                        onPressed: () {
                          if (!_filters.remove(f)) _filters.add(f);
                          _changed();
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (idle && recent.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: RucSectionLabel(
                text: l10n.mailRecentSearches,
                first: true,
                trailing: RucTextButton(
                  label: l10n.mailClear,
                  color: context.colors.textSecondary,
                  onPressed: () => ref.read(mailPrefsProvider.notifier).change((p) => p.copyWith(searches: const [])),
                ),
              ),
            ),
            SliverList.list(children: [
              for (final (i, s) in recent.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == recent.length - 1,
                  child: InkWell(
                    onTap: () {
                      _text.text = s;
                      FocusScope.of(context).unfocus();
                      _changed();
                      _remember();
                    },
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                        child: Row(
                          children: [
                            Icon(Icons.history_rounded, size: 20, color: context.colors.textTertiary),
                            const SizedBox(width: Gap.m),
                            Expanded(child: Text(s, style: context.type.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ],
          SliverToBoxAdapter(
            child: RucMaybe(
              child: switch (_error) {
                final error? => Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset - Gap.s, 0),
                    child: Row(
                      children: [
                        Expanded(child: Text(mailErrorText(l10n, error), style: context.type.body)),
                        RucTextButton(label: l10n.mailRetry, onPressed: () => unawaited(_search())),
                      ],
                    ),
                  ),
                null => null,
              },
            ),
          ),
          if (results.isNotEmpty) ...[
            SliverToBoxAdapter(child: RucSectionLabel(text: l10n.mailFound(results.length), first: true)),
            SliverList.builder(
              itemCount: results.length,
              itemBuilder: (context, i) {
                final m = results[i];
                final thread = MailThread(latest: m, mails: [m]);
                final own = accounts.any((a) => m.from.same(a.address));
                return MailGroupItem(
                  key: ValueKey(m.key),
                  first: i == 0,
                  last: i == results.length - 1,
                  child: MailTile(
                    thread: thread,
                    now: now,
                    dated: true,
                    outgoing: own,
                    onTap: () {
                      _remember();
                      FocusScope.of(context).unfocus();
                      unawaited(MailPage.open(context, m));
                    },
                    onStar: () => unawaited(markMail(context, [m], flagged: !m.flagged)),
                  ),
                );
              },
            ),
            if (more)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(Gap.l),
                  child: Text(l10n.mailSearchMore, style: context.type.rowMeta, textAlign: TextAlign.center),
                ),
              ),
          ] else if (!idle)
            SliverToBoxAdapter(
              child: RucSwitcher(
                child: _busy
                    ? KeyedSubtree(key: const ValueKey('busy'), child: RucMessage.loading())
                    : _error == null
                        ? RucMessage(
                            icon: Icons.search_off_rounded,
                            text: l10n.mailNotFound,
                            detail: more ? l10n.mailSearchMore : null,
                          )
                        : const SizedBox(width: double.infinity),
              ),
            ),
        ],
      ),
    );
  }
}
