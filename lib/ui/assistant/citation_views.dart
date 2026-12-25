import 'package:flutter/material.dart';

import '../../agent/citations.dart';
import '../../agent/views.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../browser/browser.dart';
import '../format.dart';
import '../mail/mail_page.dart';
import '../notices/open_notice.dart';

/// 回答里的来源角标：一个 16 高的浅灰小块，里面是来源的号，贴在句末。点了打开来源
/// 面板，停在这一号上。
class CiteMark extends StatelessWidget {
  const CiteMark({super.key, required this.number, this.onTap, this.focused = false});

  final int number;
  final VoidCallback? onTap;

  /// 来源面板里此刻指着的那一号：深底浅字。
  final bool focused;

  /// 角标的高，也是最小的宽。
  static const size = 16.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final mark = Container(
      height: size,
      constraints: const BoxConstraints(minWidth: size),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: ShapeDecoration(
        color: focused ? c.textPrimary : c.surfaceMuted,
        shape: rucShape(Radii.mark),
      ),
      // 只按数字的宽：排在一段文字里时，外面给的最大宽是整行，Container 自己居中会
      // 把角标撑满一行。
      child: Align(
        widthFactor: 1,
        child: Text(
        '$number',
        style: context.type.figureS.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          fontVariations: const [FontVariation.weight(600)],
          color: focused ? c.background : c.textSecondary,
        ),
        textScaler: TextScaler.noScaling,
        ),
      ),
    );
    return Semantics(
      label: L10n.of(context).assistantSourceMark(number),
      button: onTap != null,
      excludeSemantics: true,
      child: RucPressScale(
        scale: 0.90,
        enabled: onTap != null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          // 左右各让出 2：与前一个字隔开一点，也让手指好点一些。
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: mark),
        ),
      ),
    );
  }
}

/// 回答末尾的「N 个来源」：点了打开来源面板。
class SourcesRow extends StatelessWidget {
  const SourcesRow({super.key, required this.citations});

  final Citations citations;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: InkWell(
        onTap: () => showSources(context, citations),
        customBorder: rucShape(Radii.inner),
        child: ConstrainedBox(
          // 能点的东西点击区不小于 44 高。
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, _) in citations.sources.take(3).indexed)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 2),
                  child: ExcludeSemantics(child: CiteMark(number: i + 1)),
                ),
              const SizedBox(width: Gap.xs),
              Text(
                L10n.of(context).assistantSourcesCount(citations.sources.length),
                style: t.rowMeta.copyWith(color: c.textSecondary),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 来源面板：按号排的来源，一行一个，点了打开原文。从角标打开的，那一号标深。
Future<void> showSources(BuildContext context, Citations citations, {int? focus}) => showRucSheet<void>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).assistantSourcesTitle,
        children: [
          RucSheetGroup(children: [
            for (final (i, source) in citations.sources.indexed)
              _SourceRow(
                number: i + 1,
                source: source,
                focused: focus == i + 1,
                onTap: () {
                  Navigator.of(sheet).pop();
                  openSource(context, source.item, quotes: source.quotes);
                },
              ),
          ]),
        ],
      ),
    );

/// 能打开原文的：通知、网页、邮件。
bool canOpenSource(ViewItem item) => item is NoticeItem || item is PageItem || item is MailItem;

/// 打开原文。[quotes] 是回答引用的几句，邮件里标出来。
void openSource(BuildContext context, ViewItem item, {List<String> quotes = const []}) {
  switch (item) {
    case NoticeItem(:final notice):
      openNotice(context, notice);
    case PageItem(:final page):
      openInApp(context, page.url, page.title);
    case MailItem(:final mail):
      MailPage.open(context, mail, quotes: quotes);
    default:
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.number, required this.source, required this.focused, required this.onTap});

  final int number;
  final CitedSource source;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final (title, site, date) = switch (source.item) {
      NoticeItem(:final notice) => (notice.title, notice.org, notice.publishedAt),
      PageItem(:final page) => (page.title, page.site ?? page.url.host, page.date),
      MailItem(:final mail) => (mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject, mail.from.label, mail.date),
      _ => ('', null, null),
    };
    final meta = [?site, if (date != null) formatMomentShort(l10n, date)].join(' · ');
    return Semantics(
      selected: focused,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RucSheetOption.height),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: CiteMark(number: number, focused: focused),
                ),
                const SizedBox(width: Gap.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: focused ? t.rowTitle.copyWith(fontWeight: t.button.fontWeight) : t.rowTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(meta, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: Gap.xs),
                Icon(
                  source.item is PageItem ? Icons.north_east_rounded : Icons.chevron_right_rounded,
                  size: 18,
                  color: c.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
